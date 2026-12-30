import MachOBase
import MachOSwiftSection

/// Writes the conformances of a Swift 4.2 image in the Swift 5 layout, and
/// then points their witness tables at them.
///
/// The records are appended like all others and not changed in place, though
/// they begin alike: Swift 5 has the witnesses of a resilient protocol behind
/// the conformance, where the old record has no room for them.
final class Swift4_2ConformanceRewriter {
    private let list: Swift4_2DescriptorList
    private let conformances: [Swift4_2Conformance]
    private let graph: Swift4_2ContextGraph
    private let contextRewriter: Swift4_2ContextRewriter
    private let protocols: Swift4_2ProtocolTable
    private let emitter: ContextEmitter
    private let skippedRecords: SkippedRecordList

    /// The new records, by the address of the old one.
    private(set) var newAddresses: [UInt64: UInt64] = [:]
    /// What turned out to be nowhere in the file, the constraints the context
    /// rewriter reads aside: it has that itself.
    private(set) var unrecordedFacts: UnrecordedSwiftFacts = []

    init(
        list: Swift4_2DescriptorList,
        graph: Swift4_2ContextGraph,
        contextRewriter: Swift4_2ContextRewriter,
        protocols: Swift4_2ProtocolTable,
        emitter: ContextEmitter,
        skippedRecords: SkippedRecordList
    ) {
        self.list = list
        self.graph = graph
        self.contextRewriter = contextRewriter
        self.protocols = protocols
        self.emitter = emitter
        self.skippedRecords = skippedRecords
        conformances = list.addresses.compactMap { address in
            skippedRecords.reading(section: Swift4_2Conformance.section, address: address) {
                try Swift4_2Conformance(at: address, in: emitter.image)
            }
        }
    }

    /// Asks for the contexts the conformances name.
    func addContexts() {
        for conformance in conformances {
            if case .context(let conformingType) = conformance.conformingType {
                graph.add(conformingType, foundThrough: Swift4_2Conformance.section)
            }
            if case .context(let module)? = conformance.retroactiveContext {
                graph.add(module, foundThrough: Swift4_2Conformance.section)
            }
            graph.addContexts(namedInRequirementsAt: conformance.conditionalRequirementAddresses, foundThrough: Swift4_2Conformance.section)
        }
    }

    // MARK: - Emitting

    /// Appends the new records. The contexts have theirs already.
    func emitConformances() throws {
        for conformance in conformances {
            let conformanceSpecification = skippedRecords.reading(section: Swift4_2Conformance.section, address: conformance.address) {
                try specification(of: conformance)
            }
            guard let conformanceSpecification else { continue }
            newAddresses[conformance.address] = try emitter.conformance(conformanceSpecification)
            if let problem = conformance.witnesses.problem {
                skippedRecords.append(section: Swift4_2Conformance.section, address: conformance.address, reason: problem)
                unrecordedFacts.insert(.conformanceWitnesses)
            }
        }
        if !newAddresses.isEmpty, !emitter.image.hasReflectionMetadata(sectionPrefix: "__swift4_") {
            unrecordedFacts.insert(.associatedTypeWitnesses)
        }
    }

    private func specification(of conformance: Swift4_2Conformance) throws -> ConformanceSpecification {
        let conformingType: ConformanceSpecification.ConformingType
        let parameterMangling: GenericParameterMangling
        switch conformance.conformingType {
        case .context(let address):
            guard let context = graph.contexts[address], context.typeDescriptor != nil else {
                throw UnreadableRecordError(reason: "the conforming type at \(address.hexadecimalDescription) cannot be read")
            }
            conformingType = try .context(.direct(newAddress(ofContextAt: address)))
            parameterMangling = graph.parameterMangling(for: context)
        case .externalSlot(let slot, let symbolName):
            conformingType = .context(.indirect(throughSlotAt: slot))
            parameterMangling = Swift4_2ContextGraph.parameterMangling(forTypeWithDescriptorSymbol: symbolName)
        case .objectiveCClassName(let name):
            conformingType = .objectiveCClassName(name)
            parameterMangling = GenericParameterMangling(cumulativeParameterCounts: [] as [Int])
        case .objectiveCClass(let slot):
            conformingType = .objectiveCClass(slot: slot)
            parameterMangling = GenericParameterMangling(cumulativeParameterCounts: [] as [Int])
        }

        let retroactiveContext = try conformance.retroactiveContext.flatMap { try reference(to: $0) }
        guard case .swift(let protocolReference) = try protocols.reference(at: conformance.protocolReferenceAddress) else {
            throw UnreadableRecordError(reason: "it is a conformance to an Objective-C protocol, which has none")
        }
        return ConformanceSpecification(
            protocolReference: protocolReference,
            conformingType: conformingType,
            witnessTable: conformance.witnesses.table,
            isSynthesizedNonUnique: conformance.isSynthesizedNonUnique,
            retroactiveContext: retroactiveContext,
            conditionalRequirements: contextRewriter.requirements(
                at: conformance.conditionalRequirementAddresses,
                section: Swift4_2Conformance.section,
                parameterMangling: parameterMangling
            ),
            resilientWitnesses: conformance.witnesses.resilientWitnesses.map { resilientWitness in
                ConformanceSpecification.ResilientWitness(
                    // The slot names the requirement by its dispatch thunk;
                    // Swift 5 has the symbol of its record there.
                    requirement: resilientWitness.dispatchThunkSlot.map { .indirect(throughSlotAt: $0) },
                    implementation: resilientWitness.implementation
                )
            }
        )
    }

    private func reference(to context: Swift4_2Context.Parent) throws -> EmittedReference? {
        switch context {
        case .none: return nil
        case .context(let address): return try .direct(newAddress(ofContextAt: address))
        case .externalSlot(let slot): return .indirect(throughSlotAt: slot)
        }
    }

    private func newAddress(ofContextAt address: UInt64) throws -> UInt64 {
        guard let newAddress = contextRewriter.newAddresses[address] else {
            throw UnreadableRecordError(reason: "the context at \(address.hexadecimalDescription) it names cannot be read")
        }
        return newAddress
    }

    // MARK: - Moving references

    /// Points the list at the new records, and the witness tables, which each
    /// begin with the address of the conformance they are for.
    func moveReferences() throws {
        try list.write(newAddresses: newAddresses)
        let image = emitter.image
        for conformance in conformances {
            guard let newAddress = newAddresses[conformance.address], let witnessTable = conformance.witnesses.table,
                  (try? image.pointerSlot(at: witnessTable)) == .address(conformance.address)
            else { continue }
            try image.setUInt64(newAddress, at: witnessTable)
        }
    }
}
