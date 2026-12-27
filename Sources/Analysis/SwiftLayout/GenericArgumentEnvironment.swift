import Demangling
@_spi(Internals) import SwiftInspection

/// A generic parameter's position in a generic signature: its declaration
/// `depth` (0 = the type's own parameters, 1+ = an enclosing generic context)
/// and `index` within that depth.
struct GenericParameterKey: Hashable {
    let depth: UInt64
    let index: UInt64
}

/// Maps a generic type's `(depth, index)` parameters to the concrete arguments
/// of a specific instantiation, enabling purely *syntactic* substitution of
/// `dependentGenericParamType` nodes in a field's demangled type tree — no
/// metadata accessor, no protocol witness tables, no runtime.
///
/// Built from an instantiated type node: each `boundGeneric*` level along the
/// nominal context chain carries that level's source-level arguments in a
/// `.typeList`, ordered by declaration. The demangler wraps exactly the
/// parameter-declaring levels in `boundGeneric*` nodes (a nesting level that
/// declares no parameters gets no wrapper), and generic-parameter depth counts
/// exactly those levels outermost-first — so the i-th argument of the d-th
/// bound-generic level (outermost = 0) maps to the parameter
/// `(depth: d, index: i)`, the exact coordinates the field records'
/// `dependentGenericParamType` nodes reference. This covers both a plain
/// bound generic (`Foo<Int>`, one level) and a nested type of a specialized
/// parent (`Environment<Bool>.Content`, a plain `.enum` node whose *context*
/// is the bound-generic level).
///
/// Scope: three argument kinds per level:
/// - plain **type** arguments (`Foo<Int>`),
/// - **value** arguments (`Foo<5>`) — bound as `.integer` / `.negativeInteger`
///   nodes and consumed by the resolver's fixed-array formulas,
/// - **pack** arguments (`Foo<Pack{Int, String}>`) — bound as flat `.pack`
///   nodes. Substitution expands concrete pack expansions in place: a tuple
///   element `repeat each T` flattens into the pack's elements (with the
///   runtime's single-unlabeled-element tuple collapse), and a pack literal
///   containing an expansion (the `Foo<repeat each T>` forwarding shape)
///   flattens into a concrete pack.
///
/// An argument that cannot be modelled (a pack that itself still contains an
/// unexpanded expansion) degrades the whole environment to `.empty` so the
/// type's fields stay `.unknown` rather than risk a positional misalignment —
/// matching the engine's existing per-field degradation.
struct GenericArgumentEnvironment {
    let substitutions: [GenericParameterKey: Node]

    /// Parameters known to be class-bound (`T: AnyObject`, `T: SomeClass`,
    /// `T: SomeClassBoundProtocol`) from the enclosing descriptor's requirement
    /// signature. An unsubstituted reference to one rewrites to a placeholder
    /// class node — every class instantiation lays out as the same single
    /// object reference, so the exact layout is known without an argument.
    /// Substitutions always take precedence; the keys only catch what no
    /// argument covers. Populated by `augmented(withRequirementFacts:)`
    /// from `ClassBoundGenericParameterAnalysis`.
    let classBoundParameterKeys: Set<GenericParameterKey>

    init(
        substitutions: [GenericParameterKey: Node],
        classBoundParameterKeys: Set<GenericParameterKey> = []
    ) {
        self.substitutions = substitutions
        self.classBoundParameterKeys = classBoundParameterKeys
    }

    static let empty = GenericArgumentEnvironment(substitutions: [:])

    var isEmpty: Bool { substitutions.isEmpty && classBoundParameterKeys.isEmpty }

    /// This environment augmented with a descriptor's requirement-signature
    /// layout facts — applied by the field-reading entry points for the
    /// descriptor whose fields are being laid out. Class-bound keys merge into
    /// the placeholder-class set; concrete same-type pins (`T == Date`) merge
    /// as real substitutions, but only for parameters the instantiation node
    /// did not already substitute (a genuine instantiation argument wins — it
    /// cannot contradict a same-type pin anyway).
    func augmented(withRequirementFacts facts: RequirementSignatureLayoutFacts) -> GenericArgumentEnvironment {
        guard !facts.isEmpty else { return self }
        var mergedSubstitutions = substitutions
        for (key, node) in facts.concreteSameTypeSubstitutions where mergedSubstitutions[key] == nil {
            mergedSubstitutions[key] = node
        }
        return GenericArgumentEnvironment(
            substitutions: mergedSubstitutions,
            classBoundParameterKeys: classBoundParameterKeys.union(facts.classBoundParameterKeys)
        )
    }

