/// What a new record refers to: another record, or a pointer slot dyld fills
/// with the address of one in another image.
struct EmittedReference: Hashable {
    /// The record's address, or the slot's.
    let target: UInt64
    let isIndirect: Bool

    static func direct(_ target: UInt64) -> Self {
        Self(target: target, isIndirect: false)
    }

    static func indirect(throughSlotAt slotAddress: UInt64) -> Self {
        Self(target: slotAddress, isIndirect: true)
    }
}

/// The protocol a constraint names.
enum ProtocolReference: Hashable {
    case swift(EmittedReference)
    /// An Objective-C protocol, reached through the slot the Objective-C
    /// runtime uniques it in.
    case objectiveC(EmittedReference)
}
