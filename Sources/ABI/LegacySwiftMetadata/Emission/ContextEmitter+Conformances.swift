import MachOBase
import MachOSwiftSection

extension ContextEmitter {
    func conformance(_ specification: ConformanceSpecification) throws -> UInt64 {
        let contextReferenceSize = specification.retroactiveContext == nil ? 0 : MemoryLayout<Int32>.size
        let requirementSize = RecordFields<GenericRequirementDescriptor.Layout>.size
        let resilientWitnessesSize = specification.resilientWitnesses.isEmpty
            ? 0
            : RecordFields<ResilientWitnessesHeader.Layout>.size + specification.resilientWitnesses.count * RecordFields<ResilientWitness.Layout>.size
        let fields = try RecordFields<ProtocolConformanceDescriptor.Layout>(at: image.allocate(
            RecordFields<ProtocolConformanceDescriptor.Layout>.size
                + contextReferenceSize
                + specification.conditionalRequirements.count * requirementSize
                + resilientWitnessesSize
        ))

        try setReference(specification.protocolReference, at: fields.address(of: \.protocolDescriptor))
        let typeReferenceKind: TypeReferenceKind
        let typeReferenceTarget: UInt64
        switch specification.conformingType {
        case .context(let context):
            (typeReferenceKind, typeReferenceTarget) = (context.isIndirect ? .indirectTypeDescriptor : .directTypeDescriptor, context.target)
        case .objectiveCClassName(let name):
            (typeReferenceKind, typeReferenceTarget) = (.directObjCClassName, name)
        case .objectiveCClass(let slot):
            (typeReferenceKind, typeReferenceTarget) = (.indirectObjCClass, slot)
        }
        try image.setRelativeReference(at: fields.address(of: \.typeReference), to: typeReferenceTarget)
        try image.setRelativeReference(at: fields.address(of: \.witnessTablePattern), to: specification.witnessTable)
        try image.setUInt32(flags(of: specification, typeReferenceKind: typeReferenceKind, at: fields.address), at: fields.address(of: \.flags))

        var trailingAddress = fields.end
        if let retroactiveContext = specification.retroactiveContext {
            try setReference(retroactiveContext, at: trailingAddress)
            trailingAddress += UInt64(contextReferenceSize)
        }
        for requirement in specification.conditionalRequirements {
            try write(requirement, at: trailingAddress)
            trailingAddress += UInt64(requirementSize)
        }
        if !specification.resilientWitnesses.isEmpty {
            try write(specification.resilientWitnesses, at: trailingAddress)
        }
        return fields.address
    }

    /// The bits `ProtocolConformanceFlags` reads.
    private func flags(of specification: ConformanceSpecification, typeReferenceKind: TypeReferenceKind, at address: UInt64) throws -> UInt32 {
        guard let conditionalRequirementCount = UInt8(exactly: specification.conditionalRequirements.count) else {
            throw LegacyImageError(problem: .tooMuchAppended, location: "a conformance", address: address)
        }
        var flags = UInt32(typeReferenceKind.rawValue) << 3 | UInt32(conditionalRequirementCount) << 8
        if specification.retroactiveContext != nil {
            flags |= 1 << 6
        }
        if specification.isSynthesizedNonUnique {
            flags |= 1 << 7
        }
        if !specification.resilientWitnesses.isEmpty {
            flags |= 1 << 16
        }
        return flags
    }

    private func write(_ resilientWitnesses: [ConformanceSpecification.ResilientWitness], at address: UInt64) throws {
        let header = RecordFields<ResilientWitnessesHeader.Layout>(at: address)
        try image.setUInt32(UInt32(resilientWitnesses.count), at: header.address(of: \.numWitnesses))
        var witnessFields = RecordFields<ResilientWitness.Layout>(at: header.end)
        for resilientWitness in resilientWitnesses {
            if let requirement = resilientWitness.requirement {
                try setReference(requirement, at: witnessFields.address(of: \.requirement))
            }
            try image.setRelativeReference(at: witnessFields.address(of: \.implementation), to: resilientWitness.implementation)
            witnessFields = RecordFields(at: witnessFields.end)
        }
    }
}
