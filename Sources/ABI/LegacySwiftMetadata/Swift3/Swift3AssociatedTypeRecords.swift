@_spi(Internals) import Demangling
import MachOBase
import MachOSwiftSection

/// The records of `__swift3_assocty`: the types a conformance has for the
/// associated types of its protocol. None in a file compiled without metadata
/// for reflection, as all of the system's are that Swift 3 built. Those of
/// Swift 3 that are a class's superclass are left to
/// ``Swift3SuperclassRecords``.
///
/// They have the layout Swift 5 kept, but not its spelling of the names, so
/// they are written anew. And where Swift 5 has the whole mangled name of the
/// protocol, these have the type of a value conforming to it.
struct Swift3AssociatedTypeRecords {
    struct Record {
        struct AssociatedType {
            /// Where its name is.
            let name: UInt64
            let typeName: String
        }

        let address: UInt64
        let conformingTypeName: String
        let protocolName: String
        let associatedTypes: [AssociatedType]
    }

    /// Where the records of the section are. They tell their own sizes, so
    /// behind a damaged one nothing can be found.
    struct Placement {
        private(set) var records: [(address: UInt64, end: UInt64)] = []
        /// That of the first record that is not all in the section.
        private(set) var damagedAddress: UInt64?

        init(in image: LegacyImage) throws {
            _ = try image.recordAddresses(inSection: Swift3AssociatedTypeRecords.section, stride: 1)
            guard let section = image.section(named: Swift3AssociatedTypeRecords.section), section.size > 0 else { return }
            let sectionEnd = section.address + section.size
            var position = section.address
            while position < sectionEnd {
                guard let end = Swift3AssociatedTypeRecords.end(of: RecordFields(at: position), sectionEnd: sectionEnd, in: image) else {
                    damagedAddress = position
                    return
                }
                records.append((address: position, end: end))
                position = end
            }
        }
    }

    static let section = "__swift3_assocty"
    private static let newSection = "__swift5_assocty"

    /// In the order of the section, with every name as Swift 5 has it.
    private(set) var records: [Record] = []
    /// Whether these are all there are, as far as the file tells: it has what
    /// the compiler writes for reflection, and every record could be read.
    private(set) var isComplete: Bool

    /// Reads the section.
    init(image: LegacyImage, mangling: Swift3Mangling, skippedRecords: SkippedRecordList) throws {
        isComplete = image.hasReflectionMetadata(sectionPrefix: "__swift3_")
        let placement = try Placement(in: image)

        // The records share their names.
        var typeSpellings: [UInt64: Result<String, any Error>] = [:]
        func spelledType(at address: UInt64) throws -> String {
            let spelling = typeSpellings[address] ?? Result { try mangling.currentMangledType(for: image.string(at: address)) }
            typeSpellings[address] = spelling
            return try spelling.get()
        }
        var protocolSpellings: [UInt64: Result<String, any Error>] = [:]
        func spelledProtocol(at address: UInt64) throws -> String {
            let spelling = protocolSpellings[address] ?? Result { try Self.protocolName(mangledAs: image.string(at: address), mangling: mangling) }
            protocolSpellings[address] = spelling
            return try spelling.get()
        }

        for (address, end) in placement.records {
            if mangling.grammar == .swift3, Swift3SuperclassRecords.isSuperclassRecord(at: address, in: image) {
                continue
            }
            let fields = RecordFields<AssociatedTypeDescriptor.Layout>(at: address)
            let record = skippedRecords.reading(section: Self.section, address: address) {
                let conformingTypeName = try spelledType(at: Self.target(of: fields.address(of: \.conformingTypeName), role: "the conforming type", in: image))
                let protocolName = try spelledProtocol(at: Self.target(of: fields.address(of: \.protocolTypeName), role: "the protocol", in: image))
                var associatedTypes: [Record.AssociatedType] = []
                for associatedTypeAddress in stride(from: fields.end, to: end, by: RecordFields<AssociatedTypeRecord.Layout>.size) {
                    let associatedTypeFields = RecordFields<AssociatedTypeRecord.Layout>(at: associatedTypeAddress)
                    // One of them costs no other.
                    let associatedType = skippedRecords.reading(section: Self.section, address: associatedTypeAddress) {
                        let name = try Self.target(of: associatedTypeFields.address(of: \.name), role: "the associated type", in: image)
                        guard try !image.nullTerminatedBytes(at: name).isEmpty else {
                            throw UnreadableRecordError(reason: "it has an associated type without a name")
                        }
                        return try Record.AssociatedType(
                            name: name,
                            typeName: spelledType(at: Self.target(of: associatedTypeFields.address(of: \.substitutedTypeName), role: "the type standing for the associated one", in: image))
                        )
                    }
                    if let associatedType {
                        associatedTypes.append(associatedType)
                    } else {
                        isComplete = false
                    }
                }
                return Record(address: address, conformingTypeName: conformingTypeName, protocolName: protocolName, associatedTypes: associatedTypes)
            }
            if let record {
                records.append(record)
            } else {
                isComplete = false
            }
        }
        if let damagedAddress = placement.damagedAddress {
            skippedRecords.append(section: Self.section, address: damagedAddress, reason: "it is larger than the section has room for, and whatever is behind it cannot be found")
            isComplete = false
        }
    }

