import Foundation
import MachOFoundation
@testable import MachOSwiftSection

extension ABIRecordWalker {
    /// An `__swift5_capture` descriptor: the types a closure context or box
    /// captures, and where the runtime finds the generic metadata it binds.
    func describe(_ descriptor: CaptureDescriptor) -> ABIRecord {
        makeRecord("CaptureDescriptor", at: descriptor.offset) { record in
            record.position("offset") { descriptor.offset }
            record.layout { descriptor.layout }
            record.value("actualSize") { descriptor.actualSize }
            record.position("captureTypeRecordsOffset") { descriptor.captureTypeRecordsOffset }
            record.position("metadataSourceRecordsOffset") { descriptor.metadataSourceRecordsOffset }
            record.children { try descriptor.captureTypeRecords(in: context).map { describe($0) } }
            record.children { try descriptor.metadataSourceRecords(in: context).map { describe($0) } }
        }
    }

    func describe(_ captureTypeRecord: CaptureTypeRecord) -> ABIRecord {
        makeRecord("CaptureTypeRecord", at: captureTypeRecord.offset) { record in
            record.position("offset") { captureTypeRecord.offset }
            record.layout { captureTypeRecord.layout }
            record.value("mangledTypeName") { describe(try captureTypeRecord.mangledTypeName(in: context)) }
        }
    }

    /// One entry of a capture descriptor's metadata source map: a generic
    /// parameter, and the path to the metadata that binds it.
    func describe(_ metadataSourceRecord: MetadataSourceRecord) -> ABIRecord {
        makeRecord("MetadataSourceRecord", at: metadataSourceRecord.offset) { record in
            record.position("offset") { metadataSourceRecord.offset }
            record.layout { metadataSourceRecord.layout }
            record.value("mangledTypeName") { describe(try metadataSourceRecord.mangledTypeName(in: context)) }
            record.value("mangledMetadataSource") { describe(try metadataSourceRecord.mangledMetadataSource(in: context)) }
        }
    }
}
