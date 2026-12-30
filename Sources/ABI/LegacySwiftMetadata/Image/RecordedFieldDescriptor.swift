import MachOBase
import MachOSwiftSection

/// One type's record of `__swift3_fieldmd` or `__swift4_fieldmd`. Both have
/// the layout Swift 5 kept.
struct RecordedFieldDescriptor {
    let address: UInt64
    let kind: FieldDescriptorKind
    let typeName: UInt64
    /// Set for a class with a superclass, generic arguments included.
    let superclassName: UInt64?
    /// Where the next record starts.
    let end: UInt64

    /// `nil` for what is no such record, or has more fields than there is room
    /// for up to `sectionEnd`.
    init?(at address: UInt64, sectionEnd: UInt64, in image: LegacyImage) {
        let fields = RecordFields<FieldDescriptor.Layout>(at: address)
        guard fields.end <= sectionEnd,
              let rawKind = try? image.uint16(at: fields.address(of: \.kind)),
              let kind = FieldDescriptorKind(rawValue: rawKind), kind != .unknown,
              let fieldRecordSize = try? image.uint16(at: fields.address(of: \.fieldRecordSize)),
              Int(fieldRecordSize) == RecordFields<FieldRecord.Layout>.size,
              let fieldCount = try? image.uint32(at: fields.address(of: \.numFields)),
              UInt64(fieldCount) * UInt64(fieldRecordSize) <= sectionEnd - fields.end,
              let typeName = try? image.relativeTarget(at: fields.address(of: \.mangledTypeName)),
              let firstNameByte = try? image.byte(at: typeName), firstNameByte != 0
        else { return nil }
        self.address = address
        self.kind = kind
        self.typeName = typeName
        superclassName = try? image.relativeTarget(at: fields.address(of: \.superclass))
        end = fields.end + UInt64(fieldCount) * UInt64(fieldRecordSize)
    }

    /// Where the record of each stored property or case is.
    var fieldRecords: StrideTo<UInt64> {
        stride(from: RecordFields<FieldDescriptor.Layout>(at: address).end, to: end, by: RecordFields<FieldRecord.Layout>.size)
    }
}
