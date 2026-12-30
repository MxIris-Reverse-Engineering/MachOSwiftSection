import Demangling
import MachOBase
import MachOSwiftSection

/// The records of `__swift3_fieldmd`, and the superclasses recorded with them.
/// None in a file compiled without metadata for reflection, as all of the
/// system's are that Swift 3 built.
///
/// A type's record is the one with the string its descriptor has for a name, or
/// for a type in an extension with a constraint on an associated type, the one
/// whose name differs in nothing but whose that is: only the names for
/// reflection always say it. The section also has records for protocols, and for Objective-C classes,
/// those of other images included; whoever asks for a type's gets none of a
/// protocol's. A struct or an enum imported from C has none.
struct Swift3FieldRecords {
    /// What the file records of a class's superclass.
    enum Superclass {
        /// That there is none.
        case absent
        /// Its name, generic arguments included, is where the reference leads.
        case named(Swift3NameReference)
        /// Nothing.
        case unrecorded
    }

    static let section = "__swift3_fieldmd"

    /// In the order of the section.
    private(set) var records: [RecordedFieldDescriptor] = []
    private var recordsByTypeName: [String: RecordedFieldDescriptor] = [:]
    /// Those with an associated type in the name, by
    /// ``Swift3Mangling/comparableNode(ofTypeMangledAs:)``.
    private var recordsByComparableNode: [Node: RecordedFieldDescriptor] = [:]

    private let mangling: Swift3Mangling
    private let superclassRecords: Swift3SuperclassRecords
    /// The names of the superclasses in ``superclassRecords``, by the address
    /// of the class's own record.
    private var superclassReferences: [UInt64: Swift3NameReference] = [:]

    /// Reads the section. The records tell their own sizes, so behind a damaged
    /// one the next is the first place that reads as one.
    ///
    /// The grammar of `mangling`, that of the compiler that wrote the image,
    /// tells what a record of it begins with.
    init(image: LegacyImage, mangling: Swift3Mangling, skippedRecords: SkippedRecordList) throws {
        self.mangling = mangling
        let headerLayout: RecordedFieldDescriptor.HeaderLayout
        switch mangling.grammar {
        case .swift3:
            headerLayout = .swift3
            superclassRecords = try Swift3SuperclassRecords(image: image, skippedRecords: skippedRecords)
        case .swift4:
            headerLayout = .current
            superclassRecords = Swift3SuperclassRecords()
        }

        _ = try image.recordAddresses(inSection: Self.section, stride: 1)
        guard let section = image.section(named: Self.section), section.size > 0 else { return }
        let sectionEnd = section.address + section.size
        let recordAlignment: UInt64 = 4
        var isBehindDamagedRecord = false
        var position = section.address
        while position < sectionEnd {
            guard let record = RecordedFieldDescriptor(at: position, headerLayout: headerLayout, sectionEnd: sectionEnd, in: image) else {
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
            guard let typeName, record.describesType else { continue }
            superclassReferences[record.address] = superclassRecords.references[typeName]
            if recordsByTypeName[typeName] == nil {
                recordsByTypeName[typeName] = record
                if let comparableNode = mangling.comparableNode(ofTypeMangledAs: typeName) {
                    recordsByComparableNode[comparableNode] = recordsByComparableNode[comparableNode] ?? record
                }
            }
        }
    }

    /// The record of the type, or `nil` when the compiler wrote none.
    func record(of type: Swift3NominalType) -> RecordedFieldDescriptor? {
        if let record = recordsByTypeName[type.mangledName] { return record }
        guard !recordsByComparableNode.isEmpty else { return nil }
        return mangling.comparableNode(ofTypeMangledAs: type.mangledName).flatMap { recordsByComparableNode[$0] }
    }

    /// The reference to the name of the superclass of what `record` describes.
    /// It is null, or `nil`, for anything that has none.
    func superclassReference(of record: RecordedFieldDescriptor) -> Swift3NameReference? {
        switch mangling.grammar {
        case .swift3: superclassReferences[record.address]
        case .swift4: record.superclassReference.map { Swift3NameReference(address: $0, section: Self.section, recordAddress: record.address) }
        }
    }

    /// What is recorded of the superclass of `type`. It goes before what the
    /// class object says, which for `_SwiftNativeNSArray` and the like is a
    /// class of the runtime's where the source has none.
    func superclass(of type: Swift3NominalType, in image: LegacyImage) -> Superclass {
        guard let fieldDescriptor = record(of: type) else {
            return superclassRecords.references[type.mangledName].map { Superclass.named($0) } ?? .unrecorded
        }
        guard let reference = superclassReference(of: fieldDescriptor) else {
            return superclassRecords.isComplete ? .absent : .unrecorded
        }
        return (try? image.uint32(at: reference.address)) == 0 ? .absent : .named(reference)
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