    /// Where the next record starts, or `nil` for a record that is not all in
    /// the section.
    private static func end(of fields: RecordFields<AssociatedTypeDescriptor.Layout>, sectionEnd: UInt64, in image: LegacyImage) -> UInt64? {
        let recordSize = RecordFields<AssociatedTypeRecord.Layout>.size
        guard fields.end <= sectionEnd,
              let associatedTypeCount = try? image.uint32(at: fields.address(of: \.numAssociatedTypes)),
              let recordedSize = try? image.uint32(at: fields.address(of: \.associatedTypeRecordSize)),
              associatedTypeCount == 0 || Int(recordedSize) == recordSize
        else { return nil }
        let size = UInt64(associatedTypeCount) * UInt64(recordSize)
        guard size <= sectionEnd - fields.end else { return nil }
        return fields.end + size
    }

    private static func target(of address: UInt64, role: String, in image: LegacyImage) throws -> UInt64 {
        guard let target = try image.relativeTarget(at: address) else {
            throw UnreadableRecordError(reason: "it does not name \(role)")
        }
        return target
    }

    /// `$s7Drawing9ContainerP` for `7Drawing9Container_p`.
    private static func protocolName(mangledAs mangledType: String, mangling: Swift3Mangling) throws -> String {
        guard let protocolNode = try Swift3Protocol.protocolNode(in: mangling.typeNode(mangledAs: mangledType)),
              let protocolName = Swift3Mangling.mangledName(ofDeclaration: protocolNode)
        else {
            throw UnreadableRecordError(reason: "'\(mangledType)' is not the name of a protocol, or has no spelling in Swift 5")
        }
        return protocolName
    }

    // MARK: - Writing

    /// Appends the records anew and returns where each went, by the address of
    /// the old one.
    func emit(using emitter: ContextEmitter) throws -> [UInt64: UInt64] {
        var newAddresses: [UInt64: UInt64] = [:]
        guard !records.isEmpty else { return newAddresses }
        let image = emitter.image
        // One behind the other, as the section has them.
        var address = try image.allocate(size)
        for record in records {
            newAddresses[record.address] = address
            let fields = RecordFields<AssociatedTypeDescriptor.Layout>(at: address)
            try image.setRelativeReference(at: fields.address(of: \.conformingTypeName), to: emitter.address(ofString: record.conformingTypeName))
            try image.setRelativeReference(at: fields.address(of: \.protocolTypeName), to: emitter.address(ofString: record.protocolName))
            try image.setUInt32(UInt32(record.associatedTypes.count), at: fields.address(of: \.numAssociatedTypes))
            try image.setUInt32(UInt32(RecordFields<AssociatedTypeRecord.Layout>.size), at: fields.address(of: \.associatedTypeRecordSize))
            address = fields.end
            for associatedType in record.associatedTypes {
                let associatedTypeFields = RecordFields<AssociatedTypeRecord.Layout>(at: address)
                try image.setRelativeReference(at: associatedTypeFields.address(of: \.name), to: associatedType.name)
                try image.setRelativeReference(at: associatedTypeFields.address(of: \.substitutedTypeName), to: emitter.address(ofString: associatedType.typeName))
                address = associatedTypeFields.end
            }
        }
        return newAddresses
    }

    /// Makes the section the one of the new records, if the file has it.
    func placeSection(newAddresses: [UInt64: UInt64], in image: LegacyImage) throws {
        guard let oldSection = image.section(named: Self.section) else { return }
        let address = records.first.flatMap { newAddresses[$0.address] }
        try image.placeSection(Self.newSection, insteadOf: Self.section, at: address ?? oldSection.address, size: address == nil ? 0 : size)
    }

    private var size: Int {
        records.reduce(0) { size, record in
            size + RecordFields<AssociatedTypeDescriptor.Layout>.size + record.associatedTypes.count * RecordFields<AssociatedTypeRecord.Layout>.size
        }
    }
}
