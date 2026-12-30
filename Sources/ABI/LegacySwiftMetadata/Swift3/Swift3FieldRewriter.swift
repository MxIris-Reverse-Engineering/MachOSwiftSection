import Demangling
import MachOBase
import MachOSwiftSection

/// Writes the field descriptors of the types of a Swift 3.0 to 4.0 image.
///
/// Swift 4.0 wrote most types one, which takes no more than new names. Of a
/// type without, as all of Swift 3 are, the type's own descriptor has the names
/// of the fields, and symbols have the types of some: see
/// ``Swift3StoredPropertySymbols``. Nothing has the types of an enum's
/// payloads then, only which cases have one.
///
/// Whether a property is variable is in neither. It is worked out from the
/// symbols for every one.
final class Swift3FieldRewriter {
    /// The records of `__swift3_fieldmd` in the new layout.
    private struct RespelledRecords {
        /// The new records, by the address of the old one.
        var addresses: [UInt64: UInt64] = [:]
        /// Where the first one is; they are one behind the other.
        var start: UInt64?
        var size = 0
    }

    private enum RespelledName {
        /// The reference is null.
        case absent
        /// It cannot be read, and has been reported.
        case unreadable
        case respelled(UInt64)

        var address: UInt64? {
            if case .respelled(let address) = self { address } else { nil }
        }
    }

    private static let fieldSection = "__swift5_fieldmd"
    private static let builtinTypeSection = "__swift3_builtin"
    private static let captureSection = "__swift3_capture"

    /// The sections whose records are used where they are, with the names they
    /// have since Swift 5.0.
    private static let keptSections = [
        "__swift3_typeref": "__swift5_typeref",
        "__swift3_reflstr": "__swift5_reflstr",
        builtinTypeSection: "__swift5_builtin",
        captureSection: "__swift5_capture",
    ]

    private let image: LegacyImage
    private let records: Swift3FieldRecords
    private let symbolTable: SymbolTableRewriter
    private let mangling: Swift3Mangling
    private let emitter: ContextEmitter
    private let skippedRecords: SkippedRecordList

    private lazy var propertySymbols = Swift3StoredPropertySymbols(symbolTable: symbolTable, mangling: mangling)
    private var knownRespelledRecords: RespelledRecords?

    /// What turned out to be nowhere in the file.
    private(set) var unrecordedFacts: UnrecordedSwiftFacts = []

    /// `symbolTable` still has the symbols where the file has them.
    init(records: Swift3FieldRecords, symbolTable: SymbolTableRewriter, mangling: Swift3Mangling, emitter: ContextEmitter, skippedRecords: SkippedRecordList) {
        image = emitter.image
        self.records = records
        self.symbolTable = symbolTable
        self.mangling = mangling
        self.emitter = emitter
        self.skippedRecords = skippedRecords
    }

    /// Whether the image has the reflection sections: they came with Swift 4.0,
    /// and what has their names in an earlier file is in no layout known here.
    private var hasReflectionSections: Bool {
        mangling.grammar == .swift4
    }

    /// Appends the field descriptor of `type` and returns its address, or `nil`
    /// when nothing in the file says what its fields are. Called once for each
    /// type, right before the type's own record is written.
    func emitFieldDescriptor(of type: Swift3NominalType) throws -> UInt64? {
        if let record = records.record(of: type), let address = try respelledRecords().addresses[record.address] {
            return address
        }
        return try emitFieldDescriptor(fromNamesIn: type)
    }

    /// Places the section of the new field descriptors. Called once, when every
    /// record has been written.
    ///
    /// Only the respelled records are in it, which are those of protocols and of
    /// types without a descriptor too. An image that had no such section gets
    /// none: a reader takes one that is there for a list of all there is, an
    /// image's `@objc` protocols included.
    func placeSections() throws {
        guard hasReflectionSections else { return }
        if let oldSection = image.section(named: Swift3FieldRecords.section) {
            let newRecords = try respelledRecords()
            try image.placeSection(Self.fieldSection, insteadOf: Swift3FieldRecords.section, at: newRecords.start ?? oldSection.address, size: newRecords.size)
        }
        try respellBuiltinTypes()
        try respellCaptures()
        for (oldName, name) in Self.keptSections where image.section(named: oldName) != nil {
            try image.renameSection(oldName, to: name)
        }
    }

