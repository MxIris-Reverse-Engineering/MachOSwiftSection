import MachOBase
import MachOKit
import MachOSwiftSection

@ResolvableLocatableLayoutWrapper
struct Swift4_2ResilientWitness {
    struct Layout: LayoutProtocol {
        /// A slot with the address of the requirement's dispatch thunk, without
        /// a bit saying that it is one.
        let requirement: RelativeIndirectRawPointer
        let implementation: RelativeDirectRawPointer
    }
}

extension Swift4_2ResilientWitness {
    /// The slot of the requirement's dispatch thunk, which is another image's;
    /// `nil` when dyld does not fill it with one.
    func dispatchThunkSlot(in context: LegacyImageContext) throws -> UInt64? {
        guard let slot = try targetAddress(of: \.requirement, in: context) else { return nil }
        guard slot.isMultiple(of: 4) else {
            throw UnreadableRecordError(reason: "a requirement is behind a pointer at \(slot.hexadecimalDescription), which is not aligned")
        }
        guard case .symbol = try context.image.pointerSlot(at: slot) else { return nil }
        return slot
    }

    func implementationAddress(in context: LegacyImageContext) throws -> UInt64? {
        try targetAddress(of: \.implementation, in: context)
    }
}
