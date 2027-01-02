import MachOBase
import MachOKit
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

    /// What the two kinds of header say.
    private struct Header {
        let typeName: UInt64?
        let typeNameReference: UInt64
        let superclassName: UInt64?
        let superclassReference: UInt64?
        let kind: FieldDescriptorKind?
        let fieldRecordSize: UInt16
        let fieldCount: UInt32
        let end: UInt64

        init(at address: UInt64, layout: HeaderLayout, in context: LegacyImageContext) throws {
            switch layout {
            case .swift3:
                let descriptor: Swift3FieldDescriptor = try context.image.record(at: address)
                typeName = try descriptor.targetAddress(of: \.typeName, in: context)
                typeNameReference = descriptor.address(of: \.typeName)
                superclassName = nil
                superclassReference = nil
                kind = FieldDescriptorKind(rawValue: descriptor.kind)
                fieldRecordSize = descriptor.fieldRecordSize
                fieldCount = descriptor.fieldCount
                end = descriptor.end
            case .current:
                let descriptor: FieldDescriptor = try context.image.record(at: address)
                typeName = try descriptor.targetAddress(of: \.mangledTypeName, in: context)
                typeNameReference = descriptor.address(of: \.mangledTypeName)
                // A wrong one costs the superclass, and not the record.
                superclassName = try? context.targetAddress(of: descriptor.superclassPointer, at: descriptor.address(of: \.superclass))
                superclassReference = descriptor.address(of: \.superclass)
                kind = descriptor.kind
                fieldRecordSize = descriptor.fieldRecordSize
                fieldCount = descriptor.numFields
                end = descriptor.end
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
        guard let header = try? Header(at: address, layout: headerLayout, in: image.context),
              header.end <= sectionEnd,
              let kind = header.kind, kind != .unknown,
              Int(header.fieldRecordSize) == FieldRecord.layoutSize,
              UInt64(header.fieldCount) * UInt64(header.fieldRecordSize) <= sectionEnd - header.end,
              let typeName = header.typeName,
              let firstNameByte = try? image.byte(at: typeName), firstNameByte != 0
        else { return nil }
        self.address = address
        self.kind = kind
        self.typeName = typeName
        typeNameReference = header.typeNameReference
        superclassName = header.superclassName
        superclassReference = header.superclassReference
        firstFieldRecord = header.end
        end = header.end + UInt64(header.fieldCount) * UInt64(header.fieldRecordSize)
    }

    /// The record of each stored property or case, as the image has it now:
    /// what a reference leads to is changed in place.
    func fieldRecords(in image: LegacyImage) throws -> [FieldRecord] {
        try stride(from: firstFieldRecord, to: end, by: FieldRecord.layoutSize).map { try image.record(at: $0) }
    }
}

extension FieldDescriptor {
    /// The name of the superclass, which the layout has as a number.
    var superclassPointer: RelativeDirectRawPointer {
        RelativeDirectRawPointer(relativeOffset: layout.superclass)
    }
}
