import MachOBase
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

        /// How many stored properties it has; an enum has none.
        var fieldCount: UInt32 {
            switch kind {
            case .structure(let fieldCount, _): fieldCount
            case .enumeration: 0
            case .class(let classDescriptor): classDescriptor.fieldCount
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
        let fields = RecordFields<ContextDescriptor.Layout>(at: address)
        let flags = ContextDescriptorFlags(rawValue: try image.uint32(at: fields.address(of: \.flags)))
        self.address = address
        isUnique = flags.isUnique

        let kindSpecificFlags = Swift4_2TypeDescriptorFlags(rawValue: flags.kindSpecificFlagsRawValue)
        func genericSignature(at headerAddress: UInt64, isType: Bool) throws -> GenericSignature? {
            try flags.isGeneric ? GenericSignature(at: headerAddress, isType: isType, in: image) : nil
        }

        switch flags.kind {
        case .module:
            let moduleFields = RecordFields<ModuleContextDescriptor.Layout>(at: address)
            parent = .none
            self.genericSignature = nil
            content = try .module(name: Self.name(referredToAt: moduleFields.address(of: \.name), in: image).string)
            return
        case .extension:
            let extensionFields = RecordFields<ExtensionContextDescriptor.Layout>(at: address)
            guard let extendedTypeName = try image.relativeTarget(at: extensionFields.address(of: \.extendedContext)) else {
                throw UnreadableRecordError(reason: "the extension does not name the type it extends")
            }
            self.genericSignature = try genericSignature(at: extensionFields.end, isType: false)
            content = .extension(extendedTypeName: extendedTypeName)
        case .anonymous:
            self.genericSignature = try genericSignature(at: fields.end, isType: false)
            content = .anonymous
        case .struct, .enum:
            let typeFields = RecordFields<Swift4_2Layout.ValueTypeDescriptor>(at: address)
            let firstLayoutWord = try image.uint32(at: typeFields.address(of: \.firstLayoutWord))
            let secondLayoutWord = try image.uint32(at: typeFields.address(of: \.secondLayoutWord))
            self.genericSignature = try genericSignature(at: typeFields.end, isType: true)
            content = try .type(TypeDescriptor(
                at: address,
                flags: kindSpecificFlags,
                kind: flags.kind == .struct
                    ? .structure(fieldCount: firstLayoutWord, fieldOffsetVectorOffset: secondLayoutWord)
                    : .enumeration(payloadCaseCountAndPayloadSizeOffset: firstLayoutWord, emptyCaseCount: secondLayoutWord),
                in: image
            ))
        case .class:
            let typeFields = RecordFields<Swift4_2Layout.ClassDescriptor>(at: address)
            let signature = try genericSignature(at: typeFields.end, isType: true)
            self.genericSignature = signature
            content = try .type(TypeDescriptor(
                at: address,
                flags: kindSpecificFlags,
                kind: .class(ClassDescriptor(typeFields, flags: kindSpecificFlags, trailingAddress: signature?.end ?? typeFields.end, in: image)),
                in: image
            ))
        case .protocol, .opaqueType, .typeLast, .unknown:
            throw UnreadableRecordError(reason: "\(flags.rawValue & 0x1F) is no kind of context Swift 4.2 has")
        }

        parent = try Self.parent(at: fields.address(of: \.parent), in: image)
        if case .none = parent {
            throw UnreadableRecordError(reason: "it does not say what it is declared in")
        }
    }

    /// The context the reference at `address` leads to, for a context the one
    /// it is declared in.
    static func parent(at address: UInt64, in image: LegacyImage) throws -> Parent {
        guard let reference = try image.relativeReference(at: address, flagMask: LegacyImage.RelativeReference.indirectFlag) else {
            return .none
        }
        guard reference.isIndirect else {
            return .context(reference.target)
        }
        guard reference.target.isMultiple(of: 4) else {
            throw UnreadableRecordError(reason: "what it is declared in is behind a pointer at \(reference.target.hexadecimalDescription), which is not aligned")
        }
        return switch try image.pointerSlot(at: reference.target) {
        case .null: .none
        case .address(let contextAddress): .context(contextAddress)
        case .symbol: .externalSlot(reference.target)
        }
    }

    fileprivate static func name(referredToAt address: UInt64, in image: LegacyImage) throws -> (string: String, address: UInt64, byteCount: Int) {
        guard let nameAddress = try image.relativeTarget(at: address) else {
            throw UnreadableRecordError(reason: "it has no name")
        }
        let bytes = try image.nullTerminatedBytes(at: nameAddress)
        guard !bytes.isEmpty else {
            throw UnreadableRecordError(reason: "its name is empty")
        }
        return (String(decoding: bytes, as: UTF8.self), nameAddress, bytes.count)
    }
}

