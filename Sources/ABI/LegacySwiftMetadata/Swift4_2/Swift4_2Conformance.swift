import MachOBase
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
        let fields = RecordFields<Swift4_2Layout.ProtocolConformanceDescriptor>(at: address)
        let flags = Swift4_2ConformanceFlags(rawValue: try image.uint32(at: fields.address(of: \.flags)))
        self.address = address
        protocolReferenceAddress = fields.address(of: \.protocolDescriptor)
        conformingType = try Self.conformingType(at: fields.address(of: \.conformingType), kind: flags.typeReferenceKind, in: image)
        isSynthesizedNonUnique = flags.isSynthesizedNonUnique

        var trailingAddress = fields.end
        if flags.isRetroactive {
            let moduleReference: RelativeIndirectableRawPointer = try image.context.readElement(at: Int(trailingAddress))
            let context = try Swift4_2Context.parent(referredToBy: moduleReference, at: trailingAddress, in: image)
            if case .none = context {
                throw UnreadableRecordError(reason: "it does not say which module declares it")
            }
            retroactiveContext = context
            trailingAddress += UInt64(MemoryLayout<Int32>.size)
        } else {
            retroactiveContext = nil
        }
        conditionalRequirementAddresses = try Array(image.recordAddresses(
            at: trailingAddress,
            count: Int(flags.conditionalRequirementCount),
            stride: Swift4_2GenericRequirementDescriptor.layoutSize
        ))
        witnesses = Self.witnesses(at: fields.address(of: \.witnessTableOrAccessFunction), kind: flags.witnessTableReferenceKind, conformanceAddress: address, in: image)
    }

    private static func conformingType(at address: UInt64, kind: UInt8, in image: LegacyImage) throws -> ConformingType {
        guard let target = try image.relativeTarget(at: address) else {
            throw UnreadableRecordError(reason: "it does not say which type conforms")
        }
        switch TypeReferenceKind(rawValue: kind) {
        case .directTypeDescriptor:
            return .context(target)
        case .indirectTypeDescriptor:
            switch try image.pointerSlot(at: target) {
            case .address(let contextAddress): return .context(contextAddress)
            case .symbol(let symbolName): return .externalSlot(target, symbolName: symbolName)
            case .null: throw UnreadableRecordError(reason: "the conforming type is behind a null pointer")
            }
        case .directObjCClassName:
            guard try !image.nullTerminatedBytes(at: target).isEmpty else {
                throw UnreadableRecordError(reason: "the name of the conforming class is empty")
            }
            return .objectiveCClassName(target)
        case .indirectObjCClass:
            guard try image.pointerSlot(at: target) != .null else {
                throw UnreadableRecordError(reason: "the conforming class is behind a null pointer")
            }
            return .objectiveCClass(slot: target)
        case nil:
            throw UnreadableRecordError(reason: "it refers to the conforming type in a way Swift 4.2 does not have, \(kind)")
        }
    }
}

// MARK: - Witnesses

extension Swift4_2Conformance {
    private static func witnesses(at address: UInt64, kind: UInt8, conformanceAddress: UInt64, in image: LegacyImage) -> Witnesses {
        var witnesses = Witnesses()
        do {
            guard let target = try image.relativeTarget(at: address) else {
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
                guard try image.pointerSlot(at: accessor.witnessTable) == .address(conformanceAddress) else {
                    throw UnreadableRecordError(reason: "what the function at \(target.hexadecimalDescription) returns is not the witness table of this conformance")
                }
                witnesses.table = accessor.witnessTable
                if let genericWitnessTable = accessor.genericWitnessTable {
                    witnesses.resilientWitnesses = try resilientWitnesses(of: RecordFields(at: genericWitnessTable), in: image)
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

    private static func resilientWitnesses(of fields: RecordFields<Swift4_2Layout.GenericWitnessTable>, in image: LegacyImage) throws -> [ResilientWitness] {
        guard let listAddress = try image.relativeTarget(at: fields.address(of: \.resilientWitnesses)) else { return [] }
        let witnessCount = try Int(image.uint32(at: listAddress))
        let firstWitnessAddress = listAddress + UInt64(MemoryLayout<UInt32>.size)
        return try image.recordAddresses(at: firstWitnessAddress, count: witnessCount, stride: RecordFields<Swift4_2Layout.ResilientWitness>.size).map { witnessAddress in
            let witness = RecordFields<Swift4_2Layout.ResilientWitness>(at: witnessAddress)
            return try ResilientWitness(
                dispatchThunkSlot: dispatchThunkSlot(at: witness.address(of: \.requirement), in: image),
                implementation: image.relativeTarget(at: witness.address(of: \.implementation))
            )
        }
    }

    private static func dispatchThunkSlot(at address: UInt64, in image: LegacyImage) throws -> UInt64? {
        guard let slot = try image.relativeTarget(at: address) else { return nil }
        guard slot.isMultiple(of: 4) else {
            throw UnreadableRecordError(reason: "a requirement is behind a pointer at \(slot.hexadecimalDescription), which is not aligned")
        }
        guard case .symbol = try image.pointerSlot(at: slot) else { return nil }
        return slot
    }
}
