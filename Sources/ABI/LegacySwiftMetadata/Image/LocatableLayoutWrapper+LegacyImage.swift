import MachOBase
import MachOKit
import MachOSwiftSection

extension LocatableLayoutWrapper {
    /// The unslid address of a record read from a ``LegacyImage``.
    var address: UInt64 {
        UInt64(offset)
    }

    /// Where what follows the record starts.
    var end: UInt64 {
        address + UInt64(layoutSize)
    }

    /// Where the field is, for whoever writes to it.
    func address<Field>(of field: KeyPath<Layout, Field>) -> UInt64 {
        UInt64(offset(of: field))
    }

    /// Where the field is in the record at `address`, for whoever needs nothing
    /// else of a record that may not be whole.
    static func address<Field>(of field: KeyPath<Layout, Field>, inRecordAt address: UInt64) -> UInt64 {
        guard let fieldOffset = MemoryLayout<Layout>.offset(of: field) else {
            preconditionFailure("\(field) is no stored field of \(Layout.self)")
        }
        return address &+ UInt64(fieldOffset)
    }

    /// One field of the record at `address`, read alone, where what it says may
    /// be that this is another kind of record and ends before this kind does.
    static func value<Field>(of field: KeyPath<Layout, Field>, inRecordAt address: UInt64, in context: LegacyImageContext) throws -> Field {
        try context.readElement(at: Int(truncatingIfNeeded: Self.address(of: field, inRecordAt: address)))
    }

    /// Where the reference in the field leads, or `nil` when it is null.
    func targetAddress<Pointer: RelativePointerProtocol>(of field: KeyPath<Layout, Pointer>, in context: LegacyImageContext) throws -> UInt64? {
        try context.targetAddress(of: layout[keyPath: field], at: address(of: field))
    }

    /// The record the reference in the field leads to, or `nil` when it is null.
    func target<Record: LocatableLayoutWrapper & Resolvable, Pointer: RelativePointerProtocol>(
        of field: KeyPath<Layout, Pointer>,
        in context: LegacyImageContext
    ) throws -> Record? where Pointer.Pointee == Record? {
        guard let targetAddress = try targetAddress(of: field, in: context) else { return nil }
        return try context.image.record(at: targetAddress)
    }

    /// Where the pointer in the field leads, or `nil` when it is null or is
    /// bound to another image's symbol.
    func pointerTargetAddress(of field: KeyPath<Layout, UInt64>, in context: LegacyImageContext) throws -> UInt64? {
        guard case .address(let targetAddress) = try context.image.pointerSlot(at: address(of: field)) else { return nil }
        return targetAddress
    }
}

extension LegacyImage {
    /// The record at `address` of a section whose records tell their own sizes,
    /// or `nil` when it and all that belongs to it are not in front of
    /// `sectionEnd`, and when `isIntact` denies it. That is asked first: the
    /// numbers of a damaged record may make a size no `Int` can hold.
    func record<Descriptor: TopLevelDescriptor>(at address: UInt64, sectionEnd: UInt64, where isIntact: (Descriptor) -> Bool = { _ in true }) -> Descriptor? {
        guard let descriptor: Descriptor = try? record(at: address), isIntact(descriptor),
              address < sectionEnd, UInt64(descriptor.actualSize) <= sectionEnd - address
        else { return nil }
        return descriptor
    }
}

extension TopLevelDescriptor {
    /// Where what belongs to the record ends, the records behind it included.
    var actualEnd: UInt64 {
        address + UInt64(actualSize)
    }
}

extension AssociatedTypeDescriptor {
    /// Whether the records behind it are as large as every compiler has written
    /// them. Without any, the number does not matter.
    var hasKnownRecordSize: Bool {
        layout.numAssociatedTypes == 0 || Int(layout.associatedTypeRecordSize) == AssociatedTypeRecord.layoutSize
    }
}

extension LegacyImageContext {
    /// Where the reference `pointer`, read from `address`, leads, or `nil` when
    /// it is null. An indirect one leads to its pointer slot.
    ///
    /// Throws when it leads out of the image, and when it has a flag and no
    /// distance: a null reference has no flag.
    func targetAddress<Pointer: RelativePointerProtocol>(of pointer: Pointer, at address: UInt64) throws -> UInt64? {
        guard pointer.isValid else {
            guard withUnsafeBytes(of: pointer, { $0.allSatisfy { $0 == 0 } }) else {
                throw UnreadableRecordError(reason: "the reference at \(address.hexadecimalDescription) has a flag and leads nowhere")
            }
            return nil
        }
        let target = try UInt64(bitPattern: Int64(pointer.resolveDirectAddress(at: Int(address), in: self)))
        guard image.contains(target) else {
            throw image.outOfBounds(target)
        }
        return target
    }

    /// The slots of a list of pointers, which starts with their number.
    func pointerSlots(inListAt address: UInt64) throws -> [UInt64] {
        let pointerSize = MemoryLayout<UInt64>.size
        guard let pointerCount = try Int(exactly: image.uint64(at: address)) else {
            throw image.outOfBounds(address)
        }
        return try Array(image.recordAddresses(at: address + UInt64(pointerSize), count: pointerCount, stride: pointerSize))
    }
}
