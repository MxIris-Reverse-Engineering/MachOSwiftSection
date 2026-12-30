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
    /// it refines, one for the class conforming types inherit from or for
    /// being limited to classes.
    var signatureRequirementCapacity: Int
    var requirementCount: Int
}

/// A protocol descriptor that constraints can already refer to: its name, its
/// module and its flags are written, and there is room for the rest.
///
/// It reads as a protocol without requirements until `ContextEmitter`'s
/// `complete(_:signature:requirements:associatedTypeNames:)` has written them.
/// A signature shorter than reserved leaves unused bytes at the end, which
/// nothing reads.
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

struct ProtocolRequirementSpecification {
    var kind: ProtocolRequirementKind
    /// Not so for a static member, nor for an initializer.
    var isInstance: Bool
    var defaultImplementation: UInt64?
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
        try setReference(specification.parent, at: fields.address(of: \.parent))
        try image.setRelativeReference(at: fields.address(of: \.name), to: address(ofString: specification.name))
        return ReservedProtocol(
            address: fields.address,
            signatureRequirementCapacity: specification.signatureRequirementCapacity,
            requirementCount: specification.requirementCount
        )
    }

    /// Writes what the reservation left out. `signature` are the constraints
    /// on `Self`, no more than there is room for; `requirements` has as many
    /// as the reservation says, in the order of the witness table, and
    /// `associatedTypeNames` is the address of one string with the name of
    /// each associated type among them, separated by spaces.
    ///
    /// Returns the address of each requirement's record.
    func complete(
        _ reservedProtocol: ReservedProtocol,
        signature: [GenericRequirementSpecification],
        requirements: [ProtocolRequirementSpecification],
        associatedTypeNames: UInt64?
    ) throws -> [UInt64] {
        precondition(signature.count <= reservedProtocol.signatureRequirementCapacity && requirements.count == reservedProtocol.requirementCount, "a protocol takes what was reserved for it")
        var address = reservedProtocol.signatureAddress
        for constraint in signature {
            try write(constraint, at: address)
            address += UInt64(RecordFields<GenericRequirementDescriptor.Layout>.size)
        }
        var requirementAddresses: [UInt64] = []
        for requirement in requirements {
            let requirementFields = RecordFields<ProtocolRequirement.Layout>(at: address)
            let instanceFlag = requirement.isInstance ? ProtocolRequirementFlags.isInstance.rawValue : 0
            try image.setUInt32(UInt32(requirement.kind.rawValue) | instanceFlag, at: requirementFields.address(of: \.flags))
            try image.setRelativeReference(at: requirementFields.address(of: \.defaultImplementation), to: requirement.defaultImplementation)
            requirementAddresses.append(address)
            address = requirementFields.end
        }
        let fields = reservedProtocol.fields
        try image.setUInt32(UInt32(signature.count), at: fields.address(of: \.numRequirementsInSignature))
        try image.setUInt32(UInt32(requirements.count), at: fields.address(of: \.numRequirements))
        try image.setRelativeReference(at: fields.address(of: \.associatedTypes), to: associatedTypeNames)
        return requirementAddresses
    }
}
