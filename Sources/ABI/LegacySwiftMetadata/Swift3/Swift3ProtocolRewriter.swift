import MachOBase
import MachOSwiftSection

/// Writes the protocols, the conformances and the associated types of a Swift
/// 3.0 to 4.0 image in the Swift 5 layout.
///
/// Protocols come out without requirements, which no file of the time records
/// (`UnrecordedSwiftFacts.protocolRequirements`), and conformances without
/// constraints: there were no conditional ones.
final class Swift3ProtocolRewriter {
    /// What a new conformance refers to, for telling two of them apart.
    private enum Referent: Hashable {
        /// The new record of a type or a protocol of the image.
        case record(UInt64)
        /// The symbol of what another image has.
        case symbol(String)
        case className(String)
    }

    private struct ConformanceKey: Hashable {
        let conformingType: Referent
        let swiftProtocol: Referent
    }

    private static let protocolSection = "__swift5_protos"
    private static let conformanceSection = "__swift5_proto"

    private let image: LegacyImage
    private let conformanceRecords: [Swift3ConformanceRecord]
    private let contextRewriter: Swift3ContextRewriter
    private let mangling: Swift3Mangling
    private let emitter: ContextEmitter
    private let skippedRecords: SkippedRecordList
    private let protocols: Swift3ProtocolTable
    private let conformanceWitnesses: Swift3ConformanceWitnesses

    /// Set by ``emitRecords()``.
    private var associatedTypeRecords: Swift3AssociatedTypeRecords?
    /// The new conformances, in the order of the old list.
    private var conformanceAddresses: [UInt64] = []

    /// The new records of protocols, conformances and associated types, by the
    /// address of the old one.
    private(set) var newAddresses: [UInt64: UInt64] = [:]
    /// What turned out to be nowhere in the file.
    private(set) var unrecordedFacts: UnrecordedSwiftFacts = []

    /// Reads what it is to write; nothing has been written yet. `symbolTable`
    /// still has the symbols where the file has them.
    init(
        conformanceRecords: [Swift3ConformanceRecord],
        graph: Swift3TypeGraph,
        contextRewriter: Swift3ContextRewriter,
        symbolTable: SymbolTableRewriter,
        mangling: Swift3Mangling,
        emitter: ContextEmitter,
        skippedRecords: SkippedRecordList
    ) {
        image = emitter.image
        self.conformanceRecords = conformanceRecords
        self.contextRewriter = contextRewriter
        self.mangling = mangling
        self.emitter = emitter
        self.skippedRecords = skippedRecords
        // Those of 4.0 begin with it as well.
        let swiftSymbols = symbolTable.definedSymbols(withPrefix: "__T")
        protocols = Swift3ProtocolTable(
            conformanceRecords: conformanceRecords,
            swiftSymbols: swiftSymbols,
            graph: graph,
            image: emitter.image,
            mangling: mangling,
            skippedRecords: skippedRecords
        )
        conformanceWitnesses = Swift3ConformanceWitnesses(
            conformanceRecords: conformanceRecords,
            swiftSymbols: swiftSymbols,
            symbolTable: symbolTable,
            image: emitter.image
        )
    }

    // MARK: - Emitting

    /// Appends the new records. The types have theirs already.
    func emitRecords() throws {
        // They refer to no other record, but by name.
        let associatedTypeRecords = try Swift3AssociatedTypeRecords(image: image, mangling: mangling, skippedRecords: skippedRecords)
        self.associatedTypeRecords = associatedTypeRecords
        try emitProtocols()
        try emitConformances()
        try newAddresses.merge(associatedTypeRecords.emit(using: emitter)) { first, _ in first }
        if !conformanceAddresses.isEmpty, !associatedTypeRecords.isComplete {
            unrecordedFacts.insert(.associatedTypeWitnesses)
        }
    }

    private func emitProtocols() throws {
        // Any of them may refer to any other, so all have an address first.
        var reservedProtocols: [ReservedProtocol] = []
        for entry in protocols.entries {
            let swiftProtocol = entry.swiftProtocol
            let reservedProtocol = try emitter.reserveProtocol(ProtocolSpecification(
                name: swiftProtocol.declaration.name,
                parent: contextRewriter.emitParent(of: swiftProtocol.declaration, in: entry.surroundings),
                isClassConstrained: swiftProtocol.isClassConstrained,
                isResilient: swiftProtocol.isResilient,
                isErrorProtocol: swiftProtocol.isErrorProtocol,
                signatureRequirementCapacity: swiftProtocol.inheritedProtocolSlots.count + 1,
                requirementCount: 0
            ))
            newAddresses[swiftProtocol.address] = reservedProtocol.address
            reservedProtocols.append(reservedProtocol)
        }
        for (address, addressOfFirst) in protocols.duplicates {
            newAddresses[address] = newAddresses[addressOfFirst]
        }
        for (entry, reservedProtocol) in zip(protocols.entries, reservedProtocols) {
            _ = try emitter.complete(reservedProtocol, signature: signature(of: entry), requirements: [], associatedTypeNames: nil)
        }
    }

