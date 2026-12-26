import SwiftDeclaration
import Foundation
import Demangling
import Semantic

/// File-scoped because a generic type cannot hold a static stored property,
/// and a computed property returning the literal rebuilds the `Set` (an
/// allocation plus hashing) on every access — measured at about 70 ns against
/// 17 ns for a once-initialized constant on Swift 6.4 (proposal 0035).
private let subscriptDeclarationNodeKinds: Set<Node.Kind> = [.subscript]

typealias SemanticSubscriptNodePrinter = SubscriptNodePrinter<SemanticString>

struct SubscriptNodePrinter<Target: NodePrinterTarget>: MemberDeclarationNodePrintable {
    typealias Context = InterfaceNodePrinterContext<Target>

    var target = Target()

    var context = Context()

    private(set) weak var delegate: (any NodePrintableDelegate)?

    let isFinal: Bool

    let isOverride: Bool

    let isClassMember: Bool

    private let accessorKeywords: AccessorBlockKeywords

    private let indentation: Int

    static var declarationNodeKinds: Set<Node.Kind> { subscriptDeclarationNodeKinds }

    init(isOverride: Bool, isClassMember: Bool = false, isFinal: Bool = false, accessorKeywords: AccessorBlockKeywords, indentation: Int, parameterPackNames: Set<String> = [], delegate: (any NodePrintableDelegate)? = nil) {
        self.isOverride = isOverride
        self.isClassMember = isClassMember
        self.isFinal = isFinal
        self.accessorKeywords = accessorKeywords
        self.indentation = indentation
        self.delegate = delegate
        context.usesModuleSelectors = delegate?.usesModuleSelectors ?? false
        context.usesExistentialAny = delegate?.usesExistentialAny ?? false
        context.cImportedTypeNameSpelling = delegate?.cImportedTypeNameSpelling ?? .swiftName
        context.knownPackParameterNames = parameterPackNames
    }

    init(isOverride: Bool, isClassMember: Bool = false, isFinal: Bool = false, hasSetter: Bool, indentation: Int, delegate: (any NodePrintableDelegate)? = nil) {
        self.init(isOverride: isOverride, isClassMember: isClassMember, isFinal: isFinal, accessorKeywords: .getter(hasSetter: hasSetter), indentation: indentation, delegate: delegate)
    }

    mutating func printDeclaration(_ node: Node) async throws {
        target.write("subscript", context: .context(state: .printKeyword))

        var subscriptNode = node
        if subscriptNode.children.at(1)?.isKind(of: .labelList) == false {
            subscriptNode = NodeBuilder(subscriptNode).insertingChild(Node.create(kind: .labelList), at: 1)
        }

        if let type = subscriptNode.children.first(of: .type), let functionType = type.children.first {
            await printLabelList(name: subscriptNode, type: functionType, genericFunctionTypeList: nil)
        }
        await printWhereClause(of: subscriptNode)

        printAccessorBlock(accessorKeywords, indentation: indentation)
    }
}
