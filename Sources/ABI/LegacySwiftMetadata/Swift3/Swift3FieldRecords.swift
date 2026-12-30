import MachOBase
import MachOSwiftSection

/// The records of `__swift3_fieldmd`, which Swift 4.0 introduced; none in a
/// file of an earlier compiler.
///
/// A type's record is the one with the string its descriptor has for a name.
/// The section also has records for protocols, and for Objective-C classes that
/// are written in Swift; whoever asks for a type's gets none of a protocol's.
struct Swift3FieldRecords {
    static let section = "__swift3_fieldmd"

    /// In the order of the section.
    private(set) var records: [RecordedFieldDescriptor] = []
    private var recordsByTypeName: [String: RecordedFieldDescriptor] = [:]

    /// Reads the section. The records tell their own sizes, so behind a damaged
    /// one the next is the first place that reads as one.
    init(image: LegacyImage, skippedRecords: SkippedRecordList) throws {
        _ = try image.recordAddresses(inSection: Self.section, stride: 1)
        guard let section = image.section(named: Self.section), section.size > 0 else { return }
        let sectionEnd = section.address + section.size
        let recordAlignment: UInt64 = 4
        var isBehindDamagedRecord = false
        var position = section.address
        while position < sectionEnd {
            guard let record = RecordedFieldDescriptor(at: position, sectionEnd: sectionEnd, in: image) else {
                if !isBehindDamagedRecord {
                    skippedRecords.append(section: Self.section, address: position, reason: "it is no field descriptor, or has more fields than the section has room for")
                }
                isBehindDamagedRecord = true
                position += recordAlignment
                continue
            }
            isBehindDamagedRecord = false
            records.append(record)
            position = record.end
            let typeName = skippedRecords.reading(section: Self.section, address: record.address) { try image.string(at: record.typeName) }
            guard let typeName, record.describesType, recordsByTypeName[typeName] == nil else { continue }
            recordsByTypeName[typeName] = record
        }
    }

    /// The record of the type, or `nil` when the compiler wrote none.
    func record(of type: Swift3NominalType) -> RecordedFieldDescriptor? {
        recordsByTypeName[type.mangledName]
    }
}

extension RecordedFieldDescriptor {
    fileprivate var describesType: Bool {
        switch kind {
        case .struct, .class, .enum, .multiPayloadEnum, .objCClass: true
        case .protocol, .classProtocol, .objCProtocol, .unknown: false
        }
    }
}
