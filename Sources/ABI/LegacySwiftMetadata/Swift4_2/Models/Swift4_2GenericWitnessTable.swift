import MachOBase
import MachOKit
import MachOSwiftSection

/// What the runtime makes a conformance's witness table from when the table
/// depends on the conforming type or on another image's protocol. Swift 5 has
/// most of it behind the conformance descriptor.
@ResolvableLocatableLayoutWrapper
struct Swift4_2GenericWitnessTable {
    struct Layout: LayoutProtocol {
        let sizeInWords: UInt16
        let privateSizeInWords: UInt16
        let protocolDescriptor: RelativeDirectRawPointer
        let witnessTable: RelativeDirectRawPointer
        /// Their number, followed by the ``Swift4_2ResilientWitness``es.
        let resilientWitnesses: RelativeDirectPointer<ResilientWitnessesHeader?>
        let instantiationFunction: RelativeDirectRawPointer
        let privateData: RelativeDirectRawPointer
    }
}

extension Swift4_2GenericWitnessTable {
    func witnessTableAddress(in context: LegacyImageContext) throws -> UInt64? {
        try targetAddress(of: \.witnessTable, in: context)
    }

    func resilientWitnesses(in context: LegacyImageContext) throws -> [Swift4_2ResilientWitness] {
        guard let header = try target(of: \.resilientWitnesses, in: context) else { return [] }
        return try context.readWrapperElements(at: Int(header.end), numberOfElements: Int(header.numWitnesses))
    }
}