    /// The constraints on `Self`, in the order Swift 5 has them: being a class,
    /// where no protocol it refines implies that, and those protocols.
    private func signature(of entry: Swift3ProtocolTable.Entry) -> [GenericRequirementSpecification] {
        let selfType = "x"
        let swiftProtocol = entry.swiftProtocol
        var signature: [GenericRequirementSpecification] = []
        if swiftProtocol.isClassConstrained, !swiftProtocol.inheritedProtocolSlots.contains(where: isKnownToRequireClass) {
            signature.append(GenericRequirementSpecification(subject: selfType, constraint: .layout(.class), hasKeyArgument: false))
        }
        for slot in swiftProtocol.inheritedProtocolSlots {
            do {
                let inheritedProtocol = try reference(to: Swift3ProtocolReference(inSlotAt: slot, in: image))
                // Only a Swift protocol has witness tables.
                let hasWitnessTable = if case .swift = inheritedProtocol { true } else { false }
                signature.append(GenericRequirementSpecification(subject: selfType, constraint: .conformance(inheritedProtocol), hasKeyArgument: hasWitnessTable))
            } catch {
                skippedRecords.append(
                    section: entry.section,
                    address: swiftProtocol.address,
                    reason: "the protocol is kept without one of the protocols it refines: \(SkippedRecordList.reason(of: error))"
                )
            }
        }
        return signature
    }

    /// Whether the protocol in the slot admits classes only, as far as this
    /// image tells: an Objective-C protocol, or one of its own that says so.
    private func isKnownToRequireClass(protocolInSlotAt slot: UInt64) -> Bool {
        do {
            switch try Swift3ProtocolReference(inSlotAt: slot, in: image) {
            case .external(let symbolName, _):
                return Swift3ProtocolReference.isObjectiveCProtocol(symbolName: symbolName)
            case .record(let address, _):
                return try protocols.swiftProtocol(at: address)?.isClassConstrained ?? true
            }
        } catch {
            return false
        }
    }

    private func reference(to protocolReference: Swift3ProtocolReference) throws -> ProtocolReference {
        switch protocolReference {
        case .external(let symbolName, let slot):
            return Swift3ProtocolReference.isObjectiveCProtocol(symbolName: symbolName)
                ? .objectiveC(.indirect(throughSlotAt: slot))
                : .swift(.indirect(throughSlotAt: slot))
        case .record(let address, let slot):
            guard try protocols.swiftProtocol(at: address) != nil else {
                return .objectiveC(slot.map(EmittedReference.indirect(throughSlotAt:)) ?? .direct(address))
            }
            guard let newAddress = newAddresses[address] else { throw image.outOfBounds(address) }
            return .swift(.direct(newAddress))
        }
    }

    // MARK: - Conformances

    /// A type and a protocol have one conformance, however often the list has
    /// it.
    private func emitConformances() throws {
        var knownConformances: [ConformanceKey: UInt64] = [:]
        for conformanceRecord in conformanceRecords {
            let witnesses = conformanceWitnesses.witnesses(of: conformanceRecord)
            let readConformance = skippedRecords.reading(section: Swift3ConformanceRecord.section, address: conformanceRecord.address) {
                try specification(of: conformanceRecord, witnesses: witnesses)
            }
            guard let (key, conformanceSpecification) = readConformance else { continue }
            if let knownConformance = knownConformances[key] {
                newAddresses[conformanceRecord.address] = knownConformance
                continue
            }
            let newAddress = try emitter.conformance(conformanceSpecification)
            knownConformances[key] = newAddress
            newAddresses[conformanceRecord.address] = newAddress
            conformanceAddresses.append(newAddress)
            if let problem = witnesses.problem {
                skippedRecords.append(section: Swift3ConformanceRecord.section, address: conformanceRecord.address, reason: problem)
            }
            if witnesses.problem != nil || witnesses.isUnnamed {
                unrecordedFacts.insert(.conformanceWitnesses)
            }
        }
    }

