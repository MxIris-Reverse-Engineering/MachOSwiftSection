import MachOBase
import MachOKit
import MachOSwiftSection

/// The records of `__swift4_fieldmd`, `__swift4_assocty`, `__swift4_builtin`
/// and `__swift4_capture`. They have the Swift 5 layout already and stay where
/// they are; only the mangled names they share refer to records that move.
final class Swift4_2ReflectionRecords {
    /// A reference from a record to a mangled name.
    private struct NameReference {
        let address: UInt64
        let nameAddress: UInt64
        let section: String
        let recordAddress: UInt64
        /// What is lost with the name.
        let role: String
        /// What the file then does not record.
        let lostFacts: UnrecordedSwiftFacts
    }

    static let fieldSection = "__swift4_fieldmd"
    static let associatedTypeSection = "__swift4_assocty"
    static let builtinTypeSection = "__swift4_builtin"
    static let captureSection = "__swift4_capture"

    private let image: LegacyImage
    private let names: Swift4_2MangledNames
    private let skippedRecords: SkippedRecordList

    private var nameReferences: [NameReference] = []
    private var fieldDescriptors: [RecordedFieldDescriptor] = []

    /// What went with the records, or the names in them, that cannot be read.
    private(set) var unrecordedFacts: UnrecordedSwiftFacts = []

    /// Reads the sections. A damaged record is taken out of its section, so
    /// that the ones left are all a reader meets.
    init(image: LegacyImage, names: Swift4_2MangledNames, skippedRecords: SkippedRecordList) throws {
        self.image = image
        self.names = names
        self.skippedRecords = skippedRecords
        try readFieldDescriptors()
        try readAssociatedTypes()
        try readBuiltinTypes()
        try readCaptures()
    }

    // MARK: - Names

    /// Where the names are that the records refer to, in the order of the
    /// records and as often as they do.
    var nameAddresses: [UInt64] {
        nameReferences.map(\.nameAddress)
    }

    func addContexts(to graph: Swift4_2ContextGraph) {
        for reference in nameReferences {
            graph.addContexts(namedAt: reference.nameAddress, foundThrough: reference.section)
        }
    }

    /// Points every reference to a name that was respelled at the new name,
    /// and makes every one null whose name cannot be read: a record without a
    /// name rather than one with a wrong name.
    func updateNameReferences(using graph: Swift4_2ContextGraph) throws {
        for reference in nameReferences {
            let name: Swift4_2MangledName
            do {
                name = try graph.rewritableName(at: reference.nameAddress)
            } catch {
                skippedRecords.append(section: reference.section, address: reference.recordAddress, reason: "\(reference.role) is left out: \(SkippedRecordList.reason(of: error))")
                unrecordedFacts.formUnion(reference.lostFacts)
                try image.setRelativeReference(at: reference.address, to: nil)
                continue
            }
            if name.address != reference.nameAddress {
                try image.setRelativeReference(at: reference.address, to: name.address)
            }
        }
    }

    /// Takes in the name `field` of `record` refers to. What is wrong with it
    /// is reported for the record at `recordAddress`, or for `record`.
    private func addNameReference<Record: LocatableLayoutWrapper, Pointer: RelativePointerProtocol>(
        _ field: KeyPath<Record.Layout, Pointer>,
        of record: Record,
        section: String,
        recordAddress: UInt64? = nil,
        role: String,
        losing lostFacts: UnrecordedSwiftFacts = []
    ) {
        addNameReference(
            record.layout[keyPath: field],
            at: record.address(of: field),
            section: section,
            recordAddress: recordAddress ?? record.address,
            role: role,
            losing: lostFacts
        )
    }

    private func addNameReference(
        _ pointer: some RelativePointerProtocol,
        at address: UInt64,
        section: String,
        recordAddress: UInt64,
        role: String,
        losing lostFacts: UnrecordedSwiftFacts = []
    ) {
        // Which includes a reference leading out of the file: the name is as
        // good as absent, and is made so.
        do {
            guard let nameAddress = try image.context.targetAddress(of: pointer, at: address) else { return }
            nameReferences.append(NameReference(address: address, nameAddress: nameAddress, section: section, recordAddress: recordAddress, role: role, lostFacts: lostFacts))
        } catch {
            skippedRecords.append(section: section, address: recordAddress, reason: "\(role) is left out: \(SkippedRecordList.reason(of: error))")
            unrecordedFacts.formUnion(lostFacts)
            try? image.setRelativeReference(at: address, to: nil)
        }
    }

    // MARK: - Fields

