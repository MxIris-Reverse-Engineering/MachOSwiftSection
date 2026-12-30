@_spi(Internals) import Demangling

/// Leaves out whose an associated type is: `A.Element` for
/// `A.Sequence.Element`.
///
/// Swift 3.0 to 4.0 wrote the protocol where the parameter conforms to more
/// than one, and in the names for reflection always. So one constraint, or the
/// type declared in an extension with it, can have two names in a file. Two
/// trees are of the same thing when this makes them equal.
final class AssociatedTypeProtocolRemover: Node.Rewriter {
    override func visit(_ node: Node) -> Node {
        guard node.kind == .dependentAssociatedTypeRef, node.children.count > 1, let nameNode = node.children.first else { return node }
        return .createTransient(kind: node.kind, child: nameNode)
    }
}
