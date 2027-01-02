import Demangling
import MachOSwiftSection
import SwiftDeclarationRendering
@_spi(Internals) import SwiftSymbols
@_spi(Internals) import SwiftInspection
import BinaryParseSupport

extension TypeDefinition {
    /// The dynamic-dispatch lookups this type's vtable and override tables
    /// yield — empty for everything that is not a class.
    ///
    /// The vtable / override tables live in the class wrapper's trailing
    /// objects, so this is the one place indexing has to materialize the full
    /// wrapper — once, as a local, released when this function returns
    /// (materialization discipline, proposal 0002).
    func classDispatchLookups(in machO: some MachOSwiftSectionRepresentableWithCache) throws -> ClassDispatchLookups {
        var lookups = ClassDispatchLookups()
        guard case .class(let classDescriptor) = typeContextDescriptorWrapper else { return lookups }
        let classWrapper = try Class(descriptor: classDescriptor, in: machO.context)
        lookups.methodDescriptors = classWrapper.methodDescriptors
        var claimedMembers: Set<StructuralNodeReferenceKey> = []
        let typeNode = try SymbolicDemangler.demangleContext(for: .type(.class(classWrapper.descriptor)), in: machO.context)
        let vtableStart = VTableStart(of: classWrapper, in: machO.context)
        lookups.canRecoverFinalMembers = classWrapper.canRecoverFinalMembers(in: machO)

        // Build offset-based fallback lookups. Uniqueness must be checked against
        // ALL descriptor kinds (method + override + defaultOverride), because
        // trampolines/thunks/shared implementations can have multiple descriptors
        // pointing at the same impl address. If the impl is not globally unique,
        // we cannot use offset-based fallback — we would not know which descriptor
        // to associate the symbol with.
        // A null implementation is the norm, not an anomaly — dead-method
        // elimination removes the body and keeps the slot — so a descriptor
        // without one is SKIPPED, never a reason to abandon the type.
        var implementationOffsetCounts: [Int: Int] = [:]
        for descriptor in classWrapper.methodDescriptors {
            guard let implementationOffset = try? descriptor.implementationAddress(in: machO.context) else { continue }
            implementationOffsetCounts[implementationOffset, default: 0] += 1
        }
        for descriptor in classWrapper.methodOverrideDescriptors {
            guard let implementationOffset = try? descriptor.implementationAddress(in: machO.context) else { continue }
            implementationOffsetCounts[implementationOffset, default: 0] += 1
        }
        for descriptor in classWrapper.methodDefaultOverrideDescriptors {
            guard let implementationOffset = try? descriptor.implementationAddress(in: machO.context) else { continue }
            implementationOffsetCounts[implementationOffset, default: 0] += 1
        }
        for (index, descriptor) in classWrapper.methodDescriptors.enumerated() {
            guard let implementationOffset = try? descriptor.implementationAddress(in: machO.context) else { continue }
            // Only use offset-based fallback for globally unique implementation addresses
            if implementationOffsetCounts[implementationOffset] == 1 {
                lookups.implementationOffsetDescriptorLookup[implementationOffset] = .method(descriptor)
                if let vtableStart {
                    lookups.implementationOffsetVTableSlotLookup[implementationOffset] = vtableStart.slot(at: index)
                }
            }
        }

        // Attribution evidence order, same as the dump path's
        // `ClassDumper`: the descriptor's own `Tq` symbol first — one per
        // member, at the descriptor's own address, so identical code
        // folding cannot reach it — and the symbols at the implementation
        // address only as a fallback, since folding makes that mapping
        // non-invertible.
        for (index, descriptor) in classWrapper.methodDescriptors.enumerated() {
            let node: NodeReference
            if let attributedMember = descriptor.attributedMember(in: machO) {
                node = attributedMember.memberNode
                lookups.vtableSlotMembers.append(attributedMember)
                if let slotMemberSymbol = vtableSlotMemberSymbol(for: descriptor, attributedMember: attributedMember, in: machO) {
                    lookups.vtableSlotMemberSymbols.append(slotMemberSymbol)
                }
            } else if let symbols = descriptor.implementationSymbols(in: machO),
                      let memberSymbol = OverrideSymbolMatcher.demangledMemberSymbol(for: symbols, typeNode: typeNode, claimedMembers: claimedMembers, in: machO) {
                node = memberSymbol.demangledNode
            } else {
                continue
            }
            let joinKey = OverrideSymbolMatcher.memberJoinKey(for: node)
            claimedMembers.insert(joinKey)
            lookups.methodDescriptorLookup[joinKey] = .method(descriptor)
            if descriptor.flags.isDynamic {
                lookups.dynamicMembers.insert(joinKey)
            }
            if let vtableStart {
                lookups.vtableSlotLookup[joinKey] = vtableStart.slot(at: index)
            }
        }
        var parentVTableCache = ParentClassVTableCache()
        var overridingMemberAttribution = OverridingMemberAttribution(ofClassNamed: typeNode, membersWithOwnVTableEntry: claimedMembers)

        // Override slots keep the implementation-address route: the join below
        // is against THIS class's member symbols, which a parent-shaped node
        // from the overridden descriptor's `Tq` symbol never matches. See
        // `Descriptor+MethodDescriptorSymbols.swift`.
        //
        // That a member overrides outranks the vtable entry of its own it may
        // have as well: a class adds one for an override whose ABI differs.
        for descriptor in classWrapper.methodOverrideDescriptors {
            guard let overridingMember = overridingMemberAttribution.overridingMember(for: descriptor, in: machO) else { continue }
            lookups.methodDescriptorLookup[overridingMember.joinKey] = .methodOverride(descriptor)

            // The slot is another matter. A member entered through a thunk is
            // called through the thunk only by who knows the superclass alone;
            // the slot it is entered through directly is the member's own.
            if overridingMember.isEnteredThroughThunk, lookups.vtableSlotLookup[overridingMember.joinKey] != nil { continue }
            if let vtableSlot = try? parentVTableCache.slot(for: descriptor, in: machO.context) {
                lookups.vtableSlotLookup[overridingMember.joinKey] = vtableSlot
            }
        }
        for descriptor in classWrapper.methodDefaultOverrideDescriptors {
            guard let overridingMember = overridingMemberAttribution.overridingMember(for: descriptor, in: machO) else { continue }
            lookups.methodDescriptorLookup[overridingMember.joinKey] = .methodDefaultOverride(descriptor)
        }
        return lookups
    }

