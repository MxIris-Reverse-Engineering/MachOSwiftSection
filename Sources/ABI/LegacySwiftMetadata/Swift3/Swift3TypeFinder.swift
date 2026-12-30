import MachOBase

/// Finds the type descriptors of an image, of which there is no list.
///
/// `__swift2_types` has the types without any conformance, the conformances
/// have most others, and the class list has the classes that are neither. What
/// is left, a type that conforms to nothing and that the compiler did not
/// list, has its symbol alone.
struct Swift3TypeFinder {
    struct Descriptor {
        let address: UInt64
        /// The section or table that led to it first.
        let section: String
    }

    static let typeSection = "__swift2_types"
    static let classSection = "__objc_classlist"
    static let symbolTable = "LC_SYMTAB"

    /// Each once, in the order they were found.
    private(set) var descriptors: [Descriptor] = []
    /// The metadata found on the way, each once.
    private(set) var metadata: [Swift3TypeMetadata] = []

    private var knownDescriptors: Set<UInt64> = []
    private var knownMetadata: Set<UInt64> = []

    init(image: LegacyImage, conformanceRecords: [Swift3ConformanceRecord], symbolTable: SymbolTableRewriter, skippedRecords: SkippedRecordList) throws {
        for address in try image.recordAddresses(inSection: Self.typeSection, stride: RecordFields<Swift3Layout.TypeMetadataRecord>.size) {
            let fields = RecordFields<Swift3Layout.TypeMetadataRecord>(at: address)
            _ = skippedRecords.reading(section: Self.typeSection, address: address) {
                try add(Swift3TypeReference(
                    at: fields.address(of: \.type),
                    flags: Swift3TypeReferenceFlags(rawValue: image.uint32(at: fields.address(of: \.flags))),
                    in: image
                ), foundThrough: Self.typeSection, in: image)
            }
        }
        for conformanceRecord in conformanceRecords {
            _ = skippedRecords.reading(section: Swift3ConformanceRecord.section, address: conformanceRecord.address) {
                try add(conformanceRecord.conformingType, foundThrough: Swift3ConformanceRecord.section, in: image)
            }
        }
        for classMetadata in try image.swiftClassMetadata() {
            _ = skippedRecords.reading(section: Self.classSection, address: classMetadata.address) {
                try add(.classObject(classMetadata.address), foundThrough: Self.classSection, in: image)
            }
        }
        // 3.x has the operator in front of the type, 4.0 at the end.
        let symbols = symbolTable.definedSymbols(withPrefix: "__TMn") + symbolTable.definedSymbols(withPrefix: "__T0").filter { $0.name.hasSuffix("Mn") }
        for symbol in symbols {
            add(symbol.address, foundThrough: Self.symbolTable)
        }
    }

    private mutating func add(_ reference: Swift3TypeReference?, foundThrough section: String, in image: LegacyImage) throws {
        guard let reference else { return }
        if let metadata = try reference.metadata(in: image) {
            if knownMetadata.insert(metadata.address).inserted {
                self.metadata.append(metadata)
            }
            add(metadata.descriptorAddress, foundThrough: section)
        } else if case .descriptor(let address) = reference {
            add(address, foundThrough: section)
        }
    }

    private mutating func add(_ address: UInt64, foundThrough section: String) {
        guard knownDescriptors.insert(address).inserted else { return }
        descriptors.append(Descriptor(address: address, section: section))
    }
}
