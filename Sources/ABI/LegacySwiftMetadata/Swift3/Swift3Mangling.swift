@_spi(Internals) import Demangling
import Foundation

/// Reads the manglings of Swift 3.0 through 4.0 and writes them as Swift 5
/// does.
///
/// Every name that gets into a rewritten file goes through here, so that a
/// type has one spelling wherever it is named. The way is always the same: the
/// old name is demangled, its tree is made the one Swift 5 has for the
/// declaration (``currentNode(for:spelledAs:)``), and that is mangled again.
///
/// One thing can differ from what Swift 5 writes. Since 4.2 the mangling of a
/// type imported from C has the C name, `NSComparisonResult` for
/// `ComparisonResult`, which a file of the time does not record. The names
/// ``Swift3ImportedTypeNames`` does not know stay the ones in Swift.
struct Swift3Mangling {
    /// The two manglings in use at the time.
    enum Grammar: Sendable {
        /// `_T`, of Swift 3.
        case swift3
        /// `_T0`, of Swift 4.0. The one of today, but for some operators.
        case swift4
    }

    static let swift4Prefix = "_T0"

    let grammar: Grammar
    let importedTypeNames: Swift3ImportedTypeNames

    init(grammar: Grammar, importedTypeNames: Swift3ImportedTypeNames = Swift3ImportedTypeNames()) {
        self.grammar = grammar
        self.importedTypeNames = importedTypeNames
    }

    /// The grammar of the compiler that wrote the image, and the names the
    /// types from C have in what it wrote. `symbolTable` still has the symbols
    /// where the file has them.
    init(of image: LegacyImage, symbolTable: SymbolTableRewriter) throws {
        let swift4ABIVersion: UInt8 = 5
        try self.init(
            grammar: SwiftMetadataLayoutVersion.compilerABIVersion(recordedIn: image.machOFile) < swift4ABIVersion ? .swift3 : .swift4,
            importedTypeNames: Swift3ImportedTypeNames(image: image, symbolTable: symbolTable)
        )
    }

    // MARK: - Reading

    /// The type a record names: `Type` over the type itself. Records leave the
    /// prefix out.
    func typeNode(mangledAs mangledType: String) throws -> Node {
        guard let typeNode = try Self.innermostNode(ofTypeMangledIn: node(mangledAs: typePrefix + mangledType)) else {
            throw UnreadableRecordError(reason: "'\(mangledType)' is not the mangled name of a type")
        }
        return .createTransient(kind: .type, child: typeNode)
    }

    private var typePrefix: String {
        switch grammar {
        case .swift3: "_Tt"
        case .swift4: Self.swift4Prefix
        }
    }

    /// What is within the wrappers of the tree of a type's name, or `nil` for
    /// the tree of something else.
    private static func innermostNode(ofTypeMangledIn rootNode: Node) -> Node? {
        guard rootNode.children.count == 1, var typeNode = rootNode.children.first else { return nil }
        while typeNode.kind == .typeMangling || typeNode.kind == .type, let child = typeNode.children.first {
            typeNode = child
        }
        return typeNode
    }

    /// The declaration of the struct, enum or class a record names. That of a
    /// type C has a typedef for is the typedef's.
    func typeDeclarationNode(mangledAs mangledType: String) throws -> Node {
        guard let declarationNode = try typeNode(mangledAs: mangledType).children.first, Self.isTypeDeclaration(declarationNode) else {
            throw UnreadableRecordError(reason: "'\(mangledType)' is not the mangled name of a struct, an enum or a class")
        }
        return declarationNode
    }

    /// The name a struct, enum or class a record names is declared with in
    /// Swift. For a type imported from C that is what the record says, and what
    /// its declaration's node does not.
    func swiftName(ofTypeMangledAs mangledType: String) throws -> String {
        let mangledName = typePrefix + mangledType
        guard let rootNode = try? Self.demangledNode(of: mangledName), let swiftName = Self.innermostNode(ofTypeMangledIn: rootNode)?.declaredTypeName else {
            throw UnreadableRecordError(reason: "'\(mangledType)' does not say what the type is called")
        }
        return swiftName
    }

    /// What a whole mangled name, prefix included, stands for: a `Global`. The
    /// prefix tells the grammar, whatever the image's own is: an Objective-C
    /// runtime name is in the older one to this day.
    func node(mangledAs mangledName: String) throws -> Node {
        do {
            return try currentNode(for: Self.demangledNode(of: mangledName), spelledAs: mangledName)
        } catch {
            throw UnreadableRecordError(reason: "'\(mangledName)' cannot be demangled")
        }
    }

