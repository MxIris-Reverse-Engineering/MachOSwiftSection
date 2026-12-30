import MachOBase
import MachOSwiftSection

/// What a record of `__swift2_types` or `__swift2_proto` refers to a type by.
enum Swift3TypeReference {
    /// What another image has of a type.
    enum ExternalKind {
        case descriptor
        case metadata
        case classObject
    }

    /// A descriptor of this image.
    case descriptor(UInt64)
    /// The metadata of a type that is not generic. Not every kind of metadata
    /// has a descriptor (``Swift3TypeMetadata/init(at:in:)``).
    case metadata(UInt64)
    /// The class object of a Swift or an Objective-C class.
    case classObject(UInt64)
    /// The slot dyld binds the symbol into.
    case external(ExternalKind, symbolName: String, slot: UInt64)

    /// Reads the reference at `address`; the answer is `nil` when it is null,
    /// as it is for no type in particular.
    init?(at address: UInt64, flags: Swift3TypeReferenceFlags, in image: LegacyImage) throws {
        let externalKind: ExternalKind
        var isSlot = false
        switch flags.kind {
        case .universal: return nil
        case .metadata, .nonuniqueMetadata: externalKind = .metadata
        case .classObjectSlot:
            externalKind = .classObject
            isSlot = true
        case .descriptor: externalKind = .descriptor
        case .classObject: externalKind = .classObject
        case nil: throw UnreadableRecordError(reason: "0x\(String(flags.rawValue, radix: 16)) is no kind of reference to a type")
        }
        guard let reference = try image.relativeReference(at: address, flagMask: LegacyImage.RelativeReference.indirectFlag) else { return nil }

        var target = reference.target
        if isSlot || reference.isIndirect {
            switch try image.pointerSlot(at: reference.target) {
            case .address(let targetInImage):
                target = targetInImage
            case .symbol(let symbolName):
                self = .external(externalKind, symbolName: symbolName, slot: reference.target)
                return
            case .null:
                throw UnreadableRecordError(reason: "it refers to a type behind a null pointer at \(reference.target.hexadecimalDescription)")
            }
        }
        self = switch externalKind {
        case .descriptor: .descriptor(target)
        case .metadata: .metadata(target)
        case .classObject: .classObject(target)
        }
    }

    /// The address of the type's descriptor, or `nil` when this image has
    /// none: for another image's type, an Objective-C class and a type whose
    /// metadata has no place for one.
    func descriptorAddress(in image: LegacyImage) throws -> UInt64? {
        switch self {
        case .descriptor(let address): address
        case .metadata, .classObject: try metadata(in: image)?.descriptorAddress
        case .external: nil
        }
    }

    /// The type's metadata, where the reference leads there and it has a
    /// descriptor.
    func metadata(in image: LegacyImage) throws -> Swift3TypeMetadata? {
        switch self {
        case .metadata(let address): try Swift3TypeMetadata(at: address, in: image)
        case .classObject(let address): try Swift3TypeMetadata(classObjectAt: address, in: image)
        case .descriptor, .external: nil
        }
    }
}

/// The metadata of a type of the image, or the pattern a generic type's is
/// made from.
///
/// It has the descriptor's distance from the field itself, all 64 bits of it.
/// Swift 5 has the address there, and dyld's list of the pointers to slide,
/// which readers go by, does not know of the field.
struct Swift3TypeMetadata {
    let address: UInt64
    /// Where the distance is.
    let descriptorSlot: UInt64
    let descriptorAddress: UInt64
    let isClass: Bool

    /// Reads the metadata at `address`; the answer is `nil` for a kind without
    /// a descriptor, such as a Core Foundation class's, and for an
    /// Objective-C class.
    init?(at address: UInt64, in image: LegacyImage) throws {
        let kind = try image.uint64(at: RecordFields<Swift3Layout.ValueMetadata>(at: address).address(of: \.kind))
        // The metaclass may be another image's, and nothing is stored then.
        guard kind != 0, kind <= Swift3ValueMetadataKind.last else {
            try self.init(classObjectAt: address, in: image)
            return
        }
        guard Swift3ValueMetadataKind(rawValue: kind) != nil else { return nil }
        try self.init(at: address, isClass: false, in: image)
    }

    init?(classObjectAt address: UInt64, in image: LegacyImage) throws {
        guard try image.isSwiftClass(at: address) else { return nil }
        try self.init(at: address, isClass: true, in: image)
    }

    /// The metadata in the pattern at `patternAddress`, or `nil` when it is not
    /// that of the type with the descriptor at `descriptorAddress`.
    init?(inPatternAt patternAddress: UInt64, ofTypeAt descriptorAddress: UInt64, isClass: Bool, in image: LegacyImage) throws {
        let fields = RecordFields<Swift3Layout.GenericMetadataPattern>(at: patternAddress)
        let addressPoint = try image.uint16(at: fields.address(of: \.addressPoint))
        try self.init(at: fields.end + Swift3Layout.GenericMetadataPattern.privateDataSize + UInt64(addressPoint), isClass: isClass, in: image)
        guard self.descriptorAddress == descriptorAddress else { return nil }
    }

    private init?(at address: UInt64, isClass: Bool, in image: LegacyImage) throws {
        self.address = address
        self.isClass = isClass
        descriptorSlot = isClass
            ? RecordFields<ClassMetadataObjCInterop.Layout>(at: address).address(of: \.descriptor)
            : RecordFields<Swift3Layout.ValueMetadata>(at: address).address(of: \.descriptorDistance)
        // The slot is written to later, and a damaged reference can lead to
        // anything that happens to begin like metadata.
        guard image.isInDataSegment(descriptorSlot) else {
            throw UnreadableRecordError(reason: "it refers to metadata at \(address.hexadecimalDescription), in \(image.locationName(of: address)), where there is none")
        }
        let distance = try image.uint64(at: descriptorSlot)
        guard distance != 0 else { return nil }
        descriptorAddress = descriptorSlot &+ distance
        guard image.contains(descriptorAddress) else {
            throw image.outOfBounds(descriptorAddress)
        }
    }
}
