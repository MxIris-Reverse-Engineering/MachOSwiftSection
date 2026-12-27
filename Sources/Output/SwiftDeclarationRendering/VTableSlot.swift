import MachOSwiftSection

/// What a vtable slot's offset is counted from.
public enum VTableOffsetBase: Sendable, Hashable {
    /// The address point of the class metadata: the offset is the slot's
    /// place in it.
    case metadata

    /// The first of the class's own members in the metadata.
    ///
    /// A class whose superclass another module may change without recompiling
    /// this one does not know how long its superclass's part of the metadata
    /// is. Its descriptor counts its slots from the end of that part, whose
    /// length is the superclass's own to say.
    case immediateMembers

    /// The first member of the class that declares the overridden method:
    /// ``immediateMembers`` of that class, seen from one overriding it.
    ///
    /// Two slots of one class then count from two places, and the same number
    /// is not the same slot.
    case overriddenClassImmediateMembers

    /// The qualifier a printed slot offset carries, with `label` — the
    /// accessor owning the slot — in front: a relative offset printed like an
    /// absolute one names a slot of the metadata's header.
    package func qualifier(with label: String? = nil) -> String? {
        switch self {
        case .metadata: label
        case .immediateMembers: [label, "relative to the class's own members"].compactMap { $0 }.joined(separator: ", ")
        case .overriddenClassImmediateMembers: [label, "relative to the overridden class's own members"].compactMap { $0 }.joined(separator: ", ")
        }
    }
}

/// One slot of a class's vtable.
package struct VTableSlot: Sendable, Hashable {
    package let offset: Int
    package let base: VTableOffsetBase
}

/// Where a class's own vtable starts.
package struct VTableStart: Sendable, Hashable {
    private let offset: Int
    private let base: VTableOffsetBase

    /// `nil` for a class without a vtable of its own.
    ///
    /// The start stays relative when a resilient superclass's part of the
    /// metadata cannot be measured: seen from a file, a superclass in another
    /// image is a name.
    package init?(of classWrapper: Class, in context: some ReadingContext) {
        guard let header = classWrapper.vTableDescriptorHeader else { return nil }
        let headerOffset = Int(header.layout.vTableOffset)
        guard classWrapper.descriptor.hasResilientSuperclass else {
            self.offset = headerOffset
            self.base = .metadata
            return
        }
        if let immediateMembersOffset = classWrapper.immediateMembersOffsetInWords(in: context) {
            self.offset = immediateMembersOffset + headerOffset
            self.base = .metadata
        } else {
            self.offset = headerOffset
            self.base = .immediateMembers
        }
    }

    /// The slot of the class's method descriptor at `index`.
    package func slot(at index: Int) -> VTableSlot {
        VTableSlot(offset: offset + index, base: base)
    }

    /// The same slot, described from a class overriding the method in it.
    package func overriddenSlot(at index: Int) -> VTableSlot {
        VTableSlot(offset: offset + index, base: base == .immediateMembers ? .overriddenClassImmediateMembers : base)
    }
}
