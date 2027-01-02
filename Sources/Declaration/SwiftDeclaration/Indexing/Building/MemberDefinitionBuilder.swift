import Demangling
@_spi(Internals) import SwiftSymbols
import MachOSwiftSection
import SwiftDeclarationRendering
import SwiftInspection
import OrderedCollections

package enum MemberDefinitionBuilder {
    /// The output of `variablesProduct(...)`: the computed-variable definitions
    /// plus the accessor groups that were suppressed because they are a stored
    /// property's (the property renders once, from the field descriptor, not
    /// from the accessor symbols). The suppressed groups carry
    /// the resolved method descriptors / vtable slots, so the caller can fold
    /// the dispatch facts (`final`, vtable comments, the lazy getter's
    /// caller-facing type) onto the matching `FieldDefinition` instead of
    /// discarding them.
    package struct VariablesBuildProduct {
        package let variables: [VariableDefinition]
        package let storedPropertyAccessorsByFieldName: [String: [Accessor]]
    }

    package static func variables(
        for memberSymbols: [MemberSymbol],
        dispatchLookups: ClassDispatchLookups = .init(),
        isGlobalOrStatic: Bool
    ) -> [VariableDefinition] {
        variablesProduct(
            for: memberSymbols,
            storedIn: [],
            dispatchLookups: dispatchLookups,
            isGlobalOrStatic: isGlobalOrStatic
        ).variables
    }

    /// `fields` are the stored properties the type's field descriptor lists:
    /// their accessors come back apart from the variables.
    package static func variablesProduct(
        for memberSymbols: [MemberSymbol],
        storedIn fields: [FieldDefinition],
        dispatchLookups: ClassDispatchLookups = .init(),
        isGlobalOrStatic: Bool
    ) -> VariablesBuildProduct {
        var variables: [VariableDefinition] = []
        var accessorsByVariable: [VariableIdentity: [Accessor]] = [:]
        let isMergedCopy = mergedCopyPredicate(among: memberSymbols)
        for memberSymbol in memberSymbols {
            let memberSubtree = memberSymbol.demangledNode.memberSubtree
            guard let variableNode = memberSubtree.first(of: .variable) else { continue }
            guard let name = variableNode.identifier else { continue }
            let kind = memberSubtree.accessorKind
            let node = memberSymbol.demangledNode
            let symbolOffset = memberSymbol.offset
            let (descriptor, vtableSlot, isPossibleOverride) = dispatchLookups.dispatch(forMemberNode: node, implementationOffset: symbolOffset, isMergedCopy: isMergedCopy(memberSymbol))
            let identity = VariableIdentity(name: name, privateDiscriminator: privateDiscriminator(ofVariable: variableNode))
            accessorsByVariable[identity, default: []].append(.init(kind: kind, symbol: memberSymbol.base.detachedFromSharedTable(), methodDescriptor: descriptor, offset: memberSymbol.protocolWitnessTableOffset, vtableOffset: vtableSlot?.offset, vtableOffsetBase: vtableSlot?.base ?? .metadata, isPossibleOverride: isPossibleOverride))
        }

        let storedPropertyIdentities = storedPropertyIdentities(among: accessorsByVariable, storedIn: fields)
        var storedPropertyAccessorsByFieldName: [String: [Accessor]] = [:]
        for (identity, symbolOrderedAccessors) in accessorsByVariable.sorted(by: { ($0.key.name, $0.key.privateDiscriminator ?? "") < ($1.key.name, $1.key.privateDiscriminator ?? "") }) {
            let name = identity.name
            // A SE-0400 init accessor goes last (evolution proposal
            // `init-accessor-recovery`): `accessors.first` answers for the
            // property's witness table offset, which an init accessor never
            // has. A stored property's group keeps it too — SwiftUICore keeps
            // a function under a stored property's init accessor name for the
            // clients that inlined a call to it.
            let accessors = symbolOrderedAccessors.filter { $0.kind != .initAccessor } + symbolOrderedAccessors.filter { $0.kind == .initAccessor }
            guard !storedPropertyIdentities.contains(identity) else {
                storedPropertyAccessorsByFieldName[name] = accessors
                continue
            }
            let nodes = accessors.map(\.symbol.demangledNode)
            // The declaration prints from a read accessor's node: a getter, or
            // the SE-0507 `borrow` that a property declaring it has instead.
            guard let node = nodes.first(where: { $0.memberSubtree.contains(.getter) || $0.memberSubtree.contains(.borrowAccessor) || !$0.memberSubtree.hasAccessor }) else { continue }
            var variableDefinition = VariableDefinition(node: node, name: name, accessors: accessors, isGlobalOrStatic: isGlobalOrStatic)
            if accessors.contains(where: { $0.methodDescriptor?.method?.layout.flags.isDynamic ?? false }) {
                variableDefinition.attributes.append(.dynamic)
            }
            variables.append(variableDefinition)
        }
        return VariablesBuildProduct(variables: variables, storedPropertyAccessorsByFieldName: storedPropertyAccessorsByFieldName)
    }

    /// Tells the accessor symbols that are a merged function's from those of
    /// the accessors themselves, where a member has both: each becomes an
    /// accessor, and the dispatch facts belong to one of them. A function has
    /// one definition for the two.
    private static func mergedCopyPredicate(among memberSymbols: [MemberSymbol]) -> (MemberSymbol) -> Bool {
        guard memberSymbols.contains(where: { OverrideSymbolMatcher.isMergedFunction($0.demangledNode) }) else { return { _ in false } }
        let unmergedMembers = Set(memberSymbols.lazy.map(\.demangledNode).filter { !OverrideSymbolMatcher.isMergedFunction($0) }.map(OverrideSymbolMatcher.memberJoinKey(for:)))
        return { memberSymbol in
            OverrideSymbolMatcher.isMergedFunction(memberSymbol.demangledNode) && unmergedMembers.contains(OverrideSymbolMatcher.memberJoinKey(for: memberSymbol.demangledNode))
        }
    }

    /// What tells one variable's accessors from another's: its name, and the
    /// discriminator of the file a private one was declared in. By name
    /// alone, the `private var counter` of two files — global, or static in
    /// two files' extensions of one type — were one variable carrying both
    /// accessor sets, and the other was printed nowhere.
    private struct VariableIdentity: Hashable {
        let name: String
        let privateDiscriminator: String?
    }

    /// Which of the variables are the stored properties `fields` lists: one
    /// for each field that has any of its name.
    ///
    /// A field record carries the name and no discriminator, and the name can
    /// be shared: a `private var cache` stored in the type beside a `private
    /// var cache` computed in another file's extension of it, which mangles
    /// as a member of the type itself. Taking every variable of the name for
    /// the stored one left the computed one printed nowhere, and gave the
    /// field whichever accessors came last — for a `lazy` property, whose
    /// type is read off its getter, a wrong type. Of several, the stored
    /// property is the one of the field's type; should that not tell them
    /// apart, the one with more kinds of accessor, a stored `var` having a
    /// setter and a `modify` beside its getter.
    ///
    /// The stored one need not be among them: the optimizer reads a private
    /// stored property in place and drops its accessors, which leaves the
    /// computed one alone with the name. A private variable whose type is
    /// another than the field's is therefore not the stored one, however few
    /// there are.
    private static func storedPropertyIdentities(among accessorsByVariable: [VariableIdentity: [Accessor]], storedIn fields: [FieldDefinition]) -> Set<VariableIdentity> {
        guard !fields.isEmpty else { return [] }
        let fieldsByName = Dictionary(fields.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        let identitiesByName = Dictionary(grouping: accessorsByVariable.keys.filter { fieldsByName[$0.name] != nil }, by: \.name)
        var storedPropertyIdentities: Set<VariableIdentity> = []
        for (name, identities) in identitiesByName {
            guard let field = fieldsByName[name] else { continue }
            let storedTypeNode = declaredTypeNode(of: field)
            func typeNodes(of identity: VariableIdentity) -> [NodeReference] {
                (accessorsByVariable[identity] ?? []).compactMap { accessor in
                    accessor.symbol.demangledNode.memberSubtree.first(of: .variable)?.children.first(of: .type).map { unwrappedTypeNode(of: $0) }
                }
            }
            let candidates = identities.filter { identity in
                identity.privateDiscriminator == nil || !typeNodes(of: identity).contains { areCertainlyDifferentTypes($0, storedTypeNode) }
            }
            guard candidates.count > 1 else {
                storedPropertyIdentities.formUnion(candidates)
                continue
            }
            func resemblance(of identity: VariableIdentity) -> (Int, Int) {
                // A type declared in a constrained extension is spelled one way
                // by the field record and another by the accessor.
                let typeResemblances = typeNodes(of: identity).map { typeNode in
                    typeNode.structurallyEquals(storedTypeNode) ? 2 : typeNode.namesSameType(as: storedTypeNode) ? 1 : 0
                }
                return (typeResemblances.max() ?? 0, Set((accessorsByVariable[identity] ?? []).map(\.kind)).count)
            }
            // Sorted first, so that two the evidence cannot tell apart are
            // decided the same way on every run.
            let identitiesInOrder = candidates.sorted { ($0.privateDiscriminator ?? "") < ($1.privateDiscriminator ?? "") }
            if let storedPropertyIdentity = identitiesInOrder.max(by: { resemblance(of: $0) < resemblance(of: $1) }) {
                storedPropertyIdentities.insert(storedPropertyIdentity)
            }
        }
        return storedPropertyIdentities
    }

    /// Whether two type trees, one read from a field record and one from a
    /// symbol, name two types and not one in two spellings.
    ///
    /// Certain only between nominal types and tuples of them, by the names
    /// alone: a descriptor and a symbol may put a type in different modules
    /// (`@_originallyDefinedIn`), and spell a private name, a constrained
    /// extension, a type of C's or one behind an accessor thunk differently.
    private static func areCertainlyDifferentTypes(_ firstTypeNode: NodeReference, _ secondTypeNode: NodeReference) -> Bool {
        guard let firstNames = plainNominalNames(in: firstTypeNode), let secondNames = plainNominalNames(in: secondTypeNode) else { return false }
        return firstNames != secondNames
    }

    /// The names of the nominal types `typeNode` is made of, in order; `nil`
    /// when it holds anything two spellings may differ in.
    private static func plainNominalNames(in typeNode: NodeReference) -> [String]? {
        switch typeNode.kind {
        case .identifier:
            return typeNode.text.map { [$0] }
        case .module:
            return typeNode.text == "__C" || typeNode.text == "__C_Synthesized" ? nil : []
        case .type, .typeList, .structure, .enum, .class, .boundGenericStructure, .boundGenericEnum, .boundGenericClass, .tuple, .tupleElement:
            var names: [String] = []
            for childNode in typeNode.children {
                guard let childNames = plainNominalNames(in: childNode) else { return nil }
                names += childNames
            }
            return names
        default:
            return nil
        }
    }

    /// The type a stored property is declared with, as its accessors spell
    /// it: the field record's without the `weak` or `unowned` around it, and
    /// for a `lazy` property the payload of its storage's `Optional`.
    private static func declaredTypeNode(of field: FieldDefinition) -> NodeReference {
        var typeNode = unwrappedTypeNode(of: field.typeNode)
        while [.weak, .unowned, .unmanaged].contains(typeNode.kind), let referentNode = typeNode.children.first {
            typeNode = unwrappedTypeNode(of: referentNode)
        }
        if field.flags.contains(.isLazy), typeNode.kind == .boundGenericEnum, let payloadNode = typeNode.children.at(1)?.children.first {
            typeNode = unwrappedTypeNode(of: payloadNode)
        }
        return typeNode
    }

    private static func unwrappedTypeNode(of typeNode: NodeReference) -> NodeReference {
        typeNode.kind == .type ? (typeNode.children.first ?? typeNode) : typeNode
    }

    /// The discriminator a private variable's name carries, read from the
    /// variable's own name child — its first child is its context, which
    /// may be private too.
    private static func privateDiscriminator(ofVariable variableNode: NodeReference) -> String? {
        variableNode.children.first { $0.kind == .privateDeclName }?.children.first?.text
    }

    package static func subscripts(
        for memberSymbols: [MemberSymbol],
        dispatchLookups: ClassDispatchLookups = .init(),
        isStatic: Bool
    ) -> [SubscriptDefinition] {
        var subscripts: [SubscriptDefinition] = []
        // OrderedDictionary (not a plain `Dictionary`) so the emitted subscript
        // order is deterministic: overloaded subscripts all share the name
        // "subscript", so they cannot be name-sorted like `variables`; plain
        // `Dictionary` iteration order is randomized per process and made the
        // interface output unstable across runs. Insertion order follows the
        // (deterministic) symbol order of `memberSymbols`.
        //
        // Keyed structurally, not by bare `NodeReference`: these symbols do not
        // all come from one store (a resilient witness or protocol requirement
        // arrives through `SymbolicDemangler.demangleSymbolReference`, i.e. a mini
        // store), and store-identity keys would file a subscript's getter and
        // setter into two separate buckets — the setter-only bucket then loses
        // the `contains(.getter)` test below and the accessor disappears.
        var accessorsByNode: OrderedDictionary<StructuralNodeReferenceKey, [Accessor]> = [:]
        let isMergedCopy = mergedCopyPredicate(among: memberSymbols)
        for memberSymbol in memberSymbols {
            let memberSubtree = memberSymbol.demangledNode.memberSubtree
            guard let subscriptNode = memberSubtree.first(of: .subscript).map(StructuralNodeReferenceKey.init) else { continue }
            let kind = memberSubtree.accessorKind
            let node = memberSymbol.demangledNode
            let symbolOffset = memberSymbol.offset
            let (descriptor, vtableSlot, isPossibleOverride) = dispatchLookups.dispatch(forMemberNode: node, implementationOffset: symbolOffset, isMergedCopy: isMergedCopy(memberSymbol))
            accessorsByNode[subscriptNode, default: []].append(.init(kind: kind, symbol: memberSymbol.base.detachedFromSharedTable(), methodDescriptor: descriptor, offset: memberSymbol.protocolWitnessTableOffset, vtableOffset: vtableSlot?.offset, vtableOffsetBase: vtableSlot?.base ?? .metadata, isPossibleOverride: isPossibleOverride))
        }

        for (_, accessors) in accessorsByNode {
            let nodes = accessors.map(\.symbol.demangledNode)
            guard let node = nodes.first(where: { $0.memberSubtree.contains(.getter) || $0.memberSubtree.contains(.borrowAccessor) }) else { continue }
            var subscriptDefinition = SubscriptDefinition(node: node, accessors: accessors, isStatic: isStatic)
            if accessors.contains(where: { $0.methodDescriptor?.method?.layout.flags.isDynamic ?? false }) {
                subscriptDefinition.attributes.append(.dynamic)
            }
            subscripts.append(subscriptDefinition)
        }
        return subscripts
    }

    package static func allocators(
        for memberSymbols: [MemberSymbol],
        dispatchLookups: ClassDispatchLookups = .init()
    ) -> [FunctionDefinition] {
        // Same dedup pattern as `functions(...)`: a merged-function thunk shares
        // the canonical `allocator` subtree, so the same init appears twice. Keep
        // the canonical (non-merged) entry when both are present. Structural keys
        // for the same reason as `subscripts(...)`: the thunk and its canonical
        // symbol need not have been demangled into the same store.
        var canonicalIndexByAllocatorNode: [StructuralNodeReferenceKey: Int] = [:]
        // OrderedDictionary so the merged-thunk tail is appended in deterministic
        // (symbol) order — plain `Dictionary` iteration is randomized per process.
        var pendingMergedByAllocatorNode: OrderedDictionary<StructuralNodeReferenceKey, MemberSymbol> = [:]
        var allocators: [FunctionDefinition] = []
        for memberSymbol in memberSymbols {
            guard let allocatorNode = memberSymbol.demangledNode.memberSubtree.first(of: .allocator).map(StructuralNodeReferenceKey.init) else { continue }
            let isMergedThunk = OverrideSymbolMatcher.isMergedFunction(memberSymbol.demangledNode)
            if isMergedThunk {
                if canonicalIndexByAllocatorNode[allocatorNode] == nil, pendingMergedByAllocatorNode[allocatorNode] == nil {
                    pendingMergedByAllocatorNode[allocatorNode] = memberSymbol
                }
                continue
            }
            if canonicalIndexByAllocatorNode[allocatorNode] != nil { continue }
            canonicalIndexByAllocatorNode[allocatorNode] = allocators.count
            allocators.append(makeAllocatorDefinition(from: memberSymbol, dispatchLookups: dispatchLookups))
        }
        for (allocatorNode, mergedSymbol) in pendingMergedByAllocatorNode where canonicalIndexByAllocatorNode[allocatorNode] == nil {
            allocators.append(makeAllocatorDefinition(from: mergedSymbol, dispatchLookups: dispatchLookups))
        }
        return allocators
    }

    private static func makeAllocatorDefinition(
        from memberSymbol: MemberSymbol,
        dispatchLookups: ClassDispatchLookups
    ) -> FunctionDefinition {
        let node = memberSymbol.demangledNode
        let symbolOffset = memberSymbol.offset
        let (descriptor, vtableSlot, isPossibleOverride) = dispatchLookups.dispatch(forMemberNode: node, implementationOffset: symbolOffset)
        var functionDefinition = FunctionDefinition(node: node, name: "", kind: .allocator, symbol: memberSymbol.base.detachedFromSharedTable(), isGlobalOrStatic: true, methodDescriptor: descriptor, offset: memberSymbol.protocolWitnessTableOffset, vtableOffset: vtableSlot?.offset, vtableOffsetBase: vtableSlot?.base ?? .metadata, isPossibleOverride: isPossibleOverride)
        if let methodDescriptor = descriptor?.method, methodDescriptor.layout.flags.isDynamic {
            functionDefinition.attributes.append(.dynamic)
        }
        return functionDefinition
    }

    package static func functions(
        for memberSymbols: [MemberSymbol],
        dispatchLookups: ClassDispatchLookups = .init(),
        isGlobalOrStatic: Bool
    ) -> [FunctionDefinition] {
        // Dedup pass: merged-function thunks (`.mergedFunction` root) share the
        // same inner `function` subtree as the canonical function symbol. Without
        // deduping, the same source-level declaration appears twice. Prefer the
        // canonical (non-merged) symbol when both exist; fall back to the merged
        // one when it's the only copy.
        // Structural keys for the same reason as `subscripts(...)`: the thunk and
        // its canonical symbol need not have been demangled into the same store.
        var canonicalIndexByFunctionNode: [StructuralNodeReferenceKey: Int] = [:]
        // OrderedDictionary so the merged-thunk tail is appended in deterministic
        // (symbol) order — plain `Dictionary` iteration is randomized per process.
        var pendingMergedByFunctionNode: OrderedDictionary<StructuralNodeReferenceKey, MemberSymbol> = [:]
        var functions: [FunctionDefinition] = []
        for memberSymbol in memberSymbols {
            guard let functionNode = memberSymbol.demangledNode.memberSubtree.first(of: .function).map(StructuralNodeReferenceKey.init), let name = functionNode.reference.identifier else { continue }
            let isMergedThunk = OverrideSymbolMatcher.isMergedFunction(memberSymbol.demangledNode)
            if isMergedThunk {
                if canonicalIndexByFunctionNode[functionNode] == nil, pendingMergedByFunctionNode[functionNode] == nil {
                    pendingMergedByFunctionNode[functionNode] = memberSymbol
                }
                continue
            }
            if canonicalIndexByFunctionNode[functionNode] != nil { continue }
            canonicalIndexByFunctionNode[functionNode] = functions.count
            functions.append(makeFunctionDefinition(from: memberSymbol, name: name, isGlobalOrStatic: isGlobalOrStatic, dispatchLookups: dispatchLookups))
        }
        for (functionNode, mergedSymbol) in pendingMergedByFunctionNode where canonicalIndexByFunctionNode[functionNode] == nil {
            guard let name = functionNode.reference.identifier else { continue }
            functions.append(makeFunctionDefinition(from: mergedSymbol, name: name, isGlobalOrStatic: isGlobalOrStatic, dispatchLookups: dispatchLookups))
        }
        return functions
    }

    private static func makeFunctionDefinition(
        from memberSymbol: MemberSymbol,
        name: String,
        isGlobalOrStatic: Bool,
        dispatchLookups: ClassDispatchLookups
    ) -> FunctionDefinition {
        let node = memberSymbol.demangledNode
        let symbolOffset = memberSymbol.offset
        let (descriptor, vtableSlot, isPossibleOverride) = dispatchLookups.dispatch(forMemberNode: node, implementationOffset: symbolOffset)
        var functionDefinition = FunctionDefinition(node: node, name: name, kind: .function, symbol: memberSymbol.base.detachedFromSharedTable(), isGlobalOrStatic: isGlobalOrStatic, methodDescriptor: descriptor, offset: memberSymbol.protocolWitnessTableOffset, vtableOffset: vtableSlot?.offset, vtableOffsetBase: vtableSlot?.base ?? .metadata, isPossibleOverride: isPossibleOverride)
        if let methodDescriptor = descriptor?.method, methodDescriptor.layout.flags.isDynamic {
            functionDefinition.attributes.append(.dynamic)
        }
        return functionDefinition
    }
}
