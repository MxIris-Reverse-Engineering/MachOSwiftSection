import MachOSwiftSection

/// What the descriptor of a struct, enum or class says.
struct TypeDescriptorSpecification {
    enum Kind {
        case structure(fieldCount: UInt32, fieldOffsetVectorOffset: UInt32)
        /// The first word is the number of cases with a payload, and in its top
        /// byte the offset of the payload size in the metadata.
        case enumeration(payloadCaseCountAndPayloadSizeOffset: UInt32, emptyCaseCount: UInt32)
        case `class`(ClassSpecification)
    }

    /// Who a type imported from C is, beyond its name (``TypeImportInfo``).
    struct ImportInfo {
        /// The C declaration's own name, where the type goes by another.
        var abiName: String?
        /// Whether the type is a C typedef made a type of its own.
        var isCTypedef = false
        /// Which of the types the importer makes up for the declaration this
        /// is, such as `e` for the error struct of an error enum.
        var relatedEntityName: String?

        var isEmpty: Bool {
            abiName == nil && !isCTypedef && relatedEntityName == nil
        }
    }

    struct GenericContext {
        var signature: GenericSignatureSpecification
        /// Where the runtime keeps the instantiations it made.
        var instantiationCache: UInt64?
        var defaultInstantiationPattern: UInt64?
    }

    var kind: Kind
    /// Not so for a type imported from C, which every image using it has a
    /// descriptor of.
    var isUnique: Bool
    var name: String
    var importInfo = ImportInfo()
    var parent: EmittedReference
    var accessFunction: UInt64?
    /// The type's record of `__swift5_fieldmd`, or `nil` for a type the
    /// compiler wrote none for. It is then written as one without fields:
    /// readers follow the reference without asking whether it is null.
    var fieldDescriptor: UInt64?
    var genericContext: GenericContext?
}

/// What only the descriptor of a class says.
struct ClassSpecification {
    enum Bounds {
        case fixed(negativeSizeInWords: UInt32, positiveSizeInWords: UInt32)
        /// The superclass can grow without this image being compiled again,
        /// and the runtime computes the bounds into the record at
        /// `boundsAddress`.
        case resilient(boundsAddress: UInt64?, superclassKind: TypeReferenceKind, superclass: UInt64?)
    }

    struct Method {
        var flags: MethodDescriptorFlags
        /// `nil` for a method the optimizer removed.
        var implementation: UInt64?
    }

    struct VTable {
        /// Where the methods are in the metadata, in words.
        var offsetInWords: UInt32
        var methods: [Method]
    }

    /// The address of the superclass's mangled name, generic arguments
    /// included; `nil` for a class without a superclass.
    var superclassName: UInt64?
    var bounds: Bounds
    var areImmediateMembersNegative: Bool
    var immediateMemberCount: UInt32
    var fieldCount: UInt32
    var fieldOffsetVectorOffset: UInt32
    var vTable: VTable?
}
