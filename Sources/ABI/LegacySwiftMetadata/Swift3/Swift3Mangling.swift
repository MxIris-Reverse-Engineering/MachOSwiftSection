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
    let conformances: Swift3KnownConformances

    init(
        grammar: Grammar,
        importedTypeNames: Swift3ImportedTypeNames = Swift3ImportedTypeNames(),
        conformances: Swift3KnownConformances = Swift3KnownConformances()
    ) {
        self.grammar = grammar
        self.importedTypeNames = importedTypeNames
        self.conformances = conformances
    }

    /// The grammar of the compiler that wrote the image, the names the types
    /// from C have in what it wrote, and what it says of its conformances.
    /// `symbolTable` still has the symbols where the file has them, by the names
    /// they have there.
    init(of image: LegacyImage, symbolTable: SymbolTableRewriter) throws {
        let swift4ABIVersion: UInt8 = 5
        let mangling = try Self(
            grammar: SwiftMetadataLayoutVersion.compilerABIVersion(recordedIn: image.machOFile) < swift4ABIVersion ? .swift3 : .swift4,
            importedTypeNames: Swift3ImportedTypeNames(image: image, symbolTable: symbolTable)
        )
        // Those of 4.0 begin with it as well.
        let swiftSymbols = symbolTable.definedSymbols(withPrefix: "__T")
        self.init(
            grammar: mangling.grammar,
            importedTypeNames: mangling.importedTypeNames,
            conformances: Swift3KnownConformances(swiftSymbols: swiftSymbols, mangling: mangling)
        )
    }

    /// The same mangling, for an image with the conformances.
    func knowing(_ conformances: Swift3KnownConformances) -> Self {
        Self(grammar: grammar, importedTypeNames: importedTypeNames, conformances: conformances)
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

    /// What two names a file has for one type have in common, where they differ
    /// in whose an associated type is (``AssociatedTypeProtocolRemover``).
    /// `nil` for a name that says nothing of an associated type, which is the
    /// same wherever it is written.
    func comparableNode(ofTypeMangledAs mangledType: String) -> Node? {
        // Most names have no constraint in them, whose operators begin with it.
        guard mangledType.utf8.contains(UInt8(ascii: "R")),
              let rootNode = try? Self.demangledNode(of: typePrefix + mangledType), rootNode.contains(.dependentAssociatedTypeRef)
        else { return nil }
        return AssociatedTypeProtocolRemover().rewrite(rootNode)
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
        try currentDeclaration(mangledAs: mangledName).node
    }

    struct CurrentDeclaration {
        let node: Node
        /// Whether the node has an extension with all the constraints there are
        /// in it, those of the extended type included, because nothing says
        /// which these are. Swift 5 writes the others alone.
        let hasWholeExtensionSignature: Bool
    }

    /// The same as ``node(mangledAs:)``, with what is known to be left in it of
    /// the old spelling.
    func currentDeclaration(mangledAs mangledName: String) throws -> CurrentDeclaration {
        let oldNode: Node
        do {
            oldNode = try Self.demangledNode(of: mangledName)
        } catch {
            throw UnreadableRecordError(reason: "'\(mangledName)' cannot be demangled")
        }
        let spellingRewriter = rewriter(forNameSpelledAs: mangledName)
        let currentNode = spellingRewriter.rewrite(oldNode)
        return CurrentDeclaration(node: currentNode, hasWholeExtensionSignature: spellingRewriter.hasWholeExtensionSignature)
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
    /// - `T!`, which was `ImplicitlyUnwrappedOptional<T>`, is `Optional<T>`.
    ///   That enum itself keeps its name, and so do its members and
    ///   conformances.
    /// - The labels of a function's arguments are in a list of their own, and
    ///   not in its type; one with parameters and no labels has an empty list.
    /// - An only parameter without a label is not in a tuple.
    /// - A method of Swift 3 has a function type like any other.
    /// - A subscript of Swift 4.0 is no variable called `subscript`.
    /// - A variadic parameter has the type of its elements, not the array's.
    /// - `AnyObject`, a protocol in Swift 3, is a constraint to classes, and
    ///   comes before the protocols a type is constrained to.
    /// - The argument of a generic specialization goes without the
    ///   conformances Swift 3 has with it.
    /// - A conformance goes without the generic signature of the type, and one
    ///   the importer made for a type from C is in the importer's module: see
    ///   ``Swift3KnownConformances``.
    /// - The signature of an extension has only what the extended type does not
    ///   ask for itself, as far as that is known.
    ///
    /// One difference stays, because the name says nothing of it: which of the
    /// closures a function takes escape.
    func currentNode(for node: Node, spelledAs mangledName: String) -> Node {
        rewriter(forNameSpelledAs: mangledName).rewrite(node)
    }

    private func rewriter(forNameSpelledAs mangledName: String) -> CurrentSpellingRewriter {
        let isSwift4 = mangledName.hasPrefix(Self.swift4Prefix) || mangledName.hasPrefix("_" + Self.swift4Prefix)
        return CurrentSpellingRewriter(
            hasImplicitlyUnwrappedOptional: isSwift4,
            // Spelled out, the protocol has its whole name somewhere.
            hasEquatable: mangledName.contains(CurrentSpellingRewriter.equatableName),
            importedTypeNames: importedTypeNames,
            conformances: conformances
        )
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
    /// What an extension of such a type declares is none, and neither is what
    /// is in more declarations than a reader follows: a damaged name can have
    /// any number, and this is asked of each.
    static func isImportedFromC(_ declarationNode: Node) -> Bool {
        var node = declarationNode
        for _ in 0 ... Swift3Declaration.longestContextChain {
            if node.kind == .module {
                return node.text == objcModule || node.text == cModule
            }
            guard let contextNode = node.children.first else { return false }
            node = contextNode
        }
        return false
    }
}
