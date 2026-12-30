import MachOBase
import MachOSwiftSection

extension ContextEmitter {
    /// How many bytes the signature takes behind a descriptor, a type's own
    /// header fields not included.
    func size(of signature: GenericSignatureSpecification?) -> Int {
        guard let signature else { return 0 }
        return RecordFields<GenericContextDescriptorHeader.Layout>.size
            + paddedSize(ofParameterCount: signature.parameters.count)
            + signature.requirements.count * RecordFields<GenericRequirementDescriptor.Layout>.size
    }

    func write(_ signature: GenericSignatureSpecification, at address: UInt64) throws {
        guard let parameterCount = UInt16(exactly: signature.parameters.count), let requirementCount = UInt16(exactly: signature.requirements.count) else {
            throw LegacyImageError(problem: .tooMuchAppended, location: "a generic signature", address: address)
        }
        // The flags stay zero: no parameter packs, no values, no conditional
        // copyability.
        let header = RecordFields<GenericContextDescriptorHeader.Layout>(at: address)
        try image.setUInt16(parameterCount, at: header.address(of: \.numParams))
        try image.setUInt16(requirementCount, at: header.address(of: \.numRequirements))
        try image.setUInt16(signature.keyArgumentCount, at: header.address(of: \.numKeyArguments))
        if !signature.parameters.isEmpty {
            try image.setBytes(signature.parameters.map(\.rawValue), at: header.end)
        }
        var requirementAddress = header.end + UInt64(paddedSize(ofParameterCount: signature.parameters.count))
        for requirement in signature.requirements {
            try write(requirement, at: requirementAddress)
            requirementAddress += UInt64(RecordFields<GenericRequirementDescriptor.Layout>.size)
        }
    }

    /// Writes one constraint, of a generic signature or of a protocol.
    func write(_ requirement: GenericRequirementSpecification, at address: UInt64) throws {
        let kind: GenericRequirementKind = switch requirement.constraint {
        case .conformance: .protocol
        case .sameType: .sameType
        case .superclass: .baseClass
        case .layout: .layout
        }
        var flags = GenericRequirementFlags(rawValue: UInt32(kind.rawValue))
        if requirement.hasKeyArgument {
            flags.insert(.hasKeyArgument)
        }
        let fields = RecordFields<GenericRequirementDescriptor.Layout>(at: address)
        let contentAddress = fields.address(of: \.content)
        try image.setUInt32(flags.rawValue, at: fields.address(of: \.flags))
        try image.setRelativeReference(at: fields.address(of: \.param), to: self.address(ofString: requirement.subject))
        switch requirement.constraint {
        case .conformance(let protocolReference):
            try setProtocolReference(protocolReference, at: contentAddress)
        case .sameType(let nameAddress), .superclass(let nameAddress):
            try image.setRelativeReference(at: contentAddress, to: nameAddress)
        case .layout(let layoutKind):
            try image.setUInt32(layoutKind.rawValue, at: contentAddress)
        }
    }

    private func setProtocolReference(_ protocolReference: ProtocolReference, at address: UInt64) throws {
        let indirectFlag = LegacyImage.RelativeReference.indirectFlag
        let objectiveCFlag: UInt32 = 1 << 1
        let reference: EmittedReference
        var flags: UInt32 = 0
        switch protocolReference {
        case .swift(let swiftReference):
            reference = swiftReference
        case .objectiveC(let objectiveCReference):
            reference = objectiveCReference
            flags |= objectiveCFlag
        }
        if reference.isIndirect {
            flags |= indirectFlag
        }
        try image.setRelativeReference(at: address, to: reference.target, flags: flags, flagMask: indirectFlag | objectiveCFlag)
    }

    /// The parameters take a byte each, and what follows them is aligned.
    private func paddedSize(ofParameterCount parameterCount: Int) -> Int {
        (parameterCount + 3) & ~3
    }
}