    private lazy var fieldDescriptorsByContext: [UInt64: RecordedFieldDescriptor] = Dictionary(
        fieldDescriptors.compactMap { fieldDescriptor in
            (try? names.name(at: fieldDescriptor.typeName))?.solelyReferencedContext.map { ($0, fieldDescriptor) }
        },
        uniquingKeysWith: { first, _ in first }
    )

    private lazy var fieldDescriptorsByTypeName: [Swift4_2NominalTypeName: RecordedFieldDescriptor] = Dictionary(
        fieldDescriptors.compactMap { fieldDescriptor in
            guard let name = try? names.name(at: fieldDescriptor.typeName), name.references.isEmpty,
                  let typeName = Swift4_2NominalTypeName(mangledType: name.text)
            else { return nil }
            return (typeName, fieldDescriptor)
        },
        uniquingKeysWith: { first, _ in first }
    )

    /// The record of the type `context` describes, which a 4.2 descriptor does
    /// not refer to: it is the one naming the type, by the descriptor's
    /// address or in full. `nil` for a type without one.
    func fieldDescriptor(of context: Swift4_2Context, in graph: Swift4_2ContextGraph) -> RecordedFieldDescriptor? {
        if let fieldDescriptor = fieldDescriptorsByContext[context.address] {
            return fieldDescriptor
        }
        return graph.nominalTypeName(of: context).flatMap { fieldDescriptorsByTypeName[$0] }
    }

    /// The names of the types a type's stored properties or cases have, and of
    /// its superclass.
    func typeNames(in fieldDescriptor: RecordedFieldDescriptor) -> [UInt64] {
        var typeNames = fieldDescriptor.superclassName.map { [$0] } ?? []
        // The section was found to be whole when the descriptor was read.
        let fieldRecords = (try? fieldDescriptor.fieldRecords(in: image)) ?? []
        typeNames += fieldRecords.compactMap { try? $0.targetAddress(of: \.mangledTypeName, in: image.context) }
        return typeNames
    }

    /// The records tell their own sizes, so one with a wrong size hides where
    /// the next starts. The next is then the first place behind it that reads
    /// as one, and what lies between is written over with empty records of an
    /// unknown kind.
    private func readFieldDescriptors() throws {
        guard let section = try self.section(named: Self.fieldSection) else { return }
        let sectionEnd = section.address + section.size
        let recordAlignment: UInt64 = 4
        var damagedAddress: UInt64?
        var position = section.address
        while position < sectionEnd {
            guard let fieldDescriptor = RecordedFieldDescriptor(at: position, sectionEnd: sectionEnd, in: image) else {
                if damagedAddress == nil {
                    damagedAddress = position
                    skippedRecords.append(section: Self.fieldSection, address: position, reason: "it is no field descriptor, or has more fields than the section has room for")
                    unrecordedFacts.insert(.fieldTypes)
                    position += UInt64(FieldDescriptor.layoutSize)
                } else {
                    position += recordAlignment
                }
                continue
            }
            if let start = damagedAddress {
                try overwriteWithEmptyRecords(from: start, to: position)
                damagedAddress = nil
            }
            fieldDescriptors.append(fieldDescriptor)
            try addNameReferences(of: fieldDescriptor)
            position = fieldDescriptor.end
        }
        if let damagedAddress {
            try truncate(section, at: damagedAddress)
        }
    }

    private func addNameReferences(of recordedDescriptor: RecordedFieldDescriptor) throws {
        let fieldDescriptor: FieldDescriptor = try image.record(at: recordedDescriptor.address)
        addNameReference(\.mangledTypeName, of: fieldDescriptor, section: Self.fieldSection, role: "the type's name", losing: .fieldTypes)
        // Whoever looks for the superclass tells what is lost with it.
        addNameReference(
            fieldDescriptor.superclassPointer,
            at: fieldDescriptor.address(of: \.superclass),
            section: Self.fieldSection,
            recordAddress: fieldDescriptor.address,
            role: "the superclass's name"
        )
        for fieldRecord in try recordedDescriptor.fieldRecords(in: image) {
            addNameReference(\.mangledTypeName, of: fieldRecord, section: Self.fieldSection, role: "the type of the field", losing: .fieldTypes)
        }
    }

    /// At least 16 bytes, a multiple of 4.
    private func overwriteWithEmptyRecords(from start: UInt64, to end: UInt64) throws {
        guard let byteCount = Int(exactly: end - start) else { return }
        try image.setBytes(repeatElement(0, count: byteCount), at: start)
        let recordSize = UInt64(RecordFields<FieldDescriptor.Layout>.size)
        var position = start
        while position < end {
            let fields = RecordFields<FieldDescriptor.Layout>(at: position)
            try image.setUInt16(FieldDescriptorKind.unknown.rawValue, at: fields.address(of: \.kind))
            let remainingSize = end - position
            guard remainingSize < 2 * recordSize else {
                position += recordSize
                continue
            }
            // The last one takes the rest in, as the one field it has.
            if remainingSize > recordSize {
                try image.setUInt16(UInt16(remainingSize - recordSize), at: fields.address(of: \.fieldRecordSize))
                try image.setUInt32(1, at: fields.address(of: \.numFields))
            }
            position = end
        }
    }

