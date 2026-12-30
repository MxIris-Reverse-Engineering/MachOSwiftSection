@_spi(Internals) import Demangling

/// What the name of a type or a protocol says of it: the name it is declared
/// with, and everything it is declared in. The records of the time say it
/// nowhere else.
struct Swift3Declaration {
    /// What a Swift 5 descriptor has as the declaration's parent, a private
    /// one's anonymous context aside.
    enum Scope {
        case module(name: String)
        /// The declaration of the type around.
        case type(Node)
        /// An extension of the type with the declaration, in the module.
        ///
        /// Its `where` clause is left out: a type in a constrained extension
        /// counts among those whose constraints are not recorded.
        case `extension`(moduleName: String, extendedType: Node)
    }

    enum Visibility {
        case visible
        /// Known by the private discriminator too, which its whole mangled
        /// name has.
        case `private`(mangledName: String)
        /// Local to a function, closure or accessor, which its whole mangled
        /// name has; `nil` for one without a spelling.
        case local(mangledName: String?)
    }

    /// How many contexts a reader follows, the declaration and its module
    /// included (`SymbolicDemangler.buildContextMangling`).
    static let longestContextChain = 50

    /// The node of the declaration, as Swift 5 has it.
    let node: Node
    /// The name in ``node``: for a type imported from C, the one it has there.
    let name: String
    let scope: Scope
    let visibility: Visibility
    /// How many types are named in ``node``, itself included. The ones it is
    /// inside of, and one it extends, have a smaller number.
    let nestingDepth: Int
    let isImportedFromC: Bool

    /// `node` is a struct, enum, class or protocol of a tree
    /// ``Swift3Mangling`` made. Throws for one no descriptor can stand for.
    init(_ node: Node) throws {
        guard let name = node.declaredTypeName, !name.isEmpty, let surroundingContext = node.surroundingContext else {
            throw UnreadableRecordError(reason: "its name does not say what it is declared in")
        }
        self.node = node
        self.name = name
        scope = try Self.scope(surroundingContext.node)
        isImportedFromC = Swift3Mangling.isImportedFromC(node)
        visibility = if surroundingContext.isInsideFunction {
            .local(mangledName: Swift3Mangling.mangledName(ofDeclaration: node))
        } else if !node.isPrivateDeclaration {
            .visible
        } else if let mangledName = Swift3Mangling.mangledName(ofDeclaration: node) {
            .private(mangledName: mangledName)
        } else {
            throw UnreadableRecordError(reason: "its name has no spelling in Swift 5")
        }

        // Ends: a node is no part of itself.
        var nestingDepth = 1
        var contextCount = 1
        var isParent = true
        var declarationNode = node
        while let context = declarationNode.surroundingContext {
            if isParent {
                // An anonymous context for a private declaration, one more for
                // the function around a local one.
                let anonymousContextCount = context.isInsideFunction ? 2 : declarationNode.isPrivateDeclaration ? 1 : 0
                contextCount += 1 + anonymousContextCount
            }
            switch context.node.kind {
            case .module:
                break
            case .extension:
                // Its parent is the module, and the type it extends is no
                // context of the declaration's.
                if isParent {
                    contextCount += 1
                }
                isParent = false
                guard let extendedType = context.node.children.at(1) else { break }
                declarationNode = extendedType
                nestingDepth += 1
                continue
            default:
                declarationNode = context.node
                nestingDepth += 1
                continue
            }
            break
        }
        guard contextCount <= Self.longestContextChain else {
            throw UnreadableRecordError(reason: "it is declared inside more types than a reader follows")
        }
        self.nestingDepth = nestingDepth
    }

    private static func scope(_ contextNode: Node) throws -> Scope {
        switch contextNode.kind {
        case .module:
            guard let moduleName = contextNode.text, !moduleName.isEmpty else { break }
            return .module(name: moduleName)
        case .extension:
            guard let moduleName = contextNode.children.at(0)?.text, !moduleName.isEmpty, let extendedType = contextNode.children.at(1),
                  Swift3Mangling.isTypeDeclaration(extendedType)
            else { break }
            return .extension(moduleName: moduleName, extendedType: extendedType)
        case _ where Swift3Mangling.isTypeDeclaration(contextNode):
            return .type(contextNode)
        default:
            break
        }
        throw UnreadableRecordError(reason: "it is declared in something no descriptor stands for, a \(contextNode.kind)")
    }
}

extension Node {
    /// Whether the declaration, of a type or a protocol, has a private
    /// discriminator in its name. The struct the importer makes for an error
    /// enum has a name of parts as well.
    fileprivate var isPrivateDeclaration: Bool {
        guard let nameNode = children.at(1) else { return false }
        return nameNode.kind != .identifier && nameNode.kind != .relatedEntityDeclName
    }
}
