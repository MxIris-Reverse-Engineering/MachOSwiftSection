import SwiftStdlibToolbox

/// The records of Swift 3.0 through 4.0 whose layout changed since
/// (`include/swift/Runtime/Metadata.h` and `lib/IRGen/GenMeta.cpp` of
/// `swift-3.0-RELEASE` and `swift-4.0-RELEASE`, which agree on them). An
/// `Int32` is a relative reference. What Swift 4.0 wrote for reflection has the
/// layout Swift 5 kept and is read by `MachOSwiftSection`'s; before, a field
/// descriptor had another one.
enum Swift3Layout {
    /// A struct, enum or class alike. Nothing says what the type is declared
    /// in but its name.
    struct NominalTypeDescriptor {
        /// The type's whole mangling, without a prefix.
        let name: Int32
        /// What the two words are in Swift 5: the number of fields and where
        /// their offsets are, or the numbers of cases with a payload and
        /// without.
        let firstLayoutWord: UInt32
        let secondLayoutWord: UInt32
        /// The names of the fields or cases, one zero-terminated string behind
        /// the other.
        let fieldNames: Int32
        /// A function returning the types of the fields.
        let fieldTypeAccessor: Int32
        /// ``Swift3GenericPatternAndKind``.
        let genericPatternAndKind: UInt32
        let accessFunction: Int32
        /// Where the generic arguments are in the metadata, in words. In a
        /// class's, everything it adds to its superclass's starts there.
        let genericArgumentOffset: UInt32
        /// How many words these are: the type arguments and the witness
        /// tables. Those of the types around it are not counted, here and in
        /// the next field.
        let genericArgumentCount: UInt32
        let genericParameterCount: UInt32
        /// ``Swift3GenericParameterFlags``.
        let genericParameterFlags: UInt32
    }

    /// What a record of `__swift3_fieldmd` begins with in Swift 3.0 and 3.1
    /// (`include/swift/Reflection/Records.h`). Swift 4.0 put the superclass
    /// behind the name; for where it was, see ``Swift3SuperclassRecords``.
    struct FieldDescriptor {
        let typeName: Int32
        /// `FieldDescriptorKind`.
        let kind: UInt16
        let fieldRecordSize: UInt16
        let fieldCount: UInt32
    }

    /// One entry of `__swift2_types`.
    struct TypeMetadataRecord {
        /// By the kind in the flags, see ``Swift3TypeReference``.
        let type: Int32
        /// ``Swift3TypeReferenceFlags``.
        let flags: UInt32
    }

    /// One entry of `__swift2_proto`, which is the conformance itself.
    struct ProtocolConformanceRecord {
        /// Indirect with the low bit set.
        let protocolDescriptor: Int32
        /// By the kind in the flags, see ``Swift3TypeReference``.
        let conformingType: Int32
        let witnessTable: Int32
        /// ``Swift3TypeReferenceFlags``.
        let flags: UInt32
    }

    /// The metadata of a struct or an enum.
    struct ValueMetadata {
        /// ``Swift3ValueMetadataKind``.
        let kind: UInt64
        /// How far away the descriptor is, counted from here; zero for none.
        /// A class has the same in the place Swift 5 has the pointer.
        let descriptorDistance: UInt64
    }

    /// What the runtime makes the metadata of a generic type from, up to
    /// ``privateDataSize`` bytes in front of the metadata itself.
    struct GenericMetadataPattern {
        static let privateDataSize: UInt64 = 128

        let createFunction: UInt64
        let metadataSize: UInt32
        let keyArgumentCount: UInt16
        /// How many bytes of the metadata are in front of its address.
        let addressPoint: UInt16
    }
}

enum Swift3NominalTypeKind: UInt8 {
    case `class`
    case structure
    case enumeration
    /// An enum too, and `Optional` alone.
    case optional
}

/// The kind of a type, and with the low bits taken off a relative reference to
/// a generic type's ``Swift3Layout/GenericMetadataPattern``.
struct Swift3GenericPatternAndKind {
    static let kindMask: UInt32 = 0b11

    let rawValue: UInt32

    init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    /// Four values for two bits: never `nil`.
    @BitField(bits: 0..<2)
    var kind: Swift3NominalTypeKind?

    /// A type that is not generic has the kind alone in the word.
    var hasPattern: Bool {
        rawValue & ~Self.kindMask != 0
    }
}

struct Swift3GenericParameterFlags {
    let rawValue: UInt32

    init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    @BitField(bits: 0)
    var hasEnclosingType: Bool

    @BitField(bits: 1)
    var hasGenericEnclosingType: Bool
}

/// What a record refers to a type by.
enum Swift3TypeReferenceKind: UInt8 {
    /// Any type at all; the reference is null.
    case universal = 0
    case metadata = 1
    /// The metadata of a type imported from C, which other images have too.
    case nonuniqueMetadata = 2
    /// A pointer slot with the address of a class object.
    case classObjectSlot = 3
    case descriptor = 4
    /// A class object, which may be an Objective-C class's.
    case classObject = 15
}

struct Swift3TypeReferenceFlags {
    let rawValue: UInt32

    init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    /// `nil` for a kind no compiler of the time writes.
    @BitField(bits: 0..<4)
    var kind: Swift3TypeReferenceKind?
}

/// The metadata kinds with a descriptor. A class has the address of its
/// metaclass there instead of a kind.
enum Swift3ValueMetadataKind: UInt64 {
    case structure = 1
    case enumeration = 2
    case optional = 3

    /// Greater numbers are addresses.
    static let last: UInt64 = 2047
}
