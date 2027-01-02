import MachOBase
import MachOKit

/// A record of `__swift2_proto`: a conformance, and for most types all there
/// is to find them by.
struct Swift3ConformanceRecord {
    static let section = "__swift2_proto"

    let address: UInt64
    /// `nil` for a conformance of no type in particular.
    let conformingType: Swift3TypeReference?

    private init(at address: UInt64, in image: LegacyImage) throws {
        self.address = address
        conformingType = try Self.record(at: address, in: image).conformingType(in: image.context)
    }

    /// The records of the image, in the order of the list.
    static func records(of image: LegacyImage, skippedRecords: SkippedRecordList) throws -> [Swift3ConformanceRecord] {
        try image.recordAddresses(inSection: section, stride: Swift3ProtocolConformanceRecord.layoutSize).compactMap { address in
            skippedRecords.reading(section: section, address: address) {
                try Swift3ConformanceRecord(at: address, in: image)
            }
        }
    }

    private static func record(at address: UInt64, in image: LegacyImage) throws -> Swift3ProtocolConformanceRecord {
        try image.record(at: address)
    }

    // Read apart from the rest: without them, the record still leads to a type.

    func protocolReference(in image: LegacyImage) throws -> Swift3ProtocolReference {
        try Self.record(at: address, in: image).protocolReference(in: image.context)
    }

    /// Every record refers to the witness table itself. Readers take the first
    /// pointer of it.
    func witnessTableAddress(in image: LegacyImage) throws -> UInt64 {
        guard let address = try Self.record(at: address, in: image).witnessTableAddress(in: image.context) else {
            throw UnreadableRecordError(reason: "it does not refer to one")
        }
        guard address.isMultiple(of: UInt64(MemoryLayout<UInt64>.size)) else {
            throw UnreadableRecordError(reason: "it would be at \(address.hexadecimalDescription), which is not aligned")
        }
        _ = try image.uint64(at: address)
        return address
    }
}
