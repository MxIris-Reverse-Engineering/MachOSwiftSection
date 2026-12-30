/// What a protocol conformance descriptor says.
struct ConformanceSpecification {
    enum ConformingType {
        /// The descriptor of a type, of this image or of another.
        case context(EmittedReference)
        /// The address of an Objective-C class's name.
        case objectiveCClassName(UInt64)
        /// The slot with the address of an Objective-C class.
        case objectiveCClass(slot: UInt64)
    }

    /// The member that implements one requirement of another image's
    /// resilient protocol. The witness table has no place for it.
    struct ResilientWitness {
        /// The requirement's record, or the slot of a symbol naming the
        /// requirement; `nil` when nothing tells which one it is.
        var requirement: EmittedReference?
        /// `nil` for one the optimizer removed.
        var implementation: UInt64?
    }

    var protocolReference: EmittedReference
    var conformingType: ConformingType
    /// The witness table, or what the runtime makes it from; `nil` when
    /// nothing tells where it is.
    var witnessTable: UInt64?
    /// Whether every image using the type and the protocol has a conformance
    /// of its own, as for what the importer makes up.
    var isSynthesizedNonUnique = false
    /// The module of a conformance declared neither with the type nor with the
    /// protocol; `nil` for any other.
    var retroactiveContext: EmittedReference?
    var conditionalRequirements: [GenericRequirementSpecification] = []
    var resilientWitnesses: [ResilientWitness] = []
}
