@_spi(Internals) import Demangling

extension Node {
    /// The nominal type this type tree instantiates, with the generic
    /// arguments of every level dropped — the shape a type's own descriptor
    /// and its members' symbols name it by: `Swift.Optional` for `A?`,
    /// `Swift.Array` for `[Swift.Int]`, `Outer.Inner` for `Outer<A>.Inner`.
    /// An extension context along the way keeps its module and signature and
    /// loses only its extended type's arguments.
    ///
    /// The result is the bare nominal, without a `Type` around it; a `Type`
    /// around the receiver is looked through. `nil` for a tree that names no
    /// nominal type.
    package func unboundNominal() -> Node? {
        Self.unboundNominal(of: Self.unwrappedType(self))
    }

    private static func unboundNominal(of node: Node) -> Node? {
        switch node.kind {
        case .boundGenericStructure, .boundGenericEnum, .boundGenericClass, .boundGenericOtherNominalType, .boundGenericTypeAlias:
            guard let unboundType = node.firstChild else { return nil }
            return unboundNominal(of: unwrappedType(unboundType))
        case .structure, .enum, .class, .typeAlias, .otherNominalType:
            guard node.children.count >= 2, let context = node.firstChild else { return node }
            let unboundContext = unboundNominal(of: context) ?? context
            guard unboundContext !== context else { return node }
            return Node.createTransient(kind: node.kind, children: [unboundContext] + node.children.dropFirst())
        case .extension:
            // `Extension(<module>, <extended type>, <signature>?)`.
            guard node.children.count >= 2, let extendedType = unboundNominal(of: unwrappedType(node.children[1])) else { return node }
            var children = Array(node.children)
            children[1] = extendedType
            return Node.createTransient(kind: .extension, children: children)
        default:
            return nil
        }
    }

    private static func unwrappedType(_ node: Node) -> Node {
        node.kind == .type ? (node.firstChild ?? node) : node
    }
}