    private func specification(of conformanceRecord: Swift3ConformanceRecord, witnesses: Swift3ConformanceWitnesses.Witnesses) throws -> (key: ConformanceKey, specification: ConformanceSpecification) {
        let (typeReference, typeReferent) = try conformingType(of: conformanceRecord)
        let protocolReference = try conformanceRecord.protocolReference(in: image)
        guard case .swift(let swiftProtocol) = try reference(to: protocolReference) else {
            throw UnreadableRecordError(reason: "it is a conformance to an Objective-C protocol, which has none")
        }
        let protocolReferent: Referent = switch protocolReference {
        case .external(let symbolName, _): .symbol(symbolName)
        case .record: .record(swiftProtocol.target)
        }
        return (
            ConformanceKey(conformingType: typeReferent, swiftProtocol: protocolReferent),
            ConformanceSpecification(
                protocolReference: swiftProtocol,
                conformingType: typeReference,
                witnessTable: witnesses.table,
                // Which requirement each is for, the function's symbol says.
                resilientWitnesses: witnesses.implementations.map { ConformanceSpecification.ResilientWitness(requirement: nil, implementation: $0) }
            )
        )
    }

    private func conformingType(of conformanceRecord: Swift3ConformanceRecord) throws -> (ConformanceSpecification.ConformingType, Referent) {
        guard let typeReference = conformanceRecord.conformingType else {
            throw UnreadableRecordError(reason: "it does not say which type conforms")
        }
        switch typeReference {
        case .external(.classObject, let symbolName, let slot):
            return (.objectiveCClass(slot: slot), .symbol(symbolName))
        case .external(.descriptor, let symbolName, let slot), .external(.metadata, let symbolName, let slot):
            // Swift 5 has a descriptor in every such slot, and here it can be
            // the type's metadata. A reader goes by the name of the symbol,
            // which has the type either way.
            return (.context(.indirect(throughSlotAt: slot)), .symbol(symbolName))
        case .descriptor, .metadata, .classObject:
            break
        }
        // The metadata refers to the old descriptors as yet.
        if let descriptorAddress = try typeReference.descriptorAddress(in: image) {
            guard let newAddress = contextRewriter.newAddresses[descriptorAddress] else {
                throw UnreadableRecordError(reason: "the conforming type at \(descriptorAddress.hexadecimalDescription) cannot be read")
            }
            return (.context(.direct(newAddress)), .record(newAddress))
        }
        switch try typeReference.importedClass(in: image, mangling: mangling) {
        case .objectiveC(let name):
            return try (.objectiveCClassName(emitter.address(ofString: name)), .className(name))
        case .coreFoundation(let declaration, let swiftName):
            let newAddress = try contextRewriter.emitCoreFoundationClass(declaration, swiftName: swiftName)
            return (.context(.direct(newAddress)), .record(newAddress))
        }
    }

    // MARK: - Moving references

    /// Places the lists. No old record refers to one of these, and unlike in
    /// Swift 5 the witness tables do not either.
    func moveReferences() throws {
        try associatedTypeRecords?.placeSection(newAddresses: newAddresses, in: image)
        try placeConformanceList()
        try placeProtocolList()
    }

    private func placeConformanceList() throws {
        guard let oldList = image.section(named: Swift3ConformanceRecord.section) else { return }
        // Under its old name, what is listed would be read again.
        let listAddress = try conformanceAddresses.isEmpty ? oldList.address : appendList(of: conformanceAddresses)
        try image.placeSection(Self.conformanceSection, insteadOf: Swift3ConformanceRecord.section, at: listAddress, size: conformanceAddresses.count * Self.listEntrySize)
    }

    /// There is no old list to take the place of, so it takes the header of a
    /// section nobody misses. The type list and the field descriptors may have
    /// taken theirs before. A file without one more keeps its protocols, which
    /// their conformances still lead to, but in no list; each is reported.
    private func placeProtocolList() throws {
        guard !protocols.entries.isEmpty else { return }
        let listAddress = try appendList(of: protocols.entries.compactMap { newAddresses[$0.swiftProtocol.address] })
        do {
            try image.placeSection(Self.protocolSection, insteadOf: Self.protocolSection, at: listAddress, size: protocols.entries.count * Self.listEntrySize)
        } catch let error as LegacyImageError where error.problem == .invalidSection {
            for entry in protocols.entries {
                skippedRecords.append(
                    section: entry.section,
                    address: entry.swiftProtocol.address,
                    reason: "the protocol is in no list: the file has no section header to spare for one"
                )
            }
        }
    }

    private static let listEntrySize = MemoryLayout<Int32>.size

    /// Appends a list of relative references to the records.
    private func appendList(of addresses: [UInt64]) throws -> UInt64 {
        // Readers of either list take the low bits for flags.
        let flagMask: UInt32 = 0b11
        let listAddress = try image.allocate(addresses.count * Self.listEntrySize)
        for (index, address) in addresses.enumerated() {
            try image.setRelativeReference(at: listAddress + UInt64(index * Self.listEntrySize), to: address, flagMask: flagMask)
        }
        return listAddress
    }
}