    /// Derives the substitution map from an instantiated type node: the node's
    /// own `boundGeneric*` argument list (if any) plus the argument lists of
    /// every bound-generic level along its context chain — through an
    /// extension context into the type it extends — bound at their
    /// generic-signature depths (outermost level = depth 0; see
    /// `GenericArgumentBinding.argumentListsByLevel(ofInstantiatedTypeNode:)`).
    /// Returns `.empty` for a node with no instantiated level, or one whose
    /// arguments cannot all be modelled.
    static func make(forInstantiatedTypeNode node: Node) -> GenericArgumentEnvironment {
        make(forArgumentListsByDepth: GenericArgumentBinding.argumentListsByLevel(ofInstantiatedTypeNode: node))
    }

    /// The substitution map of an instantiation's argument lists, one per
    /// depth, outermost first — the shape `GenericArgumentBinding` carries.
    static func make(forBinding binding: GenericArgumentBinding) -> GenericArgumentEnvironment {
        make(forArgumentListsByDepth: binding.argumentsByDepth)
    }

    private static func make(forArgumentListsByDepth argumentListsByDepth: [[Node]]) -> GenericArgumentEnvironment {
        guard !argumentListsByDepth.isEmpty else { return .empty }
        var substitutions: [GenericParameterKey: Node] = [:]
        for (depth, arguments) in argumentListsByDepth.enumerated() {
            for (index, argument) in arguments.enumerated() {
                // Bail on any argument that cannot be substituted positionally:
                // those occupy parameter ordinals too, so degrade the whole
                // instantiation rather than misindex.
                guard let inner = substitutableInnerArgument(of: argument) else { return .empty }
                substitutions[GenericParameterKey(depth: UInt64(depth), index: UInt64(index))] = inner
            }
        }
        return GenericArgumentEnvironment(substitutions: substitutions)
    }

    /// Builds the depth-0 substitution map directly from a list of concrete
    /// arguments (ordered by declaration), as supplied by a caller that holds a
    /// generic type descriptor and its instantiation arguments rather than a
    /// `boundGeneric*` node. Each argument must be a `.type`-wrapped type,
    /// value, or flat pack node; anything else degrades the whole environment
    /// to `.empty`, matching `make(forInstantiatedTypeNode:)`. An empty
    /// argument list yields `.empty` (nothing to substitute).
    static func make(forDepthZeroTypeArguments arguments: [Node]) -> GenericArgumentEnvironment {
        guard !arguments.isEmpty else { return .empty }
        var substitutions: [GenericParameterKey: Node] = [:]
        for (index, argument) in arguments.enumerated() {
            // Bail on any argument that cannot be substituted positionally:
            // those occupy parameter ordinals too, so degrade the whole
            // instantiation rather than misindex.
            guard let inner = substitutableInnerArgument(of: argument) else { return .empty }
            substitutions[GenericParameterKey(depth: 0, index: UInt64(index))] = inner
        }
        return GenericArgumentEnvironment(substitutions: substitutions)
    }

    /// Deep-rewrites `node`, replacing every `dependentGenericParamType` whose
    /// `(depth, index)` is bound in this environment with the corresponding
    /// concrete argument, and expanding concrete pack expansions inside tuple
    /// and pack nodes along the way. Parameters not in the map (e.g. depth > 0)
    /// are left intact, so they later degrade to `.unknown` as before.
    func substituting(in node: Node) -> Node {
        guard !isEmpty else { return node }
        return substitute(node)
    }

    /// `substituting(in:)` for a tree that is laid out rather than printed: every
    /// metatype an argument brings along is marked thick.
    ///
    /// A field spelled `Int.Type` is thin and takes no storage. The same type
    /// standing for a generic parameter is stored the way the parameter is, as a
    /// metadata pointer (SIL's `TypeLowering.cpp`, `visitMetatypeType` under an
    /// opaque abstraction pattern), and the substituted tree alone no longer tells
    /// the two apart: `Pair<Int.Type>` was laid out eight bytes short.
    func substitutingForLayout(in node: Node) -> Node {
        guard !isEmpty else { return node }
        return GenericArgumentEnvironment(
            substitutions: substitutions.mapValues(Self.markingMetatypesThick),
            classBoundParameterKeys: classBoundParameterKeys
        ).substitute(node)
    }

