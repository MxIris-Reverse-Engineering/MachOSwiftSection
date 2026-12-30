import MachOBase
import MachOSwiftSection

/// The records of `__swift4_fieldmd`, `__swift4_assocty`, `__swift4_builtin`
/// and `__swift4_capture`. They have the Swift 5 layout already and stay where
/// they are; only the mangled names they share refer to records that move.
final class Swift4_2ReflectionRecords {
    /// One type's record of `__swift4_fieldmd`.
    struct FieldDescriptor {
        let address: UInt64
        let typeName: UInt64
        /// Set for a class with a superclass, generic arguments included.
        let superclassName: UInt64?
        /// Where the next record starts.
        let end: UInt64
    }

    /// A reference from a record to a mangled name.
    private struct NameReference {
        let address: UInt64
        let nameAddress: UInt64
        let section: String
        let recordAddress: UInt64
        /// What is lost with the name.
        let role: String
    }

    static let fieldSection = "__swift4_fieldmd"
    static let associatedTypeSection = "__swift4_assocty"
    static let builtinTypeSection = "__swift4_builtin"
    static let captureSection = "__swift4_capture"

    private let image: LegacyImage
    private let names: Swift4_2MangledNames
    private let skippedRecords: SkippedRecordList

    private var nameReferences: [NameReference] = []
    private var fieldDescriptors: [FieldDescriptor] = []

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
                try image.setRelativeReference(at: reference.address, to: nil)
                continue
            }
            if name.address != reference.nameAddress {
                try image.setRelativeReference(at: reference.address, to: name.address)
            }
        }
    }

    private func addNameReference(at address: UInt64, section: String, recordAddress: UInt64, role: String) {
        // Which includes a reference leading out of the file: the name is as
        // good as absent, and is made so.
        do {
            guard let nameAddress = try image.relativeTarget(at: address) else { return }
            nameReferences.append(NameReference(address: address, nameAddress: nameAddress, section: section, recordAddress: recordAddress, role: role))
        } catch {
            skippedRecords.append(section: section, address: recordAddress, reason: "\(role) is left out: \(SkippedRecordList.reason(of: error))")
            try? image.setRelativeReference(at: address, to: nil)
        }
    }

    // MARK: - Fields

    private lazy var fieldDescriptorsByContext: [UInt64: FieldDescriptor] = Dictionary(
        fieldDescriptors.compactMap { fieldDescriptor in
            (try? names.name(at: fieldDescriptor.typeName))?.solelyReferencedContext.map { ($0, fieldDescriptor) }
        },
        uniquingKeysWith: { first, _ in first }
    )

    private lazy var fieldDescriptorsByTypeName: [Swift4_2NominalTypeName: FieldDescriptor] = Dictionary(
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
    func fieldDescriptor(of context: Swift4_2Context, in graph: Swift4_2ContextGraph) -> FieldDescriptor? {
        if let fieldDescriptor = fieldDescriptorsByContext[context.address] {
            return fieldDescriptor
        }
        return graph.nominalTypeName(of: context).flatMap { fieldDescriptorsByTypeName[$0] }
    }

    /// The names of the types a type's stored properties or cases have, and of
    /// its superclass.
    func typeNames(in fieldDescriptor: FieldDescriptor) -> [UInt64] {
        var typeNames = fieldDescriptor.superclassName.map { [$0] } ?? []
        var fieldRecord = RecordFields<FieldRecord.Layout>(at: RecordFields<MachOSwiftSection.FieldDescriptor.Layout>(at: fieldDescriptor.address).end)
        while fieldRecord.address < fieldDescriptor.end {
            if let typeName = try? image.relativeTarget(at: fieldRecord.address(of: \.mangledTypeName)) {
                typeNames.append(typeName)
            }
            fieldRecord = RecordFields(at: fieldRecord.end)
        }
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
            guard let fieldDescriptor = self.fieldDescriptor(at: position, sectionEnd: sectionEnd) else {
                if damagedAddress == nil {
                    damagedAddress = position
                    skippedRecords.append(section: Self.fieldSection, address: position, reason: "it is no field descriptor, or has more fields than the section has room for")
                    position += UInt64(RecordFields<MachOSwiftSection.FieldDescriptor.Layout>.size)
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
            addNameReferences(of: fieldDescriptor)
            position = fieldDescriptor.end
        }
        if let damagedAddress {
            try truncate(section, at: damagedAddress)
        }
    }

    private func fieldDescriptor(at address: UInt64, sectionEnd: UInt64) -> FieldDescriptor? {
        let fields = RecordFields<MachOSwiftSection.FieldDescriptor.Layout>(at: address)
        guard fields.end <= sectionEnd,
              let kind = try? image.uint16(at: fields.address(of: \.kind)),
              let fieldDescriptorKind = FieldDescriptorKind(rawValue: kind), fieldDescriptorKind != .unknown,
              let fieldRecordSize = try? image.uint16(at: fields.address(of: \.fieldRecordSize)),
              Int(fieldRecordSize) == RecordFields<FieldRecord.Layout>.size,
              let fieldCount = try? image.uint32(at: fields.address(of: \.numFields)),
              UInt64(fieldCount) * UInt64(fieldRecordSize) <= sectionEnd - fields.end,
              let typeName = try? image.relativeTarget(at: fields.address(of: \.mangledTypeName)),
              let firstNameByte = try? image.byte(at: typeName), firstNameByte != 0
        else { return nil }
        return FieldDescriptor(
            address: address,
            typeName: typeName,
            superclassName: try? image.relativeTarget(at: fields.address(of: \.superclass)),
            end: fields.end + UInt64(fieldCount) * UInt64(fieldRecordSize)
        )
    }

    private func addNameReferences(of fieldDescriptor: FieldDescriptor) {
        let fields = RecordFields<MachOSwiftSection.FieldDescriptor.Layout>(at: fieldDescriptor.address)
        addNameReference(at: fields.address(of: \.mangledTypeName), section: Self.fieldSection, recordAddress: fieldDescriptor.address, role: "the type's name")
        addNameReference(at: fields.address(of: \.superclass), section: Self.fieldSection, recordAddress: fieldDescriptor.address, role: "the superclass's name")
        var fieldRecord = RecordFields<FieldRecord.Layout>(at: fields.end)
        while fieldRecord.address < fieldDescriptor.end {
            addNameReference(at: fieldRecord.address(of: \.mangledTypeName), section: Self.fieldSection, recordAddress: fieldRecord.address, role: "the type of the field")
            fieldRecord = RecordFields(at: fieldRecord.end)
        }
    }

    /// At least 16 bytes, a multiple of 4.
    private func overwriteWithEmptyRecords(from start: UInt64, to end: UInt64) throws {
        guard let byteCount = Int(exactly: end - start) else { return }
        try image.setBytes(repeatElement(0, count: byteCount), at: start)
        let recordSize = UInt64(RecordFields<MachOSwiftSection.FieldDescriptor.Layout>.size)
        var position = start
        while position < end {
            let fields = RecordFields<MachOSwiftSection.FieldDescriptor.Layout>(at: position)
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
        try readRecords(of: Self.associatedTypeSection, headerSize: RecordFields<AssociatedTypeDescriptor.Layout>.size) { address in
            let fields = RecordFields<AssociatedTypeDescriptor.Layout>(at: address)
            let associatedTypeCount = try image.uint32(at: fields.address(of: \.numAssociatedTypes))
            let recordSize = try image.uint32(at: fields.address(of: \.associatedTypeRecordSize))
            guard associatedTypeCount == 0 || Int(recordSize) == RecordFields<AssociatedTypeRecord.Layout>.size else { return nil }
            return UInt64(associatedTypeCount) * UInt64(recordSize)
        } addingNames: { address, end in
            let fields = RecordFields<AssociatedTypeDescriptor.Layout>(at: address)
            addNameReference(at: fields.address(of: \.conformingTypeName), section: Self.associatedTypeSection, recordAddress: address, role: "the conforming type's name")
            addNameReference(at: fields.address(of: \.protocolTypeName), section: Self.associatedTypeSection, recordAddress: address, role: "the protocol's name")
            var associatedType = RecordFields<AssociatedTypeRecord.Layout>(at: fields.end)
            while associatedType.address < end {
                addNameReference(at: associatedType.address(of: \.substitutedTypeName), section: Self.associatedTypeSection, recordAddress: associatedType.address, role: "the associated type")
                associatedType = RecordFields(at: associatedType.end)
            }
        }
    }

    private func readBuiltinTypes() throws {
        for address in try image.recordAddresses(inSection: Self.builtinTypeSection, stride: RecordFields<BuiltinTypeDescriptor.Layout>.size) {
            let fields = RecordFields<BuiltinTypeDescriptor.Layout>(at: address)
            addNameReference(at: fields.address(of: \.typeName), section: Self.builtinTypeSection, recordAddress: address, role: "the type's name")
        }
    }

    private func readCaptures() throws {
        let captureTypeSize = UInt64(RecordFields<CaptureTypeRecord.Layout>.size)
        let metadataSourceSize = UInt64(RecordFields<MetadataSourceRecord.Layout>.size)
        try readRecords(of: Self.captureSection, headerSize: RecordFields<CaptureDescriptor.Layout>.size) { address in
            let fields = RecordFields<CaptureDescriptor.Layout>(at: address)
            let captureTypeCount = try image.uint32(at: fields.address(of: \.numberOfCaptureTypes))
            let metadataSourceCount = try image.uint32(at: fields.address(of: \.numberOfMetadataSources))
            return UInt64(captureTypeCount) * captureTypeSize + UInt64(metadataSourceCount) * metadataSourceSize
        } addingNames: { address, end in
            let fields = RecordFields<CaptureDescriptor.Layout>(at: address)
            guard let captureTypeCount = try? image.uint32(at: fields.address(of: \.numberOfCaptureTypes)) else { return }
            let metadataSourcesAddress = fields.end + UInt64(captureTypeCount) * captureTypeSize
            var captureType = RecordFields<CaptureTypeRecord.Layout>(at: fields.end)
            while captureType.address < metadataSourcesAddress {
                addNameReference(at: captureType.address(of: \.mangledTypeName), section: Self.captureSection, recordAddress: address, role: "the type of a captured value")
                captureType = RecordFields(at: captureType.end)
            }
            // Its other string is an expression, not a mangled name.
            var metadataSource = RecordFields<MetadataSourceRecord.Layout>(at: metadataSourcesAddress)
            while metadataSource.address < end {
                addNameReference(at: metadataSource.address(of: \.mangledTypeName), section: Self.captureSection, recordAddress: address, role: "the type of a metadata source")
                metadataSource = RecordFields(at: metadataSource.end)
            }
        }
    }

    // MARK: - Sections of records with a size of their own

    /// Goes through a section record by record. `readTrailingSize` tells how
    /// much follows a record's header, `nil` or an error for a damaged one. The section ends
    /// before a damaged record, since nothing tells where the next would start.
    private func readRecords(
        of sectionName: String,
        headerSize: Int,
        trailingSize readTrailingSize: (_ address: UInt64) throws -> UInt64?,
        addingNames addNames: (_ address: UInt64, _ end: UInt64) -> Void
    ) throws {
        guard let section = try self.section(named: sectionName) else { return }
        let sectionEnd = section.address + section.size
        var position = section.address
        while position < sectionEnd {
            let headerEnd = position + UInt64(headerSize)
            guard headerEnd <= sectionEnd, let trailingSize = try? readTrailingSize(position), trailingSize <= sectionEnd - headerEnd else {
                skippedRecords.append(section: sectionName, address: position, reason: "it is larger than the section has room for, and whatever is behind it cannot be found")
                try truncate(section, at: position)
                return
            }
            addNames(position, headerEnd + trailingSize)
            position = headerEnd + trailingSize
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
