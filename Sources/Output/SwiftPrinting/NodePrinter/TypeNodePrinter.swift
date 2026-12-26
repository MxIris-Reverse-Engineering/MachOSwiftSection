import SwiftDeclaration
import Foundation
import Demangling
import Semantic

typealias SemanticTypeNodePrinter = TypeNodePrinter<SemanticString>

struct TypeNodePrinter<Target: NodePrinterTarget>: InterfaceNodePrintable {
    typealias Context = InterfaceNodePrinterContext<Target>

    var target = Target()

    var context = Context()

    private(set) weak var delegate: (any NodePrintableDelegate)?

    /// `genericSignature` is the one the printed node is a requirement of,
    /// which says which parameters are packs.
    init(delegate: (any NodePrintableDelegate)? = nil, isProtocol: Bool = false, requirementOf genericSignature: Node? = nil) {
        self.delegate = delegate
        context.usesModuleSelectors = delegate?.usesModuleSelectors ?? false
        context.usesExistentialAny = delegate?.usesExistentialAny ?? false
        context.cImportedTypeNameSpelling = delegate?.cImportedTypeNameSpelling ?? .swiftName
        context.isProtocol = isProtocol
        if let genericSignature { rememberPackParameters(of: genericSignature) }
    }

    mutating func printRoot(_ node: Node) async throws -> Target {
        await printName(node)
        return target
    }
}
