import MachOBase
import MachOKit
import MachOSwiftSection

extension LegacyImage {
    /// Where the metadata of each of the image's Swift classes is, a
    /// `ClassMetadataObjCInterop`. The Objective-C class list has the class
    /// objects, which for a Swift class are its metadata.
    func swiftClassAddresses() throws -> [UInt64] {
        try recordAddresses(inSection: "__objc_classlist", stride: MemoryLayout<UInt64>.size).compactMap { slot in
            guard case .address(let classAddress)? = try? pointerSlot(at: slot), (try? isSwiftClass(at: classAddress)) == true else { return nil }
            return classAddress
        }
    }

    /// Whether the class object at `classAddress` is a Swift class's: the low
    /// bits of its data word say so. An Objective-C class's ends with that word,
    /// so no more than `AnyClassMetadataObjCInterop` may be read before this is
    /// known.
    func isSwiftClass(at classAddress: UInt64) throws -> Bool {
        let swiftClassFlags: UInt64 = 0b11
        let classObject: AnyClassMetadataObjCInterop = try record(at: classAddress)
        return classObject.data & swiftClassFlags != 0
    }

    /// The name of a class of this image, a superclass: `class_t`, whose data
    /// word leads to `class_ro_t` and has flags in its low bits.
    func objectiveCClassName(at classAddress: UInt64) throws -> String {
        let classObject: AnyClassMetadataObjCInterop = try record(at: classAddress)
        let dataFlags: UInt64 = 0b111
        let dataAddress = classObject.data & ~dataFlags
        let nameOffsetInData: UInt64 = 24
        guard contains(dataAddress), case .address(let nameAddress) = try pointerSlot(at: dataAddress + nameOffsetInData) else {
            throw UnreadableRecordError(reason: "its superclass, the Objective-C class at \(classAddress.hexadecimalDescription), has no name")
        }
        return try string(at: nameAddress)
    }
}
