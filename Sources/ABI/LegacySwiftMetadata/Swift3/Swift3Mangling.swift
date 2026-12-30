@_spi(Internals) import Demangling
import Foundation
import MachOKit

/// Reads the manglings of Swift 3.0 through 4.0 and writes them as Swift 5
/// does.
///
/// Every name that gets into a rewritten file goes through here, so that a
/// type has one spelling wherever it is named. The way is always the same: the
/// old name is demangled, its tree is made the one Swift 5 has for the
/// declaration (``currentNode(for:spelledAs:)``), and that is mangled again.
///
/// One thing differs from what Swift 5 writes. A type imported from C has the
/// name it goes by in Swift here, `ComparisonResult`: since 4.2 the mangling
/// has the C name, `NSComparisonResult`, which a file of the time does not
/// record.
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

    init(grammar: Grammar) {
        self.grammar = grammar
    }

    /// The grammar of the compiler that wrote `machOFile`.
    init(of machOFile: MachOFile) throws {
        let swift4ABIVersion: UInt8 = 5
        self.init(grammar: try SwiftMetadataLayoutVersion.compilerABIVersion(recordedIn: machOFile) < swift4ABIVersion ? .swift3 : .swift4)
    }

    // MARK: - Reading

    /// The type a record names: `Type` over the type itself. Records leave the
    /// prefix out.
    func typeNode(mangledAs mangledType: String) throws -> Node {
        let prefix = switch grammar {
        case .swift3: "_Tt"
        case .swift4: Self.swift4Prefix
        }
        let rootNode = try node(mangledAs: prefix + mangledType)
        guard rootNode.children.count == 1, var typeNode = rootNode.children.first else {
            throw UnreadableRecordError(reason: "'\(mangledType)' is not the mangled name of a type")
        }
        while typeNode.kind == .typeMangling || typeNode.kind == .type, let child = typeNode.children.first {
            typeNode = child
        }
        return .createTransient(kind: .type, child: typeNode)
    }

    /// The declaration of the struct, enum or class a record names.
    func typeDeclarationNode(mangledAs mangledType: String) throws -> Node {
        guard let declarationNode = try typeNode(mangledAs: mangledType).children.first, [.structure, .enum, .class].contains(declarationNode.kind) else {
            throw UnreadableRecordError(reason: "'\(mangledType)' is not the mangled name of a struct, an enum or a class")
        }
        return declarationNode
    }

    /// What a whole mangled name, prefix included, stands for: a `Global`. The
    /// prefix tells the grammar, whatever the image's own is: an Objective-C
    /// runtime name is in the older one to this day.
    func node(mangledAs mangledName: String) throws -> Node {
        do {
            return try Self.currentNode(for: demangleAsNodeTransient(mangledName), spelledAs: mangledName)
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
    /// type's has the function around it, and the old tree of one with
    /// parameters has no argument labels where Swift 5 looks for them.
    static func mangledName(ofDeclaration declarationNode: Node) -> String? {
        guard let mangledName = declarationNode.declarationMangledName, isPlain(mangledName),
              let currentNode = try? demangleAsNodeTransient(mangledName).children.first,
              currentNode.kind == declarationNode.kind, currentNode.declaredTypeName == declarationNode.declaredTypeName
        else { return nil }
        return mangledName
    }

    /// A control character in a damaged name would be taken for a symbolic
    /// reference.
    private static func isPlain(_ mangledName: String) -> Bool {
        !mangledName.isEmpty && mangledName.utf8.allSatisfy { $0 > 0x20 && $0 < 0x7F }
    }

    // MARK: - Trees

    /// The tree Swift 5 has for what `node`, the tree of `mangledName`, names.
    ///
    /// Takes the tree of anything, a function's symbol as well as a type's
    /// name, and changes what is spelled differently wherever it occurs:
    ///
    /// - The importer's second module, `__C_Synthesized`, is `__C`.
    /// - An enum imported from C is a struct: C tags are all mangled as one.
    ///   Its name stays the one it has in Swift, the C one being unknown.
    /// - `SQ`, which became `Equatable`, is `ImplicitlyUnwrappedOptional` in
    ///   Swift 4.0.
    static func currentNode(for node: Node, spelledAs mangledName: String) -> Node {
        let isSwift4 = mangledName.hasPrefix(swift4Prefix) || mangledName.hasPrefix("_" + swift4Prefix)
        return CurrentSpellingRewriter(
            hasImplicitlyUnwrappedOptional: isSwift4,
            // Spelled out, the protocol has its whole name somewhere.
            hasEquatable: mangledName.contains(CurrentSpellingRewriter.equatableName)
        ).rewrite(node)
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

private final class CurrentSpellingRewriter: Node.Rewriter {
    static let equatableName = "Equatable"

    /// Whether the mangling has a letter for `ImplicitlyUnwrappedOptional`
    /// that is read as `Equatable` now.
    private let hasImplicitlyUnwrappedOptional: Bool
    private let hasEquatable: Bool

    init(hasImplicitlyUnwrappedOptional: Bool, hasEquatable: Bool) {
        self.hasImplicitlyUnwrappedOptional = hasImplicitlyUnwrappedOptional
        self.hasEquatable = hasEquatable
    }

    /// The children have been visited before.
    override func visit(_ node: Node) -> Node {
        switch node.kind {
        case .module where node.text == cModule:
            return .createTransient(kind: .module, text: objcModule)
        case .enum where Swift3Mangling.isImportedFromC(node):
            return .createTransient(kind: .structure, children: Array(node.children))
        case .protocol where hasImplicitlyUnwrappedOptional && !hasEquatable && Self.isEquatable(node):
            return Self.implicitlyUnwrappedOptional
        case .boundGenericProtocol where hasImplicitlyUnwrappedOptional:
            // No protocol took arguments then.
            guard let argumentList = node.children.at(1) else { return node }
            return .createTransient(kind: .boundGenericEnum, children: [
                .createTransient(kind: .type, child: Self.implicitlyUnwrappedOptional),
                argumentList,
            ])
        default:
            return node
        }
    }

    private static func isEquatable(_ protocolNode: Node) -> Bool {
        protocolNode.children.at(0)?.kind == .module && protocolNode.children.at(0)?.text == stdlibName && protocolNode.children.at(1)?.text == equatableName
    }

    private static var implicitlyUnwrappedOptional: Node {
        .createTransient(kind: .enum, children: [
            .createTransient(kind: .module, text: stdlibName),
            .createTransient(kind: .identifier, text: "ImplicitlyUnwrappedOptional"),
        ])
    }
}
