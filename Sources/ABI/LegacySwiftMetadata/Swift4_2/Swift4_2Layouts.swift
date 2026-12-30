import SwiftStdlibToolbox

/// The records whose layout Swift 5.0 changed, as Swift 4.2 wrote them
/// (`include/swift/Runtime/Metadata.h` and `lib/IRGen/GenMeta.cpp` of
/// `swift-4.2-RELEASE`). An `Int32` is a relative reference. Modules,
/// extensions, anonymous contexts and field descriptors kept their layout and
/// are read by `MachOSwiftSection`'s.
enum Swift4_2Layout {
    /// A struct or an enum. The last two words are what they are in Swift 5.
    struct ValueTypeDescriptor {
        let flags: UInt32
        let parent: Int32
        let name: Int32
        let accessFunction: Int32
        let firstLayoutWord: UInt32
        let secondLayoutWord: UInt32
    }

    struct ClassDescriptor {
        let flags: UInt32
        let parent: Int32
        let name: Int32
        let accessFunction: Int32
        /// By the kind in the flags: the superclass's descriptor, or a pointer
        /// slot with the address of its descriptor or class object.
        let superclass: Int32
        /// A relative reference to the bounds under a resilient superclass.
        let negativeSizeInWordsOrBounds: UInt32
        let positiveSizeInWords: UInt32
        let immediateMemberCount: UInt32
        let fieldCount: UInt32
        let fieldOffsetVectorOffset: UInt32
    }

    struct GenericSignatureHeader {
        let parameterCount: UInt16
        let requirementCount: UInt16
        let keyArgumentCount: UInt16
        /// The witness tables, which Swift 5 counts as key arguments.
        let extraArgumentCount: UInt16
    }

    struct TypeGenericSignatureHeader {
        let instantiationCache: Int32
        let instantiationPattern: Int32
        let signature: GenericSignatureHeader
    }

    struct GenericRequirement {
        let flags: UInt32
        /// Twice the parameter's index, or with the low bit set a relative
        /// reference to an associated type path: a word with twice the index,
        /// ``AssociatedTypeReference``s, and a zero word.
        let parameter: UInt32
        /// By the kind in the flags: a protocol, a mangled name, a layout.
        let content: UInt32
    }

    struct AssociatedTypeReference {
        let protocolDescriptor: Int32
        /// Which of the protocol's requirements the associated type is.
        let requirementIndex: UInt32
    }

    struct VTableHeader {
        let offsetInWords: UInt32
        let methodCount: UInt32
    }

    struct Method {
        let implementation: Int32
        let flags: UInt32
    }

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

/// The kind-specific half of a type descriptor's flags.
struct Swift4_2TypeDescriptorFlags {
    let rawValue: UInt16

    init(rawValue: UInt16) {
        self.rawValue = rawValue
    }

    /// Whether the type is a C typedef made a type of its own.
    @BitField(bits: 1)
    var isCTypedef: Bool

    /// Whether the compiler writes the type a field descriptor, unless told to
    /// write none at all. It has none for a C or `@objc` enum, a value of which
    /// need not be any of its cases, nor for a struct with an alignment of its
    /// own.
    @BitField(bits: 2)
    var isReflectable: Bool

    /// Whether the importer made the type up for a C declaration. The name is
    /// then the declaration's, and behind it is a second string saying which
    /// of the types made up for it this is.
    @BitField(bits: 3)
    var isSynthesizedRelatedEntity: Bool

    @BitField(bits: 11)
    var areImmediateMembersNegative: Bool

    /// 0 for a descriptor, 1 for a slot with the address of one, 3 for a slot
    /// with the address of an Objective-C class: the numbers of Swift 5's
    /// `TypeReferenceKind`. 2 is reserved.
    @BitField(bits: 12..<14)
    var superclassReferenceKind: UInt8

    @BitField(bits: 14)
    var hasResilientSuperclass: Bool

    @BitField(bits: 15)
    var hasVTable: Bool
}

struct Swift4_2GenericRequirementFlags {
    let rawValue: UInt32

    init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    @BitField(bits: 0..<5)
    var kind: UInt8

    @BitField(bits: 6)
    var hasExtraArgument: Bool

    @BitField(bits: 7)
    var hasKeyArgument: Bool
}

struct Swift4_2GenericParameterFlags {
    let rawValue: UInt8

    init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    @BitField(bits: 0..<6)
    var kind: UInt8

    @BitField(bits: 6)
    var hasExtraArgument: Bool

    @BitField(bits: 7)
    var hasKeyArgument: Bool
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