    // MARK: - Writing

    /// What a record's `mangledType` is in Swift 5, again without a prefix.
    func currentMangledType(for mangledType: String) throws -> String {
        guard let currentMangledType = try Self.mangledType(typeNode(mangledAs: mangledType)) else {
            throw UnreadableRecordError(reason: "'\(mangledType)' has no spelling in Swift 5")
        }
        return currentMangledType
    }

    /// `typeNode`, a `Type` or the declaration of one, as records spell it, or
    /// `nil` for one without a spelling.
    static func mangledType(_ typeNode: Node) -> String? {
        let node = typeNode.kind == .type ? typeNode : Node.createTransient(kind: .type, child: typeNode)
        return (try? mangleAsString(node)).flatMap { isPlain($0) ? $0 : nil }
    }

    /// The declaration as a whole mangled name, prefix included, or `nil` for
    /// one without a spelling that is read as the same name again. A local
    /// type's has the function around it.
    static func mangledName(ofDeclaration declarationNode: Node) -> String? {
        guard let mangledName = declarationNode.declarationMangledName, isPlain(mangledName),
              let currentNode = try? demangleAsNodeTransient(mangledName).children.first,
              currentNode.kind == declarationNode.kind, currentNode.declaredTypeName == declarationNode.declaredTypeName
        else { return nil }
        return mangledName
    }

    /// A control character in a damaged name would be taken for a symbolic
    /// reference.
    static func isPlain(_ mangledName: String) -> Bool {
        !mangledName.isEmpty && mangledName.utf8.allSatisfy { $0 > 0x20 && $0 < 0x7F }
    }

    // MARK: - Trees

    /// The tree Swift 5 has for what `node`, the tree of `mangledName`, names.
    ///
    /// Takes the tree of anything, a function's symbol as well as a type's
    /// name, and changes what is spelled differently wherever it occurs:
    ///
    /// - The importer's second module, `__C_Synthesized`, is `__C`, but for
    ///   the struct it makes for an error enum.
    /// - A type imported from C is the C declaration, as far as that is known:
    ///   see ``Swift3ImportedTypeNames``. An enum is a struct in any case.
    /// - `SQ`, which became `Equatable`, is `ImplicitlyUnwrappedOptional` in
    ///   Swift 4.0.
    /// - The labels of a function's arguments are in a list of their own, and
    ///   not in its type; one with parameters and no labels has an empty list.
    /// - An only parameter without a label is not in a tuple.
    /// - A method of Swift 3 has a function type like any other.
    /// - A subscript of Swift 4.0 is no variable called `subscript`.
    /// - A variadic parameter has the type of its elements, not the array's.
    /// - `AnyObject`, a protocol in Swift 3, is a constraint to classes.
    /// - The argument of a generic specialization goes without the
    ///   conformances Swift 3 has with it.
    ///
    /// One difference stays, because the name says nothing of it: which of the
    /// closures a function takes escape.
    private func currentNode(for node: Node, spelledAs mangledName: String) -> Node {
        let isSwift4 = mangledName.hasPrefix(Self.swift4Prefix) || mangledName.hasPrefix("_" + Self.swift4Prefix)
        return CurrentSpellingRewriter(
            hasImplicitlyUnwrappedOptional: isSwift4,
            // Spelled out, the protocol has its whole name somewhere.
            hasEquatable: mangledName.contains(CurrentSpellingRewriter.equatableName),
            importedTypeNames: importedTypeNames
        ).rewrite(node)
    }

    /// Whether the node is the declaration of a type: a struct, an enum, a
    /// class, or a typedef of C, which is one of these in Swift.
    static func isTypeDeclaration(_ node: Node) -> Bool {
        switch node.kind {
        case .structure, .enum, .class: true
        case .typeAlias: isImportedFromC(node)
        default: false
        }
    }

    /// Whether the declaration is one the importer made of a C or Objective-C
    /// declaration: the module at the bottom of its name is the importer's.
    /// What an extension of such a type declares is none.
    static func isImportedFromC(_ declarationNode: Node) -> Bool {
        var node = declarationNode
        while node.kind != .module {
            guard let contextNode = node.children.first else { return false }
            node = contextNode
        }
        return node.text == objcModule || node.text == cModule
    }
}
