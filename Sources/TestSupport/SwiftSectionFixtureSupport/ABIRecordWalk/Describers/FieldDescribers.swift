import Foundation
import MachOFoundation
import BinaryParseSupport
@testable import MachOSwiftSection

extension ABIRecordWalker {
    /// A `__swift5_fieldmd` record with its field records.
    ///
    /// The layout's `superclass` is a relative offset to a mangled name; its
    /// raw value moves with the layout, so the name it leads to is read
    /// instead.
    func describe(_ descriptor: FieldDescriptor) -> ABIRecord {
        noteRecordStart(descriptor.offset, inSection: "__swift5_fieldmd")
        return makeRecord("FieldDescriptor", at: descriptor.offset) { record in
            record.position("offset") { descriptor.offset }
            record.value("layout.kind") { descriptor.layout.kind }
            record.value("layout.fieldRecordSize") { descriptor.layout.fieldRecordSize }
            record.value("layout.numFields") { descriptor.layout.numFields }
            record.described("kind") { descriptor.kind }
            record.value("actualSize") { descriptor.actualSize }
            record.value("mangledTypeName") { describe(try descriptor.mangledTypeName(in: context)) }
            record.value("superclass") { () throws -> ABIRecord? in
                guard descriptor.layout.superclass != 0 else { return nil }
                let superclassPointer = RelativeDirectPointer<MangledName>(relativeOffset: descriptor.layout.superclass)
                return describe(try superclassPointer.resolve(at: context.addressFromOffset(descriptor.offset(of: \.superclass)), in: context))
            }
            record.children { try descriptor.records(in: context).map { describe($0) } }
        }
    }

    func describe(_ fieldRecord: FieldRecord) -> ABIRecord {
        makeRecord("FieldRecord", at: fieldRecord.offset) { record in
            record.position("offset") { fieldRecord.offset }
            record.value("layout.flags") { describe(fieldRecord.layout.flags) }
            record.value("fieldName") { try fieldRecord.fieldName(in: context) }
            record.value("mangledTypeName") { describe(try fieldRecord.mangledTypeName(in: context)) }
        }
    }

    func describe(_ flags: FieldRecordFlags) -> ABIRecord {
        makeRecord("FieldRecordFlags", at: nil) { record in
            record.bits("rawValue") { flags.rawValue }
            record.value("isIndirectCase") { flags.contains(FieldRecordFlags.isIndirectCase) }
            record.value("isVariadic") { flags.contains(FieldRecordFlags.isVariadic) }
            record.value("isArtificial") { flags.contains(FieldRecordFlags.isArtificial) }
            record.value("initializedFromRawValueIsEqual") { FieldRecordFlags(rawValue: flags.rawValue) == flags }
        }
    }
}
