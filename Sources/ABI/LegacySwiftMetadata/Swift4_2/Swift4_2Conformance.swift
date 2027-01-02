import MachOBase
import MachOKit
import MachOSwiftSection

/// A protocol conformance descriptor of a Swift 4.2 image, checked and with
/// every reference but the one to the protocol resolved to an address of the
/// old file.
struct Swift4_2Conformance {
    enum ConformingType {
        /// The descriptor of a type of this image, reached directly or through
        /// a slot.
        case context(UInt64)
        /// The slot of another image's type descriptor.
        case externalSlot(UInt64, symbolName: String)
        /// The name of an Objective-C class.
        case objectiveCClassName(UInt64)
        /// The slot with the address of an Objective-C class.
        case objectiveCClass(slot: UInt64)
    }

    struct ResilientWitness {
        /// The slot of the requirement's dispatch thunk, which is another
        /// image's; `nil` when dyld does not fill it with one.
        let dispatchThunkSlot: UInt64?
        /// `nil` for one the optimizer removed.
        let implementation: UInt64?
    }

    /// The members implementing the conformance, as far as the file says.
    struct Witnesses {
        var table: UInt64?
        /// The witnesses of another image's resilient protocol, whose
        /// requirements the table has no places for.
        var resilientWitnesses: [ResilientWitness] = []
        /// Why some of them, or all, are missing.
        var problem: String?
    }

    static let section = "__swift4_proto"

    let address: UInt64
    /// Where the reference to the protocol is.
    let protocolReferenceAddress: UInt64
    let conformingType: ConformingType
    let witnesses: Witnesses
    let isSynthesizedNonUnique: Bool
    /// The module of a conformance declared neither with the type nor with the
    /// protocol; `nil` for any other.
    let retroactiveContext: Swift4_2Context.Parent?
    let conditionalRequirementAddresses: [UInt64]

    /// Reads the record at `address`. Throws when it is not all there or says
    /// something no 4.2 record does; what it refers to is not looked at,
    /// except for the witnesses, whose absence does not make it unreadable.
    init(at address: UInt64, in image: LegacyImage) throws {
        let descriptor: Swift4_2ProtocolConformanceDescriptor = try image.record(at: address)
        self.address = address
        protocolReferenceAddress = descriptor.address(of: \.protocolDescriptor)
        conformingType = try descriptor.conformingType(in: image.context)
        isSynthesizedNonUnique = descriptor.flags.isSynthesizedNonUnique
        retroactiveContext = try descriptor.retroactiveContext(in: image.context)
        conditionalRequirementAddresses = try descriptor.conditionalRequirementAddresses(in: image.context)
        witnesses = Self.witnesses(of: descriptor, in: image)
    }
}

// MARK: - Witnesses

extension Swift4_2Conformance {
    private static func witnesses(of descriptor: Swift4_2ProtocolConformanceDescriptor, in image: LegacyImage) -> Witnesses {
        let kind = descriptor.flags.witnessTableReferenceKind
        var witnesses = Witnesses()
        do {
            guard let target = try descriptor.witnessTableOrAccessFunctionAddress(in: image.context) else {
                throw UnreadableRecordError(reason: "it does not refer to one")
            }
            switch kind {
            case 0:
                try checkWitnessTable(at: target, in: image)
                witnesses.table = target
            case 1, 2:
                guard let accessor = try Swift4_2WitnessTableAccessor(functionAt: target, in: image) else {
                    throw UnreadableRecordError(reason: "the function at \(target.hexadecimalDescription) returning it is not written in a known way")
                }
                try checkWitnessTable(at: accessor.witnessTable, in: image)
                // A table starts with the address of the conformance it is
                // for, which shows whether the function was understood.
                guard try image.pointerSlot(at: accessor.witnessTable) == .address(descriptor.address) else {
                    throw UnreadableRecordError(reason: "what the function at \(target.hexadecimalDescription) returns is not the witness table of this conformance")
                }
                witnesses.table = accessor.witnessTable
                if let genericWitnessTable = accessor.genericWitnessTable {
                    witnesses.resilientWitnesses = try resilientWitnesses(of: genericWitnessTable, in: image)
                }
            default:
                throw UnreadableRecordError(reason: "it refers to one in a way Swift 4.2 does not have, \(kind)")
            }
        } catch {
            let missingPart = witnesses.table == nil ? "its witness table" : "its witnesses of another image's protocol"
            witnesses.problem = "the conformance is kept without \(missingPart): \(SkippedRecordList.reason(of: error))"
        }
        return witnesses
    }

    /// Readers take at least the first pointer of it.
    private static func checkWitnessTable(at address: UInt64, in image: LegacyImage) throws {
        guard address.isMultiple(of: UInt64(MemoryLayout<UInt64>.size)) else {
            throw UnreadableRecordError(reason: "it would be at \(address.hexadecimalDescription), which is not aligned")
        }
        _ = try image.uint64(at: address)
    }

    private static func resilientWitnesses(of genericWitnessTable: Swift4_2GenericWitnessTable, in image: LegacyImage) throws -> [ResilientWitness] {
        try genericWitnessTable.resilientWitnesses(in: image.context).map { witness in
            try ResilientWitness(
                dispatchThunkSlot: witness.dispatchThunkSlot(in: image.context),
                implementation: witness.implementationAddress(in: image.context)
            )
        }
    }
}