    /// The symbol a vtable slot's member would carry, built from the slot's
    /// `Tq` symbol for the member builders to fall back to when the image
    /// has no implementation symbol for it (evolution proposal
    /// `interface-descriptor-only-vtable-members`): the implementation's
    /// mangled name at the implementation's entry point.
    ///
    /// `nil` for a slot there is no member to build from:
    /// - an ABI tombstone — a null implementation, the body removed by
    ///   dead-method elimination and the slot kept; this image holds no code
    ///   for the member, and the dump already lists the slot as such;
    /// - a `modify` / `read` coroutine: the symbol index never files those
    ///   accessors as members, so the interface never prints them for a
    ///   class whose symbols are intact either;
    /// - a `Tq` symbol not spelled with the suffix.
    private func vtableSlotMemberSymbol(
        for descriptor: MethodDescriptor,
        attributedMember: MethodDescriptorAttribution.AttributedMember,
        in machO: some MachOSwiftSectionRepresentableWithCache
    ) -> DemangledSymbol? {
        switch descriptor.flags.kind {
        case .method,
             .`init`,
             .getter,
             .setter:
            break
        case .modifyCoroutine,
             .readCoroutine,
             nil:
            return nil
        }
        guard let implementationOffset = try? descriptor.implementationAddress(in: machO.context),
              let implementationSymbolName = attributedMember.implementationSymbolName else { return nil }
        // An async method's slot holds its async function pointer — the `Tu`
        // constant a caller reads the context size from — not its code; the
        // implementation symbol sits where that record points.
        let entryOffset = descriptor.flags.isAsync ? asyncFunctionEntryOffset(ofAsyncFunctionPointerAt: implementationOffset, in: machO) ?? implementationOffset : implementationOffset
        return DemangledSymbol(symbol: Symbol(offset: entryOffset, name: implementationSymbolName), demangledNode: attributedMember.memberNode)
    }

    /// The code an async function pointer points to, or `nil` when the
    /// record cannot be read.
    private func asyncFunctionEntryOffset(ofAsyncFunctionPointerAt offset: Int, in machO: some MachOSwiftSectionRepresentableWithCache) -> Int? {
        do {
            // Annotated: the optional-returning overload reads another shape.
            let asyncFunctionPointer: AsyncFunctionPointer = try AsyncFunctionPointer.resolve(at: offset, in: machO.context)
            return try asyncFunctionPointer.functionAddress(in: machO.context)
        } catch {
            return nil
        }
    }
}
