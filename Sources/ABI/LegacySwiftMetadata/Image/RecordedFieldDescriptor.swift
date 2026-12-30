import MachOBase
import MachOSwiftSection

/// One type's record of `__swift3_fieldmd` or `__swift4_fieldmd`.
struct RecordedFieldDescriptor {
    /// What a record begins with. The fields behind that never changed.
    enum HeaderLayout {
        /// Of Swift 3.0 and 3.1, without a place for the superclass.
        case swift3
        /// Since Swift 4.0; Swift 5 kept it.
        case current
    }

    /// Where the parts of a header are.
    private struct Header {
        let typeNameReference: UInt64
        let superclassReference: UInt64?
        let kind: UInt64
        let fieldRecordSize: UInt64
        let fieldCount: UInt64
        let end: UInt64

        init(at address: UInt64, layout: HeaderLayout) {
            switch layout {
            case .swift3:
                let fields = RecordFields<Swift3Layout.FieldDescriptor>(at: address)
                typeNameReference = fields.address(of: \.typeName)
                superclassReference = nil
                kind = fields.address(of: \.kind)
                fieldRecordSize = fields.address(of: \.fieldRecordSize)
                fieldCount = fields.address(of: \.fieldCount)
                end = fields.end
            case .current:
                let fields = RecordFields<FieldDescriptor.Layout>(at: address)
                typeNameReference = fields.address(of: \.mangledTypeName)
                superclassReference = fields.address(of: \.superclass)
                kind = fields.address(of: \.kind)
                fieldRecordSize = fields.address(of: \.fieldRecordSize)
                fieldCount = fields.address(of: \.numFields)
                end = fields.end
            }
        }
    }

    let address: UInt64
    let kind: FieldDescriptorKind
    let typeName: UInt64
    /// The place of the reference to ``typeName``.
    let typeNameReference: UInt64
    /// Set for a class with a superclass, generic arguments included, by a
    /// compiler that has a place for it here.
    let superclassName: UInt64?
    /// That place, a null reference in it included.
    let superclassReference: UInt64?
    /// Where the next record starts.
    let end: UInt64

    private let firstFieldRecord: UInt64

    /// `nil` for what is no such record, or has more fields than there is room
    /// for up to `sectionEnd`.
    init?(at address: UInt64, headerLayout: HeaderLayout = .current, sectionEnd: UInt64, in image: LegacyImage) {
        let header = Header(at: address, layout: headerLayout)
        guard header.end <= sectionEnd,
              let rawKind = try? image.uint16(at: header.kind),
              let kind = FieldDescriptorKind(rawValue: rawKind), kind != .unknown,
              let fieldRecordSize = try? image.uint16(at: header.fieldRecordSize),
              Int(fieldRecordSize) == RecordFields<FieldRecord.Layout>.size,
              let fieldCount = try? image.uint32(at: header.fieldCount),
              UInt64(fieldCount) * UInt64(fieldRecordSize) <= sectionEnd - header.end,
              let typeName = try? image.relativeTarget(at: header.typeNameReference),
              let firstNameByte = try? image.byte(at: typeName), firstNameByte != 0
        else { return nil }
        self.address = address
        self.kind = kind
        self.typeName = typeName
        typeNameReference = header.typeNameReference
        superclassName = header.superclassReference.flatMap { try? image.relativeTarget(at: $0) }
        superclassReference = header.superclassReference
        firstFieldRecord = header.end
        end = header.end + UInt64(fieldCount) * UInt64(fieldRecordSize)
    }

    /// Where the record of each stored property or case is.
    var fieldRecords: StrideTo<UInt64> {
        stride(from: firstFieldRecord, to: end, by: RecordFields<FieldRecord.Layout>.size)
    }
}
