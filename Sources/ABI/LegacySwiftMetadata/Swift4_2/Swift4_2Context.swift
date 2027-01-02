import MachOBase
import MachOKit
import MachOSwiftSection

/// A context descriptor of a Swift 4.2 image, checked and with every reference
/// resolved to an address of the old file.
struct Swift4_2Context {
    enum Parent {
        case none
        case context(UInt64)
        /// The slot of a context in another image.
        case externalSlot(UInt64)
    }

    enum Content {
        case module(name: String)
        case `extension`(extendedTypeName: UInt64)
        case anonymous
        case type(TypeDescriptor)
    }

    struct GenericSignature {
        let parameters: [Swift4_2GenericParameterFlags]
        /// Where each constraint is. The lists of a damaged file may overlap,
        /// so this is no list of its own.
        let requirementAddresses: StrideTo<UInt64>
        /// Key and extra arguments together.
        let argumentCount: UInt16
        let instantiationCache: UInt64?
        let instantiationPattern: UInt64?
        /// Where what follows the signature starts.
        let end: UInt64
    }

    struct TypeDescriptor {
        enum Kind {
            case structure(fieldCount: UInt32, fieldOffsetVectorOffset: UInt32)
            case enumeration(payloadCaseCountAndPayloadSizeOffset: UInt32, emptyCaseCount: UInt32)
            case `class`(ClassDescriptor)
        }

        let flags: Swift4_2TypeDescriptorFlags
        let name: String
        let relatedEntityName: String?
        let accessFunction: UInt64?
        let kind: Kind

        /// Whether it has stored properties or cases that a field descriptor
        /// tells of, and nothing else in the file.
        ///
        /// The cases of a C or `@objc` enum, which is not open to reflection,
        /// are left out: they are the header's, or a value need not be any of
        /// them. The property of a struct that is not, for its alignment, is a
        /// property all the same: Swift 4.0 had its name in the type's own
        /// descriptor.
        var hasFields: Bool {
            switch kind {
            case .structure(let fieldCount, _): fieldCount > 0
            // The size's offset is above the number of cases with a payload.
            case .enumeration(let payloadCaseCountAndPayloadSizeOffset, let emptyCaseCount): flags.isReflectable && payloadCaseCountAndPayloadSizeOffset & 0xFF_FFFF | emptyCaseCount > 0
            case .class(let classDescriptor): classDescriptor.fieldCount > 0
            }
        }
    }

    struct ClassDescriptor {
        /// What the superclass reference leads to, by the kind in the flags.
        enum Superclass {
            case context(UInt64)
            case slot(UInt64, context: UInt64)
            case externalSlot(UInt64)
            case objectiveCClass(name: String, slot: UInt64)
        }

        let superclass: Superclass?
        /// The bounds' record when the superclass is resilient, otherwise the
        /// negative size.
        let boundsAddress: UInt64?
        let negativeSizeInWords: UInt32
        let positiveSizeInWords: UInt32
        let immediateMemberCount: UInt32
        let fieldCount: UInt32
        let fieldOffsetVectorOffset: UInt32
        let vTable: ClassSpecification.VTable?
    }

    let address: UInt64
    let isUnique: Bool
    let parent: Parent
    let genericSignature: GenericSignature?
    let content: Content

    var typeDescriptor: TypeDescriptor? {
        if case .type(let typeDescriptor) = content { typeDescriptor } else { nil }
    }
}

// MARK: - Reading

extension Swift4_2Context {
    /// Reads the record at `address`. Throws when anything of it is not in
    /// the file or is no 4.2 context; what it refers to is not looked at.
    init(at address: UInt64, in image: LegacyImage) throws {
        // References to it have flags in the low bits.
        guard address.isMultiple(of: 4) else {
            throw UnreadableRecordError(reason: "it is not aligned as a context descriptor is")
        }
        // What every kind begins with, and all there is of some.
        let descriptor: ContextDescriptor = try image.record(at: address)
        let flags = descriptor.flags
        self.address = address
        isUnique = flags.isUnique

        switch flags.kind {
        case .module:
            let moduleDescriptor: ModuleContextDescriptor = try image.record(at: address)
            parent = .none
            genericSignature = nil
            content = try .module(name: Self.name(at: moduleDescriptor.targetAddress(of: \.name, in: image.context), in: image).string)
            return
        case .extension:
            let extensionDescriptor: ExtensionContextDescriptor = try image.record(at: address)
            guard let extendedTypeName = try extensionDescriptor.targetAddress(of: \.extendedContext, in: image.context) else {
                throw UnreadableRecordError(reason: "the extension does not name the type it extends")
            }
            genericSignature = try flags.isGeneric ? GenericSignature(image.record(at: extensionDescriptor.end), in: image) : nil
            content = .extension(extendedTypeName: extendedTypeName)
        case .anonymous:
            genericSignature = try flags.isGeneric ? GenericSignature(image.record(at: descriptor.end), in: image) : nil
            content = .anonymous
        case .struct, .enum:
            let typeDescriptor: Swift4_2ValueTypeDescriptor = try image.record(at: address)
            genericSignature = try flags.isGeneric ? GenericSignature(ofType: image.record(at: typeDescriptor.end), in: image) : nil
            content = try .type(TypeDescriptor(
                typeDescriptor,
                kind: flags.kind == .struct
                    ? .structure(fieldCount: typeDescriptor.firstLayoutWord, fieldOffsetVectorOffset: typeDescriptor.secondLayoutWord)
                    : .enumeration(payloadCaseCountAndPayloadSizeOffset: typeDescriptor.firstLayoutWord, emptyCaseCount: typeDescriptor.secondLayoutWord),
                in: image
            ))
        case .class:
            let typeDescriptor: Swift4_2ClassDescriptor = try image.record(at: address)
            let signature = try flags.isGeneric ? GenericSignature(ofType: image.record(at: typeDescriptor.end), in: image) : nil
            genericSignature = signature
            content = try .type(TypeDescriptor(
                typeDescriptor,
                kind: .class(ClassDescriptor(typeDescriptor, trailingAddress: signature?.end ?? typeDescriptor.end, in: image)),
                in: image
            ))
        case .protocol, .opaqueType, .typeLast, .unknown:
            throw UnreadableRecordError(reason: "\(flags.rawValue & 0x1F) is no kind of context Swift 4.2 has")
        }

        parent = try Self.parent(referredToBy: descriptor.layout.parent, at: descriptor.address(of: \.parent), in: image)
        if case .none = parent {
            throw UnreadableRecordError(reason: "it does not say what it is declared in")
        }
    }

