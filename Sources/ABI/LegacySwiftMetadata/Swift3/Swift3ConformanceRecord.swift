import MachOBase

/// A record of `__swift2_proto`: a conformance, and for most types all there
/// is to find them by.
struct Swift3ConformanceRecord {
    static let section = "__swift2_proto"

    let address: UInt64
    /// `nil` for a conformance of no type in particular.
    let conformingType: Swift3TypeReference?

    var fields: RecordFields<Swift3Layout.ProtocolConformanceRecord> {
        RecordFields(at: address)
    }

    private init(at address: UInt64, in image: LegacyImage) throws {
        self.address = address
        let fields = RecordFields<Swift3Layout.ProtocolConformanceRecord>(at: address)
        conformingType = try Swift3TypeReference(
            at: fields.address(of: \.conformingType),
            flags: Swift3TypeReferenceFlags(rawValue: image.uint32(at: fields.address(of: \.flags))),
            in: image
        )
    }

    /// The records of the image, in the order of the list.
    static func records(of image: LegacyImage, skippedRecords: SkippedRecordList) throws -> [Swift3ConformanceRecord] {
        try image.recordAddresses(inSection: section, stride: RecordFields<Swift3Layout.ProtocolConformanceRecord>.size).compactMap { address in
            skippedRecords.reading(section: section, address: address) {
                try Swift3ConformanceRecord(at: address, in: image)
            }
        }
    }

    // Read apart from the rest: without them, the record still leads to a type.

    func protocolReference(in image: LegacyImage) throws -> Swift3ProtocolReference {
        try Swift3ProtocolReference(at: fields.address(of: \.protocolDescriptor), in: image)
    }

    /// Every record refers to the witness table itself. Readers take the first
    /// pointer of it.
    func witnessTableAddress(in image: LegacyImage) throws -> UInt64 {
        guard let address = try image.relativeTarget(at: fields.address(of: \.witnessTable)) else {
            throw UnreadableRecordError(reason: "it does not refer to one")
        }
        guard address.isMultiple(of: UInt64(MemoryLayout<UInt64>.size)) else {
            throw UnreadableRecordError(reason: "it would be at \(address.hexadecimalDescription), which is not aligned")
        }
        _ = try image.uint64(at: address)
        return address
    }
}