    /// `node` with the representation every metatype in it has when it stands for
    /// a type parameter.
    ///
    /// Stops where a substitution does (`admitsGenericSubstitution(intoChildAt:)`):
    /// a local type is looked up by the spelling of the function declaring it, and
    /// a `Value.Type` among that function's parameters is no storage.
    static func markingMetatypesThick(in node: Node) -> Node {
        if node.kind == .metatype, node.children.count == 1 {
            return Node.create(kind: .metatype, children: [Node.create(kind: .metatypeRepresentation, text: thickMetatypeRepresentation)] + node.children)
        }
        var hasChildrenChanged = false
        let markedChildren = node.children.enumerated().map { childIndex, child in
            guard node.admitsGenericSubstitution(intoChildAt: childIndex) else { return child }
            let markedChild = markingMetatypesThick(in: child)
            if markedChild !== child { hasChildrenChanged = true }
            return markedChild
        }
        return hasChildrenChanged ? Node.create(kind: node.kind, children: markedChildren) : node
    }

    static let thickMetatypeRepresentation = "@thick"

    // MARK: - Top-down substitution

    /// The substitution recursion is hand-rolled and top-down (rather than a
    /// bottom-up `Node.Rewriter`) because pack expansion is context-sensitive:
    /// inside expansion instance `i`, a pack-bound parameter reference resolves
    /// to the pack's `i`-th element, not to the whole pack. A bottom-up pass
    /// would have already replaced the pattern's references with whole `.pack`
    /// nodes, making them indistinguishable from literal pack arguments in
    /// nested shapes like `(repeat Pair<each T>)`.
    private func substitute(_ node: Node) -> Node {
        switch node.kind {
        case .dependentGenericParamType:
            if let substituted = substitutionValue(for: node) { return substituted }
            // A class-bound parameter with no substitution still has an exact
            // layout — one object reference — so stand a placeholder class in
            // for it. The resolver never reads a class node's name (a class
            // field is a single pointer, not recursed), so the placeholder's
            // spelling is inert.
            if isClassBoundParameter(node) { return Self.classBoundParameterPlaceholderNode() }
            return node
        case .metatype:
            // A metatype's layout is decided by its instance's *syntactic* kind
            // (archetype / class → thick one pointer; concrete value type →
            // thin zero-sized), and is fixed across instantiations: `T.Type` is
            // 8 bytes in every `Foo<…>`. Substituting the instance would erase
            // that — an archetype `T.Type` would look like a concrete
            // `Int.Type` and wrongly lower thin. Leave the metatype intact and
            // let `metatypeLayout` classify it from the unsubstituted instance.
            return node
        case .tuple:
            return substituteTuple(node)
        case .pack:
            return substitutePack(node)
        default:
            return substitutingChildren(of: node)
        }
    }

    private func substitutionValue(for parameterNode: Node) -> Node? {
        guard
            let depth = parameterNode.firstChild?.index,
            let index = parameterNode.children.at(1)?.index
        else {
            return nil
        }
        return substitutions[GenericParameterKey(depth: depth, index: index)]
    }

    private func isClassBoundParameter(_ parameterNode: Node) -> Bool {
        guard
            let depth = parameterNode.firstChild?.index,
            let index = parameterNode.children.at(1)?.index
        else {
            return false
        }
        return classBoundParameterKeys.contains(GenericParameterKey(depth: depth, index: index))
    }

    /// The qualified name of `classBoundParameterPlaceholderNode()`. No
    /// nominal type has it — `AnyObject` is a type alias of a builtin, which
    /// no extension can conform to anything — so no image records a
    /// conformance of the stand-in, and a witness lookup for it is answered
    /// without one (`ImageUniverse.resolveAssociatedTypeWitness(conformingName:protocolName:associatedTypeName:)`).
    static let classBoundParameterPlaceholderQualifiedName = "Swift.AnyObject"