extension Swift4_2Context.GenericSignature {
    fileprivate init(at address: UInt64, isType: Bool, in image: LegacyImage) throws {
        let headerAddress: UInt64
        if isType {
            let typeHeader = RecordFields<Swift4_2Layout.TypeGenericSignatureHeader>(at: address)
            instantiationCache = try image.relativeTarget(at: typeHeader.address(of: \.instantiationCache))
            instantiationPattern = try image.relativeTarget(at: typeHeader.address(of: \.instantiationPattern))
            headerAddress = typeHeader.address(of: \.signature)
        } else {
            instantiationCache = nil
            instantiationPattern = nil
            headerAddress = address
        }

        let header = RecordFields<Swift4_2Layout.GenericSignatureHeader>(at: headerAddress)
        let parameterCount = try Int(image.uint16(at: header.address(of: \.parameterCount)))
        let requirementCount = try Int(image.uint16(at: header.address(of: \.requirementCount)))
        let keyArgumentCount = try image.uint16(at: header.address(of: \.keyArgumentCount))
        let extraArgumentCount = try image.uint16(at: header.address(of: \.extraArgumentCount))
        let (argumentCount, overflow) = keyArgumentCount.addingReportingOverflow(extraArgumentCount)
        guard !overflow else {
            throw UnreadableRecordError(reason: "its generic signature has more arguments than a type can have")
        }
        self.argumentCount = argumentCount

        parameters = try parameterCount == 0 ? [] : image.bytes(at: header.end, count: parameterCount).map { Swift4_2GenericParameterFlags(rawValue: $0) }
        guard parameters.allSatisfy({ $0.kind == GenericParamKind.type.rawValue }) else {
            throw UnreadableRecordError(reason: "its generic signature has a parameter that is no type")
        }
        let requirementsAddress = header.end + UInt64((parameterCount + 3) & ~3)
        let requirementSize = RecordFields<Swift4_2Layout.GenericRequirement>.size
        requirementAddresses = try image.recordAddresses(at: requirementsAddress, count: requirementCount, stride: requirementSize)
        end = requirementsAddress + UInt64(requirementCount * requirementSize)
    }
}

extension Swift4_2Context.TypeDescriptor {
    fileprivate init(at address: UInt64, flags: Swift4_2TypeDescriptorFlags, kind: Kind, in image: LegacyImage) throws {
        // A class begins with the same fields.
        let fields = RecordFields<Swift4_2Layout.ValueTypeDescriptor>(at: address)
        let name = try Swift4_2Context.name(referredToAt: fields.address(of: \.name), in: image)
        self.flags = flags
        self.name = name.string
        relatedEntityName = try flags.isSynthesizedRelatedEntity ? image.string(at: name.address + UInt64(name.byteCount) + 1) : nil
        accessFunction = try image.relativeTarget(at: fields.address(of: \.accessFunction))
        self.kind = kind
    }
}

extension Swift4_2Context.ClassDescriptor {
    fileprivate init(_ fields: RecordFields<Swift4_2Layout.ClassDescriptor>, flags: Swift4_2TypeDescriptorFlags, trailingAddress: UInt64, in image: LegacyImage) throws {
        superclass = try Self.superclass(at: fields.address(of: \.superclass), kind: flags.superclassReferenceKind, in: image)
        let boundsFieldAddress = fields.address(of: \.negativeSizeInWordsOrBounds)
        boundsAddress = try flags.hasResilientSuperclass ? image.relativeTarget(at: boundsFieldAddress) : nil
        negativeSizeInWords = try flags.hasResilientSuperclass ? 0 : image.uint32(at: boundsFieldAddress)
        positiveSizeInWords = try image.uint32(at: fields.address(of: \.positiveSizeInWords))
        immediateMemberCount = try image.uint32(at: fields.address(of: \.immediateMemberCount))
        fieldCount = try image.uint32(at: fields.address(of: \.fieldCount))
        fieldOffsetVectorOffset = try image.uint32(at: fields.address(of: \.fieldOffsetVectorOffset))
        vTable = try flags.hasVTable ? Self.vTable(at: trailingAddress, in: image) : nil
    }

