import MachOBase
import MachOSwiftSection

/// What can be said of a protocol before its requirements are read.
struct ProtocolSpecification {
    var name: String
    var parent: EmittedReference
    var isClassConstrained: Bool
    var isResilient: Bool
    var isErrorProtocol: Bool
    /// The most constraints its signature can come to: one for each protocol
    /// it refines, one for being limited to classes.
    var signatureRequirementCapacity: Int
    var requirementCount: Int
}

/// A protocol descriptor that constraints can already refer to: its name, its
/// module and its flags are written, and there is room for the rest.
///
/// It reads as a protocol without requirements until its two counts are
/// written. Completing it takes, in this order: the constraints of its
/// signature from ``signatureAddress`` on, each with `ContextEmitter`'s
/// `write(_:at:)`; right behind the last of them, as many `ProtocolRequirement` records as it has
/// requirements; then `numRequirementsInSignature`, `numRequirements` and
/// `associatedTypes`. A signature shorter than reserved leaves unused bytes
/// at the end, which nothing reads.
struct ReservedProtocol {
    let address: UInt64
    let signatureRequirementCapacity: Int
    let requirementCount: Int

    var fields: RecordFields<ProtocolDescriptor.Layout> {
        RecordFields(at: address)
    }

    /// Where the constraints of its signature start.
    var signatureAddress: UInt64 {
        fields.end
    }
}

extension ContextEmitter {
    func reserveProtocol(_ specification: ProtocolSpecification) throws -> ReservedProtocol {
        let size = RecordFields<ProtocolDescriptor.Layout>.size
            + specification.signatureRequirementCapacity * RecordFields<GenericRequirementDescriptor.Layout>.size
            + specification.requirementCount * RecordFields<ProtocolRequirement.Layout>.size
        let fields = try RecordFields<ProtocolDescriptor.Layout>(at: image.allocate(size))

        // The bits `ProtocolContextDescriptorFlags` reads.
        let classConstraint: ProtocolClassConstraint = specification.isClassConstrained ? .class : .any
        let specialProtocolKind: SpecialProtocolKind = specification.isErrorProtocol ? .error : .none
        let protocolFlags = UInt16(classConstraint.rawValue) | (specification.isResilient ? 1 << 1 : 0) | UInt16(specialProtocolKind.rawValue) << 2
        try image.setUInt32(contextFlags(kind: .protocol, isUnique: true, isGeneric: false, kindSpecificFlags: protocolFlags), at: fields.address(of: \.flags))
        try setParent(specification.parent, at: fields.address(of: \.parent))
        try image.setRelativeReference(at: fields.address(of: \.name), to: address(ofString: specification.name))
        return ReservedProtocol(
            address: fields.address,
            signatureRequirementCapacity: specification.signatureRequirementCapacity,
            requirementCount: specification.requirementCount
        )
    }
}
