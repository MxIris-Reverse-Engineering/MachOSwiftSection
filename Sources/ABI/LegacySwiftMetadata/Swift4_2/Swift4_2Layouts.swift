import SwiftStdlibToolbox

/// The records whose layout Swift 5.0 changed, as Swift 4.2 wrote them
/// (`include/swift/Runtime/Metadata.h` and `lib/IRGen/GenMeta.cpp` of
/// `swift-4.2-RELEASE`). An `Int32` is a relative reference. Modules,
/// extensions, anonymous contexts and field descriptors kept their layout and
/// are read by `MachOSwiftSection`'s.
enum Swift4_2Layout {
    /// Laid out as an Objective-C protocol up to the flags, which tell the two
    /// apart. A 64-bit field is a pointer.
    struct ProtocolDescriptor {
        let isa: UInt64
        let mangledName: UInt64
        /// The number of inherited protocols and a pointer to each.
        let inheritedProtocols: UInt64
        let requiredInstanceMethods: UInt64
        let requiredClassMethods: UInt64
        let optionalInstanceMethods: UInt64
        let optionalClassMethods: UInt64
        let instanceProperties: UInt64
        /// Always 72, although the record goes on to 88.
        let size: UInt32
        let flags: UInt32
        let requirementCount: UInt32
        let requirements: Int32
        /// Never written.
        let superclass: Int32
        /// The names, separated by spaces, in the order of the requirements.
        let associatedTypeNames: Int32
    }

    struct ProtocolRequirement {
        let flags: UInt32
        /// The function other images call the requirement through. Only a
        /// method, an initializer or an accessor of a resilient protocol has
        /// one.
        let dispatchThunk: Int32
        let defaultImplementation: Int32
    }

    /// Followed by a reference to the module when the conformance is
    /// retroactive, and by its ``GenericRequirement``s.
    struct ProtocolConformanceDescriptor {
        /// Indirect with the low bit set.
        let protocolDescriptor: Int32
        /// By the kind in the flags: a descriptor, a slot with the address of
        /// one, or a slot with the address of an Objective-C class.
        let conformingType: Int32
        /// By another kind in the flags: the witness table, or a function
        /// returning it.
        let witnessTableOrAccessFunction: Int32
        let flags: UInt32
    }

    /// What the runtime makes a conformance's witness table from when the
    /// table depends on the conforming type or on another image's protocol.
    /// Swift 5 has most of it behind the conformance descriptor.
    struct GenericWitnessTable {
        let sizeInWords: UInt16
        let privateSizeInWords: UInt16
        let protocolDescriptor: Int32
        let witnessTable: Int32
        /// A number of witnesses and as many ``ResilientWitness``es.
        let resilientWitnesses: Int32
        let instantiationFunction: Int32
        let privateData: Int32
    }

    struct ResilientWitness {
        /// A slot with the address of the requirement's dispatch thunk,
        /// without a bit saying that it is one.
        let requirement: Int32
        let implementation: Int32
    }
}

enum Swift4_2ProtocolRequirementKind: UInt8 {
    case baseProtocol
    case method
    case initializer
    case getter
    case setter
    case materializeForSet
    case associatedTypeAccessFunction
    case associatedConformanceAccessFunction
}

struct Swift4_2ProtocolRequirementFlags {
    let rawValue: UInt32

    init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    /// `nil` for a kind no 4.2 compiler writes.
    @BitField(bits: 0..<4)
    var kind: Swift4_2ProtocolRequirementKind?

    @BitField(bits: 4)
    var isInstance: Bool
}

/// The low half means what it means in Swift 5, except for the first three
/// bits, which no longer mean anything there.
struct Swift4_2ConformanceFlags {
    let rawValue: UInt32

    init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    /// 0 for the witness table itself, 1 for a function returning it, 2 for
    /// one that takes the witness tables of the conditional requirements.
    @BitField(bits: 0..<3)
    var witnessTableReferenceKind: UInt8

    /// The numbers of Swift 5's `TypeReferenceKind`. 2 is reserved.
    @BitField(bits: 3..<6)
    var typeReferenceKind: UInt8

    @BitField(bits: 6)
    var isRetroactive: Bool

    @BitField(bits: 7)
    var isSynthesizedNonUnique: Bool

    @BitField(bits: 8..<16)
    var conditionalRequirementCount: UInt8
}
