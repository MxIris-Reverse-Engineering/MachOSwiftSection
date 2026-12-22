@_spi(Internals) import Demangling

// Where a generic-argument substitution over a demangled type may reach.
//
// A type tree can carry DECLARATIONS as well as types: an opaque type names
// the function or property whose `some` result it is
// (`opaqueReturnTypeOf(<declaration>)`), a local type hangs off the method
// declaring it, and a type declared in a constrained extension carries the
// extension's signature. Each spells the parameters of its OWN generic
// context, and one substitution's `(depth, index)` coincides with them all
// the time — `popoverCore(…)`'s own `Content` is `qd__`, the parameter
// `(1, 0)`, exactly what the outer `popover(…)`'s opaque type binds to the
// client's content view. Substituted, the declaration names one that exists
// nowhere: its remangled descriptor symbol is in no image, the expansion
// stopped there, and the interface printed that wrong name in
// `@_opaqueReturnTypeOf("…")`.
//
// The type arguments AROUND a declaration are still the substitution's: the
// demangler hangs a bound parent's argument list on the declaration's context
// (`function(boundGenericStructure(Outer, [A]), f, <signature>)`), and an
// opaque type's own arguments sit beside the declaration it names, in its
// type list. So the boundary is drawn per child, not per node.

extension Node {
    /// Whether a generic-argument substitution walking down from this node
    /// may enter the child at `childIndex`.
    ///
    /// No for anything an `opaqueReturnTypeOf` holds — the declaration, by
    /// its mangling. For a declaration (a function, an initializer, a
    /// subscript, a property, a closure, a default-argument or property
    /// initializer), its context alone: the name, labels and signature that
    /// follow are the declaration's own. For an extension context, all but
    /// its generic signature. Yes everywhere else.
    package func admitsGenericSubstitution(intoChildAt childIndex: Int) -> Bool {
        switch kind {
        case .opaqueReturnTypeOf:
            return false
        case .extension:
            // `extension(module, extended type, signature?)` — the extended
            // type may carry a bound parent's arguments; the signature is the
            // extension's.
            return childIndex < 2
        case .function,
             .constructor,
             .allocator,
             .subscript,
             .variable,
             .explicitClosure,
             .implicitClosure,
             .defaultArgumentInitializer,
             .initializer,
             .propertyWrapperBackingInitializer,
             .propertyWrapperInitFromProjectedValue:
            return childIndex == 0
        default:
            return true
        }
    }

    /// This tree with every generic parameter `argument(for:)` answers for
    /// replaced by the answer, never inside a declaration the tree names
    /// (``admitsGenericSubstitution(intoChildAt:)``). A parameter the closure
    /// answers `nil` for stays as it is.
    ///
    /// `argument(for:)` receives the `dependentGenericParamType` node and
    /// answers the node that takes its place — inside the parameter's own
    /// `.type` envelope, so an answer carries none of its own.
    ///
    /// Top-down, so a declaration's subtree is never entered, and memoized by
    /// node identity, because a demangled tree is a DAG: a subtree shared
    /// through a substitution back-reference is substituted once. A subtree
    /// with nothing to substitute comes back as the same instance. Walked
    /// with an explicit stack: the trees come from arbitrary binaries, and
    /// this runs on whatever thread its caller is on.
    package func substitutingGenericParameters(_ argument: (Node) -> Node?) -> Node {
        var substitutedNodesBySourceIdentity: [ObjectIdentifier: Node] = [:]

        /// The node's substitution when it needs no walk of its own children.
        func settledSubstitution(of node: Node) -> Node? {
            if let substitutedNode = substitutedNodesBySourceIdentity[ObjectIdentifier(node)] {
                return substitutedNode
            }
            if node.kind == .dependentGenericParamType {
                let substitutedNode = argument(node) ?? node
                substitutedNodesBySourceIdentity[ObjectIdentifier(node)] = substitutedNode
                return substitutedNode
            }
            return node.children.isEmpty ? node : nil
        }

        if let settledRoot = settledSubstitution(of: self) {
            return settledRoot
        }

        var frames: [GenericParameterSubstitutionFrame] = [GenericParameterSubstitutionFrame(sourceNode: self)]
        var completedNode: Node?
        while var frame = frames.popLast() {
            let sourceChildren = frame.sourceNode.children
            if let substitutedChild = completedNode {
                if substitutedChild !== sourceChildren[frame.nextChildIndex - 1] {
                    frame.hasSubstitutedChild = true
                }
                frame.substitutedChildren.append(substitutedChild)
                completedNode = nil
            }

            if frame.nextChildIndex < sourceChildren.count {
                let childIndex = frame.nextChildIndex
                let sourceChild = sourceChildren[childIndex]
                frame.nextChildIndex += 1
                frames.append(frame)
                if !frame.sourceNode.admitsGenericSubstitution(intoChildAt: childIndex) {
                    completedNode = sourceChild
                } else if let settledChild = settledSubstitution(of: sourceChild) {
                    completedNode = settledChild
                } else {
                    frames.append(GenericParameterSubstitutionFrame(sourceNode: sourceChild))
                }
                continue
            }

            // A node's children and contents are mutually exclusive, so a
            // node rebuilt from its children alone loses nothing.
            let substitutedNode = frame.hasSubstitutedChild
                ? Node.createTransient(kind: frame.sourceNode.kind, children: frame.substitutedChildren)
                : frame.sourceNode
            substitutedNodesBySourceIdentity[ObjectIdentifier(frame.sourceNode)] = substitutedNode
            completedNode = substitutedNode
        }
        // The loop only ends once the root's frame has completed.
        return completedNode ?? self
    }
}

/// One node's in-progress substitution.
private struct GenericParameterSubstitutionFrame {
    let sourceNode: Node
    var nextChildIndex = 0
    var substitutedChildren: [Node] = []
    var hasSubstitutedChild = false
}