    // MARK: - The other sections

    private func readAssociatedTypes() throws {
        try readRecords(of: Self.associatedTypeSection, losing: .associatedTypeWitnesses) { (descriptor: AssociatedTypeDescriptor) in
            descriptor.numAssociatedTypes == 0 || Int(descriptor.associatedTypeRecordSize) == AssociatedTypeRecord.layoutSize
        } addingNames: { descriptor, end in
            addNameReference(\.conformingTypeName, of: descriptor, section: Self.associatedTypeSection, role: "the conforming type's name", losing: .associatedTypeWitnesses)
            addNameReference(\.protocolTypeName, of: descriptor, section: Self.associatedTypeSection, role: "the protocol's name", losing: .associatedTypeWitnesses)
            for address in stride(from: descriptor.end, to: end, by: AssociatedTypeRecord.layoutSize) {
                let associatedType: AssociatedTypeRecord = try image.record(at: address)
                addNameReference(\.substitutedTypeName, of: associatedType, section: Self.associatedTypeSection, role: "the associated type", losing: .associatedTypeWitnesses)
            }
        }
    }

    private func readBuiltinTypes() throws {
        for address in try image.recordAddresses(inSection: Self.builtinTypeSection, stride: BuiltinTypeDescriptor.layoutSize) {
            let descriptor: BuiltinTypeDescriptor = try image.record(at: address)
            addNameReference(\.typeName, of: descriptor, section: Self.builtinTypeSection, role: "the type's name")
        }
    }

    private func readCaptures() throws {
        try readRecords(of: Self.captureSection) { (descriptor: CaptureDescriptor, end: UInt64) in
            let metadataSourcesAddress = UInt64(descriptor.metadataSourceRecordsOffset)
            for address in stride(from: descriptor.end, to: metadataSourcesAddress, by: CaptureTypeRecord.layoutSize) {
                let captureType: CaptureTypeRecord = try image.record(at: address)
                addNameReference(\.mangledTypeName, of: captureType, section: Self.captureSection, recordAddress: descriptor.address, role: "the type of a captured value")
            }
            // Its other string is an expression, not a mangled name.
            for address in stride(from: metadataSourcesAddress, to: end, by: MetadataSourceRecord.layoutSize) {
                let metadataSource: MetadataSourceRecord = try image.record(at: address)
                addNameReference(\.mangledTypeName, of: metadataSource, section: Self.captureSection, recordAddress: descriptor.address, role: "the type of a metadata source")
            }
        }
    }

    // MARK: - Sections of records with a size of their own

    /// Goes through a section record by record. The section ends before a
    /// damaged record, one `isIntact` denies or there is no room for, since
    /// nothing tells where the next would start: `lostFacts` are lost then.
    private func readRecords<Descriptor: TopLevelDescriptor>(
        of sectionName: String,
        losing lostFacts: UnrecordedSwiftFacts = [],
        isIntact: (Descriptor) -> Bool = { _ in true },
        addingNames addNames: (_ descriptor: Descriptor, _ end: UInt64) throws -> Void
    ) throws {
        guard let section = try self.section(named: sectionName) else { return }
        let sectionEnd = section.address + section.size
        var position = section.address
        while position < sectionEnd {
            guard let descriptor: Descriptor = try? image.record(at: position), isIntact(descriptor), UInt64(descriptor.actualSize) <= sectionEnd - position else {
                skippedRecords.append(section: sectionName, address: position, reason: "it is larger than the section has room for, and whatever is behind it cannot be found")
                unrecordedFacts.formUnion(lostFacts)
                try truncate(section, at: position)
                return
            }
            let end = position + UInt64(descriptor.actualSize)
            try addNames(descriptor, end)
            position = end
        }
    }

    /// The section, with every byte of it in the file; `nil` for an empty or a
    /// missing one.
    private func section(named name: String) throws -> LegacyImage.Section? {
        _ = try image.recordAddresses(inSection: name, stride: 1)
        guard let section = image.section(named: name), section.size > 0 else { return nil }
        return section
    }

    private func truncate(_ section: LegacyImage.Section, at end: UInt64) throws {
        guard let size = Int(exactly: end - section.address) else { return }
        try image.moveSection(section.name, to: section.address, size: size)
    }
}
