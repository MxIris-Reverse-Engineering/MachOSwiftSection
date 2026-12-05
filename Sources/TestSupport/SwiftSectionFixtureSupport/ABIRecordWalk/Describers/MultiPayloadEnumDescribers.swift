import Foundation
import MachOFoundation
import BinaryParseSupport
@testable import MachOSwiftSection

extension ABIRecordWalker {
    /// A `__swift5_mpenum` record: a multi-payload enum's name and the words
    /// telling which spare bits of its payloads carry the tag. The section's
    /// records carry no symbol, so each is noted as a record start.
    func describe(_ descriptor: MultiPayloadEnumDescriptor) -> ABIRecord {
        noteRecordStart(descriptor.offset, inSection: "__swift5_mpenum")
        return makeRecord("MultiPayloadEnumDescriptor", at: descriptor.offset) { record in
            record.position("offset") { descriptor.offset }
            record.bits("layout.sizeFlags") { descriptor.layout.sizeFlags }
            record.value("contentsSizeInWord") { descriptor.contentsSizeInWord }
            record.bits("flags") { descriptor.flags }
            record.value("usesPayloadSpareBits") { descriptor.usesPayloadSpareBits }
            record.value("sizeFlagsIndex") { descriptor.sizeFlagsIndex }
            record.value("payloadSpareBitMaskByteCountIndex") { descriptor.payloadSpareBitMaskByteCountIndex }
            record.value("payloadSpareBitsIndex") { descriptor.payloadSpareBitsIndex }
            record.value("actualSize") { descriptor.actualSize }
            record.value("mangledTypeName") { describe(try descriptor.mangledTypeName(in: context)) }
            record.field("contents") { .list(try descriptor.contents(in: context).map { .bits(UInt64($0)) }) }
            record.value("payloadSpareBitMaskByteOffset") { try descriptor.payloadSpareBitMaskByteOffset(in: context) }
            record.value("payloadSpareBitMaskByteCount") { try descriptor.payloadSpareBitMaskByteCount(in: context) }
            record.field("payloadSpareBits") { .list(try descriptor.payloadSpareBits(in: context).map { .bits(UInt64($0)) }) }
        }
    }
}
