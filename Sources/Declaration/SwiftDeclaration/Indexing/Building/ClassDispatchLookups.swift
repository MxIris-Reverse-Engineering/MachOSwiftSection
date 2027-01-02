import Demangling
import MachOSwiftSection
import SwiftDeclarationRendering
import SwiftInspection
@_spi(Internals) import SwiftSymbols

/// The dynamic-dispatch facts a class's vtable and override tables give up,
/// in the two forms the member builders join against.
///
/// Empty for every non-class: a struct or enum has no dispatch to describe,
/// and the builders then attribute no method descriptor to any member. The
/// default value is what `MemberDefinitionBuilder`'s global / extension / protocol
/// callers pass by omission.
///
/// The two keyings are not interchangeable, and their order of use is the
/// attribution evidence order `TypeDefinition.classDispatchLookups(in:)`
/// documents: the node keys come from each descriptor's own `Tq` symbol —
/// one per member, at the descriptor's own address, which identical code
/// folding cannot reach — while the implementation-offset keys come from the
/// implementation address, which folding makes non-invertible and which is
/// therefore populated only for globally unique addresses.
package struct ClassDispatchLookups {
    /// Member → its method descriptor; the override descriptor of a member
    /// that has both. Keyed by ``OverrideSymbolMatcher/memberJoinKey(for:)``,
    /// structurally (`StructuralNodeReferenceKey`, not a bare `NodeReference`)
    /// because the keys and the look-ups come from different node stores.
    package var methodDescriptorLookup: [StructuralNodeReferenceKey: MethodDescriptorWrapper] = [:]

    /// Member → its vtable slot, keyed the same.
    package var vtableSlotLookup: [StructuralNodeReferenceKey: VTableSlot] = [:]

    /// The members that may override one of a superclass and are not proven to
    /// (``OverrideAttribution/possiblyOverridingMembers``), keyed the same.
    package var possiblyOverridingMembers: Set<StructuralNodeReferenceKey> = []

    /// Implementation file offset → method descriptor, the fallback route for
    /// members whose node-based match failed. Only globally unique addresses
    /// are entered.
    package var implementationOffsetDescriptorLookup: [Int: MethodDescriptorWrapper] = [:]

    /// Implementation file offset → vtable slot, same fallback.
    package var implementationOffsetVTableSlotLookup: [Int: VTableSlot] = [:]

    /// The `final` recovery evidence gate (evolution proposal 0006): whether
    /// this class can testify that a descriptor-less member is `final`, see
    /// `Class.canRecoverFinalMembers(in:)`, which the dump asks as well.
    package var canRecoverFinalMembers: Bool = false

    /// A member symbol for every one of the class's own vtable slots that its
    /// method descriptor's `Tq` symbol names, in slot order — what the member
    /// builders fall back to for a member the image has no implementation
    /// symbol for (evolution proposal
    /// `interface-descriptor-only-vtable-members`). Each stands in for the
    /// implementation symbol: the implementation's mangled name at the
    /// implementation's offset, so everything downstream that derives from
    /// the name — the export verdict, the ObjC method table join, the ABI
    /// identity — reads it as the symbol it replaces.
    ///
    /// A library-evolution image keeps those implementation symbols local and
    /// exports only the `Tj` / `Tq` forms, so once the local symbols are gone
    /// — AppKit in the OS dyld shared cache, or a binary run through
    /// `strip -x` — these are the only record of the class's public methods
    /// and accessors. Use through
    /// `supplementing(_:in:)`, which adds only the members the real symbols do
    /// not already declare.
    package var vtableSlotMemberSymbols: [DemangledSymbol] = []

    /// The class's own method descriptors, in slot order.
    package var methodDescriptors: [MethodDescriptor] = []

    /// The members the `Tq` symbols of ``methodDescriptors`` name, the
    /// coroutine accessors ``vtableSlotMemberSymbols`` leaves out included.
    package var vtableSlotMembers: [MethodDescriptorAttribution.AttributedMember] = []

    package init() {}

    /// `memberSymbols` plus the vtable slot member symbols of `category`
    /// whose member none of `memberSymbols` declares. A real symbol always
    /// wins: the stand-ins only fill in what the image lost.
    package func supplementing(_ memberSymbols: [DemangledSymbol], in category: MemberCategory) -> [DemangledSymbol] {
        let categorySlotSymbols = vtableSlotMemberSymbols.filter { Self.memberCategory(ofMemberNode: $0.demangledNode) == category }
        return StandInMemberSymbolBuilder.supplementing(memberSymbols, with: categorySlotSymbols)
    }

    /// The builder input a vtable member belongs in, read off its node the
    /// way the symbol index files the same member's implementation symbol —
    /// `nil` for anything the member builders take no part in.
    private static func memberCategory(ofMemberNode node: NodeReference) -> MemberCategory? {
        guard var entityNode = node.children.first else { return nil }
        var isStatic = false
        if entityNode.kind == .static, let staticEntityNode = entityNode.children.first {
            isStatic = true
            entityNode = staticEntityNode
        }
        switch entityNode.kind {
        case .allocator:
            return .allocators
        case .function:
            return isStatic ? .staticFunctions : .functions
        case .getter,
             .setter:
            switch entityNode.children.first?.kind {
            case .variable:
                return isStatic ? .staticVariables : .variables
            case .subscript:
                return isStatic ? .staticSubscripts : .subscripts
            default:
                return nil
            }
        default:
            return nil
        }
    }

    /// The dispatch facts for one member symbol: its method descriptor, its
    /// vtable slot and whether it may be an override, node key first and the implementation offset as the
    /// fallback. This pairing is the join every member builder performs, and
    /// the fallback must stay second — a folded implementation address would
    /// otherwise outrank the member's own `Tq` evidence.
    ///
    /// `isMergedCopy` says the symbol is the merged function's (`Tm`) of a
    /// member that has a symbol of its own, which is the one the facts are of.
    package func dispatch(
        forMemberNode node: NodeReference,
        implementationOffset: Int,
        isMergedCopy: Bool = false
    ) -> (methodDescriptor: MethodDescriptorWrapper?, vtableSlot: VTableSlot?, isPossibleOverride: Bool) {
        guard !isMergedCopy else {
            return (implementationOffsetDescriptorLookup[implementationOffset], implementationOffsetVTableSlotLookup[implementationOffset], false)
        }
        let memberKey = OverrideSymbolMatcher.memberJoinKey(for: node)
        return (
            methodDescriptorLookup[memberKey] ?? implementationOffsetDescriptorLookup[implementationOffset],
            vtableSlotLookup[memberKey] ?? implementationOffsetVTableSlotLookup[implementationOffset],
            possiblyOverridingMembers.contains(memberKey)
        )
    }
}