    // MARK: - From a field descriptor

    /// The section's records with every name as Swift 5 spells it, appended the
    /// first time they are asked for. One without a readable name of its own is
    /// left out.
    private func respelledRecords() throws -> RespelledRecords {
        if let knownRespelledRecords {
            return knownRespelledRecords
        }
        var oldAddresses: [UInt64] = []
        var specifications: [FieldDescriptorSpecification] = []
        for record in hasReflectionSections ? records.records : [] {
            guard let specification = try respelledSpecification(of: record) else { continue }
            oldAddresses.append(record.address)
            specifications.append(specification)
        }
        let newAddresses = try emitter.fieldDescriptors(specifications)
        let newRecords = RespelledRecords(
            addresses: Dictionary(zip(oldAddresses, newAddresses), uniquingKeysWith: { first, _ in first }),
            start: newAddresses.first,
            size: specifications.reduce(0) { $0 + $1.size }
        )
        knownRespelledRecords = newRecords
        return newRecords
    }

    private func respelledSpecification(of record: RecordedFieldDescriptor) throws -> FieldDescriptorSpecification? {
        let fields = RecordFields<FieldDescriptor.Layout>(at: record.address)
        guard let typeName = try respelledName(at: fields.address(of: \.mangledTypeName), section: Swift3FieldRecords.section, recordAddress: record.address, role: "the type's name").address else {
            return nil
        }
        return try FieldDescriptorSpecification(
            kind: record.kind,
            typeName: typeName,
            superclassName: respelledName(at: fields.address(of: \.superclass), section: Swift3FieldRecords.section, recordAddress: record.address, role: "the superclass's name").address,
            fields: respelledFields(of: record)
        )
    }

    private func respelledFields(of record: RecordedFieldDescriptor) throws -> [FieldDescriptorSpecification.Field] {
        // The declaration with the stored properties, `nil` for an enum: its
        // cases are in no symbol.
        let hasStoredProperties = record.kind == .struct || record.kind == .class || record.kind == .objCClass
        let typeDeclaration = hasStoredProperties ? try? mangling.typeDeclarationNode(mangledAs: image.string(at: record.typeName)) : nil
        return try record.fieldRecords.map { address in
            let fields = RecordFields<FieldRecord.Layout>(at: address)
            let typeName = try respelledName(at: fields.address(of: \.mangledTypeName), section: Swift3FieldRecords.section, recordAddress: address, role: "the type of the field")
            switch typeName {
            case .respelled: break
            case .unreadable: unrecordedFacts.insert(.fieldTypes)
            case .absent where hasStoredProperties: unrecordedFacts.insert(.fieldTypes)
            // A case without a payload.
            case .absent: break
            }
            let name: (address: UInt64, text: String)? = skippedRecords.reading(section: Swift3FieldRecords.section, address: address) {
                try image.relativeTarget(at: fields.address(of: \.fieldName)).map { (address: $0, text: try image.string(at: $0)) }
            } ?? nil
            // Which cases are indirect is all the flags of the time say.
            var flags = FieldRecordFlags(rawValue: try image.uint32(at: fields.address(of: \.flags))).intersection(.isIndirectCase)
            if hasStoredProperties, isVariable(name?.text, in: typeDeclaration) {
                flags.insert(.isVariadic)
            }
            return FieldDescriptorSpecification.Field(flags: flags, typeName: typeName.address, name: name?.address)
        }
    }

    private func isVariable(_ propertyName: String?, in typeDeclaration: Node?) -> Bool {
        guard let propertyName, let typeDeclaration else {
            return Swift3StoredPropertySymbols.Evidence().isVariable
        }
        return propertySymbols.evidence(ofPropertyNamed: propertyName, in: typeDeclaration).isVariable
    }

    // MARK: - From the type's own descriptor