    /// The stand-in substituted for an unbound class-constrained parameter. Any
    /// class reference has the identical stored layout (`.pointerSized`, with
    /// the heap-object extra-inhabitant count), and the resolver stops at every
    /// class node without reading its name — the spelling exists only for cache
    /// keys, diagnostics and `classBoundParameterPlaceholderQualifiedName`.
    static func classBoundParameterPlaceholderNode() -> Node {
        Node.create(kind: .class, children: [
            Node.create(kind: .module, text: "Swift"),
            Node.create(kind: .identifier, text: "AnyObject"),
        ])
    }

    /// Never enters a declaration the tree names — an opaque type's defining
    /// function, a local type's enclosing method, a constrained extension's
    /// signature (`admitsGenericSubstitution(intoChildAt:)`): their
    /// parameters are their own, and a declaration rewritten with the
    /// instantiation's arguments names one no image has.
    private func substitutingChildren(of node: Node) -> Node {
        var rewrittenChildren: [Node] = []
        rewrittenChildren.reserveCapacity(node.children.count)
        var hasChildrenChanged = false
        for (childIndex, child) in node.children.enumerated() {
            guard node.admitsGenericSubstitution(intoChildAt: childIndex) else {
                rewrittenChildren.append(child)
                continue
            }
            let rewrittenChild = substitute(child)
            if rewrittenChild !== child { hasChildrenChanged = true }
            rewrittenChildren.append(rewrittenChild)
        }
        guard hasChildrenChanged else { return node }
        return Node.create(kind: node.kind, children: rewrittenChildren)
    }

    /// Substitutes a tuple node, flattening any element that is a concrete
    /// pack expansion. Mirrors the type system's substitution semantics:
    /// `(repeat each T)` with `T = Pack{Int, Bool}` becomes `(Int, Bool)`; an
    /// expansion over an empty pack vanishes; and a tuple that flattens to
    /// exactly one unlabeled element collapses to that element (one-element
    /// unlabeled tuples do not exist — the runtime returns the element's
    /// metadata for them). An expansion whose count is not concretely bound is
    /// left in place so the resolver degrades that field.
    private func substituteTuple(_ tupleNode: Node) -> Node {
        let containsExpansionElement = tupleNode.children.contains { packExpansionOfTupleElement($0) != nil }
        guard containsExpansionElement else { return substitutingChildren(of: tupleNode) }

        var flattenedElements: [Node] = []
        var hasAnyLabel = false
        var hasUnexpandedExpansion = false
        for element in tupleNode.children {
            if element.kind == .tupleElement, element.children.contains(where: { $0.kind == .tupleElementName }) {
                hasAnyLabel = true
            }
            guard let expansion = packExpansionOfTupleElement(element) else {
                flattenedElements.append(substitute(element))
                continue
            }
            guard let instances = expandedInstances(of: expansion) else {
                // Not concretely expandable here (unbound count, or a pack
                // value too short) — keep the element untouched so the
                // resolver reports `genericParameterUnsubstituted`.
                flattenedElements.append(element)
                hasUnexpandedExpansion = true
                continue
            }
            for instance in instances {
                flattenedElements.append(Node.create(kind: .tupleElement, child: Node.create(kind: .type, child: instance)))
            }
        }

        // The single-unlabeled-element collapse. Only reachable through an
        // actual expansion (written source cannot form a one-element tuple).
        if
            !hasAnyLabel,
            !hasUnexpandedExpansion,
            flattenedElements.count == 1,
            let onlyElementType = flattenedElements[0].children.first(where: { $0.kind == .type }),
            let onlyElementInner = onlyElementType.firstChild
        {
            return onlyElementInner
        }
        return Node.create(kind: .tuple, children: flattenedElements)
    }