    /// The context the reference `pointer`, read from `address`, leads to, for
    /// a context the one it is declared in.
    static func parent(referredToBy pointer: some RelativeIndirectablePointerProtocol, at address: UInt64, in image: LegacyImage) throws -> Parent {
        guard let target = try image.context.targetAddress(of: pointer, at: address) else {
            return .none
        }
        guard pointer.isIndirect else {
            return .context(target)
        }
        guard target.isMultiple(of: 4) else {
            throw UnreadableRecordError(reason: "what it is declared in is behind a pointer at \(target.hexadecimalDescription), which is not aligned")
        }
        return switch try image.pointerSlot(at: target) {
        case .null: .none
        case .address(let contextAddress): .context(contextAddress)
        case .symbol: .externalSlot(target)
        }
    }

    /// `end` is where what follows the name starts.
    fileprivate static func name(at address: UInt64?, in image: LegacyImage) throws -> (string: String, end: UInt64) {
        guard let address else {
            throw UnreadableRecordError(reason: "it has no name")
        }
        let bytes = try image.nullTerminatedBytes(at: address)
        guard !bytes.isEmpty else {
            throw UnreadableRecordError(reason: "its name is empty")
        }
        return (String(decoding: bytes, as: UTF8.self), address + UInt64(bytes.count) + 1)
    }
}

extension Swift4_2Context.GenericSignature {
    fileprivate init(ofType typeHeader: Swift4_2TypeGenericContextDescriptorHeader, in image: LegacyImage) throws {
        try self.init(
            instantiationCache: typeHeader.instantiationCacheAddress(in: image.context),
            instantiationPattern: typeHeader.instantiationPatternAddress(in: image.context),
            typeHeader.contextHeader,
            in: image
        )
    }

    fileprivate init(
        instantiationCache: UInt64? = nil,
        instantiationPattern: UInt64? = nil,
        _ header: Swift4_2GenericContextDescriptorHeader,
        in image: LegacyImage
    ) throws {
        self.instantiationCache = instantiationCache
        self.instantiationPattern = instantiationPattern

        let (argumentCount, overflow) = header.keyArgumentCount.addingReportingOverflow(header.extraArgumentCount)
        guard !overflow else {
            throw UnreadableRecordError(reason: "its generic signature has more arguments than a type can have")
        }
        self.argumentCount = argumentCount

        parameters = try header.parameters(in: image.context)
        guard parameters.allSatisfy({ $0.kind == GenericParamKind.type.rawValue }) else {
            throw UnreadableRecordError(reason: "its generic signature has a parameter that is no type")
        }
        requirementAddresses = try header.requirementAddresses(in: image.context)
        end = header.signatureEnd
    }
}

extension Swift4_2Context.TypeDescriptor {
    fileprivate init(_ descriptor: some Swift4_2TypeContextDescriptorProtocol, kind: Kind, in image: LegacyImage) throws {
        let name = try Swift4_2Context.name(at: descriptor.nameAddress(in: image.context), in: image)
        flags = descriptor.typeFlags
        self.name = name.string
        relatedEntityName = try flags.isSynthesizedRelatedEntity ? image.string(at: name.end) : nil
        accessFunction = try descriptor.accessFunctionAddress(in: image.context)
        self.kind = kind
    }
}

extension Swift4_2Context.ClassDescriptor {
    fileprivate init(_ descriptor: Swift4_2ClassDescriptor, trailingAddress: UInt64, in image: LegacyImage) throws {
        superclass = try descriptor.superclass(in: image.context)
        boundsAddress = try descriptor.boundsAddress(in: image.context)
        negativeSizeInWords = descriptor.negativeSizeInWords
        positiveSizeInWords = descriptor.positiveSizeInWords
        immediateMemberCount = descriptor.immediateMemberCount
        fieldCount = descriptor.fieldCount
        fieldOffsetVectorOffset = descriptor.fieldOffsetVectorOffset
        vTable = try descriptor.typeFlags.hasVTable ? Self.vTable(image.record(at: trailingAddress), in: image) : nil
    }

    private static func vTable(_ header: Swift4_2VTableDescriptorHeader, in image: LegacyImage) throws -> ClassSpecification.VTable {
        try ClassSpecification.VTable(
            offsetInWords: header.offsetInWords,
            methods: header.methods(in: image.context).map { method in
                try ClassSpecification.Method(flags: method.flags, implementation: method.implementationAddress(in: image.context))
            }
        )
    }
}