    /// Appends a field descriptor made from the names in the type's descriptor
    /// and what symbols say of the properties.
    private func emitFieldDescriptor(fromNamesIn type: Swift3NominalType) throws -> UInt64? {
        guard type.fieldNameCount > 0 else { return nil }
        if case .enumeration = type.kind, try image.uint32(at: type.fieldNamesReference) == 0 {
            // One imported from C, or an `@objc` one: a value of it need not be
            // any of the cases, so nobody is told their names. Swift 5 has no
            // field descriptor for either.
            return nil
        }
        let names = skippedRecords.reading(section: Swift3TypeFinder.typeSection, address: type.address) { try fieldNames(of: type) }
        guard let names else {
            unrecordedFacts.insert(.fieldTypes)
            return nil
        }
        return try emitter.fieldDescriptors([FieldDescriptorSpecification(
            kind: fieldDescriptorKind(of: type),
            typeName: Swift3Mangling.mangledType(type.declaration.node).map { try emitter.address(ofString: $0) },
            // In the type's descriptor.
            superclassName: nil,
            fields: names.enumerated().map { index, name in
                try field(name, at: index, of: type)
            }
        )]).first
    }

    private func field(_ name: (address: UInt64, text: String), at index: Int, of type: Swift3NominalType) throws -> FieldDescriptorSpecification.Field {
        if case .enumeration = type.kind {
            // The type of a payload is in the code of a function alone.
            if index < type.payloadCaseCount {
                unrecordedFacts.insert(.fieldTypes)
            }
            return FieldDescriptorSpecification.Field(flags: [], typeName: nil, name: name.address)
        }
        let evidence = propertySymbols.evidence(ofPropertyNamed: name.text, in: type.declaration.node)
        let mangledType = evidence.typeNode.flatMap(Swift3Mangling.mangledType)
        if mangledType == nil {
            unrecordedFacts.insert(.fieldTypes)
        }
        return try FieldDescriptorSpecification.Field(
            flags: evidence.isVariable ? .isVariadic : [],
            typeName: mangledType.map { try emitter.address(ofString: $0) },
            name: name.address
        )
    }

    /// The names of the fields or cases, with where each is. Throws unless there
    /// are as many as the descriptor counts: with one missing, nothing tells
    /// which field a name is of.
    private func fieldNames(of type: Swift3NominalType) throws -> [(address: UInt64, text: String)] {
        guard let firstNameAddress = try image.relativeTarget(at: type.fieldNamesReference) else {
            throw UnreadableRecordError(reason: "the type is kept without its fields: it has \(type.fieldNameCount) and no names for them")
        }
        var names: [(address: UInt64, text: String)] = []
        var nextAddress = firstNameAddress
        while names.count < type.fieldNameCount {
            let nameBytes = try image.nullTerminatedBytes(at: nextAddress)
            guard !nameBytes.isEmpty else {
                throw UnreadableRecordError(reason: "the type is kept without its fields: it has \(type.fieldNameCount), and names for \(names.count) of them")
            }
            names.append((nextAddress, String(decoding: nameBytes, as: UTF8.self)))
            nextAddress += UInt64(nameBytes.count) + 1
        }
        // An empty name ends the list.
        guard try image.byte(at: nextAddress) == 0 else {
            throw UnreadableRecordError(reason: "the type is kept without its fields: it has \(type.fieldNameCount), and names for more")
        }
        return names
    }

    private func fieldDescriptorKind(of type: Swift3NominalType) -> FieldDescriptorKind {
        switch type.kind {
        case .structure: return .struct
        case .class: return .class
        case .enumeration(let payloadCaseCountAndPayloadSizeOffset, _):
            // One whose size depends on its arguments has a place for the size
            // in its metadata, and is of the plain kind.
            let payloadSizeOffset = payloadCaseCountAndPayloadSizeOffset >> 24
            return type.payloadCaseCount > 1 && payloadSizeOffset == 0 ? .multiPayloadEnum : .enum
        }
    }

    // MARK: - Names