    /// Substitutes a pack literal, splicing any expansion child into its
    /// concrete instances — the `Foo<repeat each T>` forwarding shape, whose
    /// argument pack is `Pack{PackExpansion(…)}` and must flatten to
    /// `Pack{Int, Bool}` before it can bind `Foo`'s own pack parameter.
    private func substitutePack(_ packNode: Node) -> Node {
        let containsExpansionChild = packNode.children.contains { packExpansionOfTypeWrappedChild($0) != nil }
        guard containsExpansionChild else { return substitutingChildren(of: packNode) }

        var flattenedChildren: [Node] = []
        for child in packNode.children {
            guard let expansion = packExpansionOfTypeWrappedChild(child) else {
                flattenedChildren.append(substitute(child))
                continue
            }
            guard let instances = expandedInstances(of: expansion) else {
                // Leave the whole pack untouched: a partially flattened pack
                // would silently shift the remaining argument positions.
                return packNode
            }
            for instance in instances {
                flattenedChildren.append(Node.create(kind: .type, child: instance))
            }
        }
        return Node.create(kind: .pack, children: flattenedChildren)
    }

    /// Expands one `packExpansion` node into its per-element pattern
    /// instances, or `nil` when the expansion is not concretely bound in this
    /// environment. The expansion's children are the (bare, unwrapped) pattern
    /// and count types; the count must substitute to a concrete `.pack`, and
    /// instance `i` substitutes the pattern with every pack-bound parameter
    /// mapped to its `i`-th element.
    private func expandedInstances(of expansion: Node) -> [Node]? {
        guard
            expansion.children.count == 2,
            let pattern = expansion.firstChild,
            let count = expansion.children.at(1)
        else {
            return nil
        }
        let substitutedCount = substitute(count)
        guard substitutedCount.kind == .pack else { return nil }
        var instances: [Node] = []
        instances.reserveCapacity(substitutedCount.children.count)
        for elementIndex in 0 ..< substitutedCount.children.count {
            guard let elementEnvironment = packElementEnvironment(atIndex: elementIndex) else { return nil }
            instances.append(elementEnvironment.substitute(pattern))
        }
        return instances
    }

    /// This environment with every pack-bound parameter narrowed to its
    /// `index`-th element — the substitution context inside expansion instance
    /// `index`. Non-pack bindings pass through unchanged. Returns `nil` when a
    /// pack value does not cover `index` (a malformed tree; degrade rather
    /// than misindex).
    private func packElementEnvironment(atIndex index: Int) -> GenericArgumentEnvironment? {
        var elementSubstitutions = substitutions
        for (key, value) in substitutions where value.kind == .pack {
            guard
                let elementType = value.children.at(index),
                elementType.kind == .type,
                let elementInner = elementType.firstChild
            else {
                return nil
            }
            elementSubstitutions[key] = elementInner
        }
        return GenericArgumentEnvironment(
            substitutions: elementSubstitutions,
            classBoundParameterKeys: classBoundParameterKeys
        )
    }

    // MARK: - Node shape helpers

    /// The unwrapped inner node of a `.type`-wrapped argument, or `nil` if the
    /// argument cannot serve as a positional substitution value. Plain types,
    /// value arguments (`.integer` / `.negativeInteger`), and *flat* packs are
    /// accepted; a pack still containing an expansion (an unresolved forwarding
    /// shape) is not. The inner is returned unwrapped so a substitution leaves
    /// exactly one `.type` wrapper (the one already surrounding the replaced
    /// parameter).
    private static func substitutableInnerArgument(of argument: Node) -> Node? {
        guard argument.kind == .type, let inner = argument.firstChild else { return nil }
        switch inner.kind {
        case .packExpansion, .typeList:
            return nil
        case .pack:
            let isFlat = inner.children.allSatisfy { child in
                child.kind == .type && child.firstChild?.kind != .packExpansion
            }
            return isFlat ? inner : nil
        default:
            return inner
        }
    }

    /// The `.packExpansion` node of a `.tupleElement` whose type is an
    /// expansion, `nil` otherwise.
    private func packExpansionOfTupleElement(_ element: Node) -> Node? {
        guard element.kind == .tupleElement else { return nil }
        guard let typeNode = element.children.first(where: { $0.kind == .type }) else { return nil }
        guard let inner = typeNode.firstChild, inner.kind == .packExpansion else { return nil }
        return inner
    }

    /// The `.packExpansion` node of a `.type`-wrapped pack-literal child that
    /// is an expansion, `nil` otherwise.
    private func packExpansionOfTypeWrappedChild(_ child: Node) -> Node? {
        guard child.kind == .type, let inner = child.firstChild, inner.kind == .packExpansion else { return nil }
        return inner
    }
}