    private static func vTable(at address: UInt64, in image: LegacyImage) throws -> ClassSpecification.VTable {
        let header = RecordFields<Swift4_2Layout.VTableHeader>(at: address)
        let methodCount = try Int(image.uint32(at: header.address(of: \.methodCount)))
        let methodAddresses = try image.recordAddresses(at: header.end, count: methodCount, stride: RecordFields<Swift4_2Layout.Method>.size)
        return ClassSpecification.VTable(
            offsetInWords: try image.uint32(at: header.address(of: \.offsetInWords)),
            methods: try methodAddresses.map { methodAddress in
                let method = RecordFields<Swift4_2Layout.Method>(at: methodAddress)
                // The flags mean what they mean in Swift 5, except that kind 4
                // was `materializeForSet`, which became `modify`.
                return ClassSpecification.Method(
                    flags: MethodDescriptorFlags(rawValue: try image.uint32(at: method.address(of: \.flags))),
                    implementation: try image.relativeTarget(at: method.address(of: \.implementation))
                )
            }
        )
    }

    private static func superclass(at address: UInt64, kind: UInt8, in image: LegacyImage) throws -> Superclass? {
        guard let target = try image.relativeTarget(at: address) else { return nil }
        switch TypeReferenceKind(rawValue: kind) {
        case .directTypeDescriptor:
            return .context(target)
        case .indirectTypeDescriptor:
            switch try image.pointerSlot(at: target) {
            case .address(let contextAddress): return .slot(target, context: contextAddress)
            case .symbol: return .externalSlot(target)
            case .null: throw UnreadableRecordError(reason: "its superclass is behind a null pointer")
            }
        case .indirectObjCClass:
            return try .objectiveCClass(name: objectiveCClassName(inSlotAt: target, of: image), slot: target)
        case .directObjCClassName, nil:
            throw UnreadableRecordError(reason: "it refers to its superclass in a way Swift 4.2 does not have, \(kind)")
        }
    }

    private static func objectiveCClassName(inSlotAt slot: UInt64, of image: LegacyImage) throws -> String {
        switch try image.pointerSlot(at: slot) {
        case .symbol(let symbolName):
            let classSymbolPrefix = "_OBJC_CLASS_$_"
            guard symbolName.hasPrefix(classSymbolPrefix) else {
                throw UnreadableRecordError(reason: "its superclass is the symbol \(symbolName), which is no Objective-C class")
            }
            return String(symbolName.dropFirst(classSymbolPrefix.count))
        case .address(let classAddress):
            return try objectiveCClassName(at: classAddress, in: image)
        case .null:
            throw UnreadableRecordError(reason: "its superclass is behind a null pointer")
        }
    }

    /// The name of a class of this image, a superclass: `class_t`, whose data
    /// word leads to `class_ro_t` and has flags in its low bits.
    static func objectiveCClassName(at classAddress: UInt64, in image: LegacyImage) throws -> String {
        let classFields = RecordFields<ClassMetadataObjCInterop.Layout>(at: classAddress)
        let dataFlags: UInt64 = 0b111
        let dataAddress = try image.uint64(at: classFields.address(of: \.data)) & ~dataFlags
        let nameOffsetInData: UInt64 = 24
        guard image.contains(dataAddress), case .address(let nameAddress) = try image.pointerSlot(at: dataAddress + nameOffsetInData) else {
            throw UnreadableRecordError(reason: "its superclass, the Objective-C class at \(classAddress.hexadecimalDescription), has no name")
        }
        return try image.string(at: nameAddress)
    }
}