    /// The type name `reference` leads to, appended as Swift 5 spells it. What
    /// cannot be read costs the record the name and is reported; `role` says
    /// what it is the name of.
    private func respelledName(at reference: UInt64, section: String, recordAddress: UInt64, role: String) throws -> RespelledName {
        let mangledType: String?
        do {
            mangledType = try image.relativeTarget(at: reference).map { try mangling.currentMangledType(for: image.string(at: $0)) }
        } catch {
            skippedRecords.append(section: section, address: recordAddress, reason: "\(role) is left out: \(SkippedRecordList.reason(of: error))")
            return .unreadable
        }
        guard let mangledType else { return .absent }
        return try .respelled(emitter.address(ofString: mangledType))
    }

    /// Points the reference at the respelled name, or makes it null: a record
    /// without a name rather than one with a wrong name.
    private func respellName(at reference: UInt64, section: String, recordAddress: UInt64, role: String) throws {
        let name = try respelledName(at: reference, section: section, recordAddress: recordAddress, role: role)
        try image.setRelativeReference(at: reference, to: name.address)
    }

    // MARK: - The other sections

    private func respellBuiltinTypes() throws {
        for address in try image.recordAddresses(inSection: Self.builtinTypeSection, stride: RecordFields<BuiltinTypeDescriptor.Layout>.size) {
            let fields = RecordFields<BuiltinTypeDescriptor.Layout>(at: address)
            try respellName(at: fields.address(of: \.typeName), section: Self.builtinTypeSection, recordAddress: address, role: "the type's name")
        }
    }

    /// The records tell their own sizes. The section ends before a damaged one,
    /// since nothing tells where the next would start.
    private func respellCaptures() throws {
        _ = try image.recordAddresses(inSection: Self.captureSection, stride: 1)
        guard let section = image.section(named: Self.captureSection), section.size > 0 else { return }
        let sectionEnd = section.address + section.size
        var position = section.address
        while position < sectionEnd {
            let fields = RecordFields<CaptureDescriptor.Layout>(at: position)
            guard let counts = nameCounts(ofCaptureAt: fields, sectionEnd: sectionEnd) else {
                skippedRecords.append(section: Self.captureSection, address: position, reason: "it is larger than the section has room for, and whatever is behind it cannot be found")
                if let size = Int(exactly: position - section.address) {
                    try image.moveSection(Self.captureSection, to: section.address, size: size)
                }
                return
            }
            var captureType = RecordFields<CaptureTypeRecord.Layout>(at: fields.end)
            for _ in 0 ..< counts.captureTypes {
                try respellName(at: captureType.address(of: \.mangledTypeName), section: Self.captureSection, recordAddress: position, role: "the type of a captured value")
                captureType = RecordFields(at: captureType.end)
            }
            // Its other string is an expression, not a mangled name.
            var metadataSource = RecordFields<MetadataSourceRecord.Layout>(at: captureType.address)
            for _ in 0 ..< counts.metadataSources {
                try respellName(at: metadataSource.address(of: \.mangledTypeName), section: Self.captureSection, recordAddress: position, role: "the type of a metadata source")
                metadataSource = RecordFields(at: metadataSource.end)
            }
            position = metadataSource.address
        }
    }

    /// How many captured types and metadata sources the record says it has, or
    /// `nil` when the section has no room for as many.
    private func nameCounts(ofCaptureAt fields: RecordFields<CaptureDescriptor.Layout>, sectionEnd: UInt64) -> (captureTypes: UInt32, metadataSources: UInt32)? {
        guard fields.end <= sectionEnd,
              let captureTypeCount = try? image.uint32(at: fields.address(of: \.numberOfCaptureTypes)),
              let metadataSourceCount = try? image.uint32(at: fields.address(of: \.numberOfMetadataSources))
        else { return nil }
        let size = UInt64(captureTypeCount) * UInt64(RecordFields<CaptureTypeRecord.Layout>.size) + UInt64(metadataSourceCount) * UInt64(RecordFields<MetadataSourceRecord.Layout>.size)
        return size <= sectionEnd - fields.end ? (captureTypeCount, metadataSourceCount) : nil
    }
}
