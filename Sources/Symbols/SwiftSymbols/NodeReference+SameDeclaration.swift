import Demangling

extension NodeReference {
    /// Whether this type and `other` are one declaration, whatever either says
    /// about the extensions and the generic arguments it is reached through.
    ///
    /// A symbol and a context descriptor name a type declared in a constrained
    /// extension differently. The mangler leaves out of the extension's
    /// signature what the extended type's own signature implies; the descriptor
    /// lists every requirement except those on marker protocols, which it does
    /// not record. The descriptor may bind the extended type's arguments
    /// instead (`where Element == Int`), and for a generic parameter that is
    /// `~Copyable` one of the two puts the type in an extension where the other
    /// puts it in the type itself. Compared as they stand, the two never match,
    /// and the type loses every member its symbols carry.
    ///
    /// None of that is needed to tell declarations apart: a module cannot
    /// declare one name twice in its extensions of a type, however they are
    /// constrained. So the names, the kinds, the private discriminators and the
    /// extending module decide, and signatures and generic arguments are left
    /// out. A context that is no type (a function, a closure, an anonymous
    /// context) is compared as it stands.
    package func namesSameDeclaration(as other: NodeReference) -> Bool {
        nameSameDeclaration(self, other) { $0.structurallyEquals($1) }
    }

    /// The same, for a type demangled outside a store.
    package func namesSameDeclaration(as other: Node) -> Bool {
        nameSameDeclaration(self, other) { $0.structurallyEquals($1) }
    }

    /// Whether this type and `other` are one type, the declarations in either
    /// compared by ``namesSameDeclaration(as:)`` and the generic arguments,
    /// tuple elements and the like one by one.
    ///
    /// Two types that differ only in the arguments of a type AROUND a nested
    /// one (`Box<Int>.Inner`, `Box<String>.Inner`) still pass for one, so a
    /// caller holding several candidates asks for structural equality first.
    package func namesSameType(as other: NodeReference) -> Bool {
        switch (kind, other.kind) {
        case (.type, _):
            guard let child = children.first else { return other.kind == .type && other.children.isEmpty }
            return child.namesSameType(as: other)
        case (_, .type):
            guard let child = other.children.first else { return false }
            return namesSameType(as: child)
        case (.structure, _), (.enum, _), (.class, _), (.protocol, _), (.otherNominalType, _), (.typeAlias, _):
            // A bound type has arguments the other lacks.
            return kind == other.kind && namesSameDeclaration(as: other)
        default:
            guard kind == other.kind, text == other.text, index == other.index, children.count == other.children.count else { return false }
            return zip(children, other.children).allSatisfy { $0.namesSameType(as: $1) }
        }
    }
}

/// Walks both names outward, one declaration at a time. `areEqual` compares
/// what is no context: a name, or a context that is not a type.
private func nameSameDeclaration<LeftNode: DemanglingNode, RightNode: DemanglingNode>(
    _ left: LeftNode,
    _ right: RightNode,
    areEqual: (LeftNode, RightNode) -> Bool
) -> Bool {
    var left = left.namedDeclaration
    var right = right.namedDeclaration
    while true {
        guard left.kind == right.kind else { return false }
        let contextIndex: Int
        switch left.kind {
        case .extension:
            // `extension(<extending module>, <extended type>, <signature>?)`
            contextIndex = 1
            guard left.children.count > contextIndex, right.children.count > contextIndex,
                  areEqual(left.children[0], right.children[0])
            else { return false }
        case .structure, .enum, .class, .protocol, .otherNominalType, .typeAlias:
            // `<kind>(<context>, <name>)`
            contextIndex = 0
            guard left.children.count > contextIndex, left.children.count == right.children.count,
                  zip(left.children, right.children).dropFirst().allSatisfy({ areEqual($0, $1) })
            else { return false }
        default:
            return areEqual(left, right)
        }
        left = left.children[contextIndex].namedDeclaration
        right = right.children[contextIndex].namedDeclaration
    }
}

extension DemanglingNode {
    /// Whether the generic arguments of a type around this one are bound —
    /// the one way the name of a declaration can hold sugar (`[A].Segment`).
    package var bindsEnclosingArguments: Bool {
        var node = self
        while true {
            switch node.kind {
            case .boundGenericStructure, .boundGenericEnum, .boundGenericClass, .boundGenericProtocol, .boundGenericOtherNominalType, .boundGenericTypeAlias:
                return true
            case .type, .structure, .enum, .class, .protocol, .otherNominalType, .typeAlias:
                guard let child = node.children.first else { return false }
                node = child
            case .extension:
                guard node.children.count > 1 else { return false }
                node = node.children[1]
            default:
                return false
            }
        }
    }

    /// The declaration this type or context node names: without its `.type`
    /// wrapper, its generic arguments, and an extension by the module that
    /// declares the extended type — which a name may carry or leave out.
    fileprivate var namedDeclaration: Self {
        var node = self
        while true {
            switch node.kind {
            case .type, .boundGenericStructure, .boundGenericEnum, .boundGenericClass, .boundGenericProtocol, .boundGenericOtherNominalType, .boundGenericTypeAlias:
                guard let child = node.children.first else { return node }
                node = child
            case .extension:
                guard node.children.count > 1, let extendingModuleName = node.children[0].text,
                      node.children[1].declaringModuleName == extendingModuleName
                else { return node }
                node = node.children[1]
            default:
                return node
            }
        }
    }

    /// The name of the module declaring the type this node names: the one an
    /// extension around it belongs to, or else the outermost context. `nil` for
    /// a type declared in a function or another local context.
    private var declaringModuleName: String? {
        var node = self
        while true {
            switch node.kind {
            case .module:
                return node.text
            case .type, .boundGenericStructure, .boundGenericEnum, .boundGenericClass, .boundGenericProtocol, .boundGenericOtherNominalType, .boundGenericTypeAlias,
                 .structure, .enum, .class, .protocol, .otherNominalType, .typeAlias, .extension:
                guard let child = node.children.first else { return nil }
                node = child
            default:
                return nil
            }
        }
    }
}
