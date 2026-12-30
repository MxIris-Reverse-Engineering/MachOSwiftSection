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
}
