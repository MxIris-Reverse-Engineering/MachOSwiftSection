import MachOBase
import MachOSwiftSection

/// Writes the protocols of a Swift 4.2 image in the Swift 5 layout: the
/// listed ones, and any other a record refers to.
final class Swift4_2ProtocolRewriter {
    private let list: Swift4_2DescriptorList
    private let protocols: Swift4_2ProtocolTable
    private let graph: Swift4_2ContextGraph
    private let names: Swift4_2MangledNames
    private let emitter: ContextEmitter
    private let skippedRecords: SkippedRecordList

    /// The record of each requirement that has a dispatch thunk, and the
    /// thunk. Swift 5 names a requirement by a symbol on its record, 4.2 only
    /// by the thunk's.
    private(set) var dispatchThunks: [(requirement: UInt64, dispatchThunk: UInt64)] = []

    init(
        list: Swift4_2DescriptorList,
        protocols: Swift4_2ProtocolTable,
        graph: Swift4_2ContextGraph,
        names: Swift4_2MangledNames,
        emitter: ContextEmitter,
        skippedRecords: SkippedRecordList
    ) {
        self.list = list
        self.protocols = protocols
        self.graph = graph
        self.names = names
        self.emitter = emitter
        self.skippedRecords = skippedRecords
    }

    /// The new records, by the address of the old one.
    var newAddresses: [UInt64: UInt64] {
        protocols.reservedProtocols.mapValues(\.address)
    }

    /// Asks for the classes conforming types have to inherit from.
    func addContexts() {
        for address in list.addresses {
            if case .context(let superclass)? = (try? protocols.swiftProtocol(at: address))?.superclass {
                graph.add(superclass, foundThrough: Swift4_2Protocol.section)
            }
        }
    }

    // MARK: - Emitting

    /// Appends what is missing of the protocols asked for so far, and the
    /// listed protocols nobody asked for. Called once, when everything else
    /// that names a protocol has been written.
    func emitProtocols() throws {
        for address in list.addresses {
            let listedProtocol = skippedRecords.reading(section: Swift4_2Protocol.section, address: address) {
                guard let swiftProtocol = try protocols.swiftProtocol(at: address) else {
                    throw UnreadableRecordError(reason: "it is no Swift protocol")
                }
                return swiftProtocol
            }
            if let listedProtocol {
                _ = try protocols.reservedProtocol(for: listedProtocol)
            }
        }
        // Grows meanwhile: a protocol may refine one that is not listed.
        var completedCount = 0
        while completedCount < protocols.reservedProtocolsInOrder.count {
            try complete(protocols.reservedProtocolsInOrder[completedCount])
            completedCount += 1
        }
    }

    private func complete(_ swiftProtocol: Swift4_2Protocol) throws {
        let requirementAddresses = try emitter.complete(
            protocols.reservedProtocol(for: swiftProtocol),
            signature: signature(of: swiftProtocol),
            requirements: swiftProtocol.requirements.map { requirement in
                ProtocolRequirementSpecification(
                    kind: requirement.kind.currentKind,
                    isInstance: requirement.isInstance,
                    defaultImplementation: requirement.defaultImplementation
                )
            },
            associatedTypeNames: swiftProtocol.associatedTypeNamesAddress
        )
        for (requirement, address) in zip(swiftProtocol.requirements, requirementAddresses) {
            if let dispatchThunk = requirement.dispatchThunk {
                dispatchThunks.append((requirement: address, dispatchThunk: dispatchThunk))
            }
        }
    }

    // MARK: - Signatures

    /// The constraints on `Self`, in the order Swift 5 has them: the class to
    /// inherit from, being a class, the protocols to conform to. No constraint
    /// is written that another implies, which is what Swift 5 does.
    private func signature(of swiftProtocol: Swift4_2Protocol) -> [GenericRequirementSpecification] {
        let selfType = "x"
        var signature: [GenericRequirementSpecification] = []
        if let superclass = swiftProtocol.superclass,
           let nameAddress = readingPart("the class conforming types inherit from", of: swiftProtocol, { try superclassName(superclass) }) {
            signature.append(GenericRequirementSpecification(subject: selfType, constraint: .superclass(nameAddress: nameAddress), hasKeyArgument: false))
        }
        if signature.isEmpty, swiftProtocol.flags.classConstraint == .class,
           !swiftProtocol.inheritedProtocolSlots.contains(where: protocols.isKnownToRequireClass(protocolInSlotAt:)) {
            signature.append(GenericRequirementSpecification(subject: selfType, constraint: .layout(.class), hasKeyArgument: false))
        }
        for slot in swiftProtocol.inheritedProtocolSlots {
            guard let inheritedProtocol = readingPart("one of the protocols it refines", of: swiftProtocol, { try protocols.reference(toProtocolInSlotAt: slot) }) else { continue }
            // Only a Swift protocol has witness tables.
            let hasWitnessTable = if case .swift = inheritedProtocol { true } else { false }
            signature.append(GenericRequirementSpecification(subject: selfType, constraint: .conformance(inheritedProtocol), hasKeyArgument: hasWitnessTable))
        }
        return signature
    }

    private func superclassName(_ superclass: Swift4_2Protocol.Superclass) throws -> UInt64 {
        switch superclass {
        case .context(let context):
            guard graph.contexts[context] != nil else {
                throw UnreadableRecordError(reason: "the class at \(context.hexadecimalDescription) cannot be read")
            }
            return try names.appendReference(to: context, isIndirect: false)
        case .objectiveCClass(let name):
            guard let nameAddress = try emitter.address(ofObjectiveCClassNamed: name) else {
                throw UnreadableRecordError(reason: "the class has the name '\(name)', which has no spelling here")
            }
            return nameAddress
        }
    }

    /// Runs `body`, which reads one part of the protocol's record. What it
    /// throws costs the protocol that part.
    private func readingPart<Part>(_ partDescription: String, of swiftProtocol: Swift4_2Protocol, _ body: () throws -> Part) -> Part? {
        do {
            return try body()
        } catch {
            skippedRecords.append(
                section: Swift4_2Protocol.section,
                address: swiftProtocol.address,
                reason: "the protocol is kept without \(partDescription): \(SkippedRecordList.reason(of: error))"
            )
            return nil
        }
    }
}

extension Swift4_2ProtocolRequirementKind {
    /// Swift 5 put a kind for `read` accessors in the middle and `modify` in
    /// the place of `materializeForSet`, which is what the older accessor was
    /// for: changing a value in place.
    fileprivate var currentKind: ProtocolRequirementKind {
        switch self {
        case .baseProtocol: .baseProtocol
        case .method: .method
        case .initializer: .`init`
        case .getter: .getter
        case .setter: .setter
        case .materializeForSet: .modifyCoroutine
        case .associatedTypeAccessFunction: .associatedTypeAccessFunction
        case .associatedConformanceAccessFunction: .associatedConformanceAccessFunction
        }
    }
}
