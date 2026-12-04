import Demangling
@_spi(Internals) import SwiftSymbols
import MachOSwiftSection
import OrderedCollections

package enum MemberDefinitionBuilder {
    /// The output of `variablesProduct(...)`: the computed-variable definitions
    /// plus the accessor groups that were suppressed because their name matches
    /// a stored field record (the property renders once, from the field
    /// descriptor, not from the accessor symbols). The suppressed groups carry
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
        fieldNames: borrowing Set<String> = [],
        dispatchLookups: ClassDispatchLookups = .init(),
        isGlobalOrStatic: Bool
    ) -> [VariableDefinition] {
        variablesProduct(
            for: memberSymbols,
            fieldNames: fieldNames,
            dispatchLookups: dispatchLookups,
            isGlobalOrStatic: isGlobalOrStatic
        ).variables
    }

    package static func variablesProduct(
        for memberSymbols: [MemberSymbol],
        fieldNames: borrowing Set<String> = [],
        dispatchLookups: ClassDispatchLookups = .init(),
        isGlobalOrStatic: Bool
    ) -> VariablesBuildProduct {
        var variables: [VariableDefinition] = []
        var accessorsByVariable: [VariableIdentity: [Accessor]] = [:]
        for memberSymbol in memberSymbols {
            let memberSubtree = memberSymbol.demangledNode.memberSubtree
            guard let variableNode = memberSubtree.first(of: .variable) else { continue }
            guard let name = variableNode.identifier else { continue }
            let kind = memberSubtree.accessorKind
            let node = memberSymbol.demangledNode
            let symbolOffset = memberSymbol.offset
            let (descriptor, vtableOffset) = dispatchLookups.dispatch(forMemberNode: node, implementationOffset: symbolOffset)
            let identity = VariableIdentity(name: name, privateDiscriminator: privateDiscriminator(ofVariable: variableNode))
            accessorsByVariable[identity, default: []].append(.init(kind: kind, symbol: memberSymbol.base.detachedFromSharedTable(), methodDescriptor: descriptor, offset: memberSymbol.protocolWitnessTableOffset, vtableOffset: vtableOffset))
        }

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
            guard !fieldNames.contains(name) else {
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

    /// What tells one variable's accessors from another's: its name, and the
    /// discriminator of the file a private one was declared in. By name
    /// alone, the `private var counter` of two files — global, or static in
    /// two files' extensions of one type — were one variable carrying both
    /// accessor sets, and the other was printed nowhere (2026-12-04 codebase
    /// audit, finding 4).
    private struct VariableIdentity: Hashable {
        let name: String
        let privateDiscriminator: String?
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
        for memberSymbol in memberSymbols {
            let memberSubtree = memberSymbol.demangledNode.memberSubtree
            guard let subscriptNode = memberSubtree.first(of: .subscript).map(StructuralNodeReferenceKey.init) else { continue }
            let kind = memberSubtree.accessorKind
            let node = memberSymbol.demangledNode
            let symbolOffset = memberSymbol.offset
            let (descriptor, vtableOffset) = dispatchLookups.dispatch(forMemberNode: node, implementationOffset: symbolOffset)
            accessorsByNode[subscriptNode, default: []].append(.init(kind: kind, symbol: memberSymbol.base.detachedFromSharedTable(), methodDescriptor: descriptor, offset: memberSymbol.protocolWitnessTableOffset, vtableOffset: vtableOffset))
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
            let isMergedThunk = memberSymbol.demangledNode.children.first?.kind == .mergedFunction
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
        let (descriptor, vtableOffset) = dispatchLookups.dispatch(forMemberNode: node, implementationOffset: symbolOffset)
        var functionDefinition = FunctionDefinition(node: node, name: "", kind: .allocator, symbol: memberSymbol.base.detachedFromSharedTable(), isGlobalOrStatic: true, methodDescriptor: descriptor, offset: memberSymbol.protocolWitnessTableOffset, vtableOffset: vtableOffset)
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
            let isMergedThunk = memberSymbol.demangledNode.children.first?.kind == .mergedFunction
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
        let (descriptor, vtableOffset) = dispatchLookups.dispatch(forMemberNode: node, implementationOffset: symbolOffset)
        var functionDefinition = FunctionDefinition(node: node, name: name, kind: .function, symbol: memberSymbol.base.detachedFromSharedTable(), isGlobalOrStatic: isGlobalOrStatic, methodDescriptor: descriptor, offset: memberSymbol.protocolWitnessTableOffset, vtableOffset: vtableOffset)
        if let methodDescriptor = descriptor?.method, methodDescriptor.layout.flags.isDynamic {
            functionDefinition.attributes.append(.dynamic)
        }
        return functionDefinition
    }
}
