import Foundation
import MachOKit
import MachOFoundation
@testable import MachOSwiftSection

extension ABIRecordWalker {
    /// A struct, enum or class descriptor as the image lists it: the
    /// wrapper's projections, the record of its own kind, the members every
    /// type descriptor shares, the type assembled with its trailing objects
    /// (`TypeContextWrapper`), and the `__swift5_types` record pointing at it.
    func describe(_ wrapper: TypeContextDescriptorWrapper) -> ABIRecord {
        makeRecord("TypeContextDescriptorWrapper", at: wrapper.contextDescriptor.offset) { record in
            record.described("case") { Self.caseName(of: wrapper) }
            record.position("contextDescriptor") { wrapper.contextDescriptor.offset }
            record.position("namedContextDescriptor") { wrapper.namedContextDescriptor.offset }
            record.position("typeContextDescriptor") { wrapper.typeContextDescriptor.offset }
            record.field("parent") {
                referenceValue(try wrapper.parent(in: context)) { $0.contextDescriptor.offset }
            }
            record.position("genericContext") { try wrapper.genericContext(in: context)?.offset }
            record.position("typeGenericContext") { try wrapper.typeGenericContext(in: context)?.offset }
            record.position("asContextDescriptorWrapper") { wrapper.asContextDescriptorWrapper.contextDescriptor.offset }
            record.position("resolve") { () throws -> Int in
                let resolved: TypeContextDescriptorWrapper = try TypeContextDescriptorWrapper.resolve(
                    at: try context.addressFromOffset(wrapper.contextDescriptor.offset),
                    in: context
                )
                return resolved.contextDescriptor.offset
            }
            record.position("resolve as optional") { () throws -> Int? in
                let resolved: TypeContextDescriptorWrapper? = try TypeContextDescriptorWrapper.resolve(
                    at: try context.addressFromOffset(wrapper.contextDescriptor.offset),
                    in: context
                )
                return resolved?.contextDescriptor.offset
            }
            record.position("asPointerWrapper (in process)") { () throws -> Int in
                let image = try requiredLoadedImage()
                return positionInLoadedImage(ofPointerWrapperOffset: wrapper.asPointerWrapper(in: image).contextDescriptor.offset, in: image)
            }
            record.child {
                switch wrapper {
                case .struct(let descriptor): return describe(descriptor)
                case .enum(let descriptor): return describe(descriptor)
                case .class(let descriptor): return describe(descriptor)
                }
            }
            record.child {
                switch wrapper {
                case .struct(let descriptor): return describe(ValueTypeDescriptorWrapper.struct(descriptor))
                case .enum(let descriptor): return describe(ValueTypeDescriptorWrapper.enum(descriptor))
                case .class: return nil
                }
            }
            record.child {
                let descriptor: TypeContextDescriptor = try context.readWrapperElement(
                    at: try context.addressFromOffset(wrapper.contextDescriptor.offset)
                )
                return describe(descriptor)
            }
            record.child { describeTypeContextDescriptorProtocol(wrapper.typeContextDescriptor, of: wrapper) }
            record.child {
                let image = try requiredLoadedImage()
                return describeTypeContextDescriptorInProcess(wrapper.typeContextDescriptor.asPointerWrapper(in: image))
            }
            record.child { describe(try TypeContextWrapper.forTypeContextDescriptorWrapper(wrapper, in: context)) }
            record.children { try describeTypeMetadataRecords(targetingDescriptorAt: wrapper.contextDescriptor.offset) }
        }
    }

    /// A struct or enum descriptor through the value-type wrapper.
    func describe(_ wrapper: ValueTypeDescriptorWrapper) -> ABIRecord {
        makeRecord("ValueTypeDescriptorWrapper", at: wrapper.contextDescriptor.offset) { record in
            record.position("contextDescriptor") { wrapper.contextDescriptor.offset }
            record.position("namedContextDescriptor") { wrapper.namedContextDescriptor.offset }
            record.position("typeContextDescriptor") { wrapper.typeContextDescriptor.offset }
            record.field("parent") {
                referenceValue(try wrapper.parent(in: context)) { $0.contextDescriptor.offset }
            }
            record.position("genericContext") { try wrapper.genericContext(in: context)?.offset }
            record.position("asTypeContextDescriptorWrapper") { wrapper.asTypeContextDescriptorWrapper.contextDescriptor.offset }
            record.position("asContextDescriptorWrapper") { wrapper.asContextDescriptorWrapper.contextDescriptor.offset }
            record.position("resolve") { () throws -> Int in
                let resolved: ValueTypeDescriptorWrapper = try ValueTypeDescriptorWrapper.resolve(
                    at: try context.addressFromOffset(wrapper.contextDescriptor.offset),
                    in: context
                )
                return resolved.contextDescriptor.offset
            }
            record.position("resolve as optional") { () throws -> Int? in
                let resolved: ValueTypeDescriptorWrapper? = try ValueTypeDescriptorWrapper.resolve(
                    at: try context.addressFromOffset(wrapper.contextDescriptor.offset),
                    in: context
                )
                return resolved?.contextDescriptor.offset
            }
        }
    }

    /// A type descriptor read as the kind-agnostic `TypeContextDescriptor`,
    /// and the kind-specific descriptor it reads itself as.
    func describe(_ descriptor: TypeContextDescriptor) -> ABIRecord {
        makeRecord("TypeContextDescriptor", at: descriptor.offset) { record in
            record.position("offset") { descriptor.offset }
            record.layout { descriptor.layout }
            record.position("structDescriptor") { try descriptor.structDescriptor(in: context)?.offset }
            record.position("enumDescriptor") { try descriptor.enumDescriptor(in: context)?.offset }
            record.position("classDescriptor") { try descriptor.classDescriptor(in: context)?.offset }
        }
    }

    /// The members every struct, enum and class descriptor shares
    /// (`TypeContextDescriptorProtocol`), the type flags, and the generic
    /// context with its instantiation pattern.
    func describeTypeContextDescriptorProtocol(
        _ descriptor: some TypeContextDescriptorProtocol,
        of wrapper: TypeContextDescriptorWrapper
    ) -> ABIRecord {
        makeRecord("TypeContextDescriptorProtocol", at: descriptor.offset) { record in
            record.value("hasSingletonMetadataInitialization") { descriptor.hasSingletonMetadataInitialization }
            record.value("hasForeignMetadataInitialization") { descriptor.hasForeignMetadataInitialization }
            record.value("hasImportInfo") { descriptor.hasImportInfo }
            record.value("hasCanonicalMetadataPrespecializationsOrSingletonMetadataPointer") {
                descriptor.hasCanonicalMetadataPrespecializationsOrSingletonMetadataPointer
            }
            record.value("hasLayoutString") { descriptor.hasLayoutString }
            record.value("hasCanonicalMetadataPrespecializations") { descriptor.hasCanonicalMetadataPrespecializations }
            record.value("hasSingletonMetadataPointer") { descriptor.hasSingletonMetadataPointer }
            record.position("fieldDescriptor") { try descriptor.fieldDescriptor(in: context).offset }
            record.position("genericContext") { try descriptor.genericContext(in: context)?.offset }
            record.field("typeImportInfo") {
                guard let importInfo = try descriptor.typeImportInfo(in: context) else { return .absent }
                return .list([
                    importInfo.abiName.abiRecordValue,
                    importInfo.symbolNamespace.abiRecordValue,
                    importInfo.relatedEntityName.abiRecordValue,
                ])
            }
            record.child {
                try descriptor.layout.flags.kindSpecificFlags?.typeFlags.map { describe($0) }
            }
            record.child {
                guard let genericContext = try descriptor.typeGenericContext(in: context) else { return nil }
                return describe(genericContext)
            }
            record.child {
                guard let genericContext = try descriptor.typeGenericContext(in: context) else { return nil }
                return describe(genericContext.header, of: wrapper)
            }
        }
    }

    /// What a type descriptor reads only in this process: its pointer
    /// wrapper over the loaded fixture (`asPointerWrapper(in:)`) through
    /// `InProcessContext`. Both readers describe the loaded image here, so the
    /// record is the same for both.
    func describeTypeContextDescriptorInProcess(_ descriptor: some TypeContextDescriptorProtocol) -> ABIRecord {
        makeRecord("TypeContextDescriptorProtocol (in process)", at: nil) { record in
            record.value("metadataAccessorFunction") {
                try descriptor.metadataAccessorFunction(in: InProcessContext.shared) != nil
            }
        }
    }

    /// The type flags of a struct, enum or class descriptor.
    func describe(_ flags: TypeContextDescriptorFlags) -> ABIRecord {
        makeRecord("TypeContextDescriptorFlags", at: nil) { record in
            record.bits("rawValue") { flags.rawValue }
            record.value("init(rawValue:) round-trips") { TypeContextDescriptorFlags(rawValue: flags.rawValue) == flags }
            record.value("noMetadataInitialization") { flags.noMetadataInitialization }
            record.value("hasSingletonMetadataInitialization") { flags.hasSingletonMetadataInitialization }
            record.value("hasForeignMetadataInitialization") { flags.hasForeignMetadataInitialization }
            record.value("hasImportInfo") { flags.hasImportInfo }
            record.value("hasCanonicalMetadataPrespecializationsOrSingletonMetadataPointer") {
                flags.hasCanonicalMetadataPrespecializationsOrSingletonMetadataPointer
            }
            record.value("hasLayoutString") { flags.hasLayoutString }
            record.value("classHasDefaultOverrideTable") { flags.classHasDefaultOverrideTable }
            record.value("classIsActor") { flags.classIsActor }
            record.value("classIsDefaultActor") { flags.classIsDefaultActor }
            record.described("classResilientSuperclassReferenceKind") { flags.classResilientSuperclassReferenceKind }
            record.value("classAreImmdiateMembersNegative") { flags.classAreImmdiateMembersNegative }
            record.value("classHasResilientSuperclass") { flags.classHasResilientSuperclass }
            record.value("classHasOverrideTable") { flags.classHasOverrideTable }
            record.value("classHasVTable") { flags.classHasVTable }
        }
    }

    func describe(_ descriptor: StructDescriptor) -> ABIRecord {
        makeRecord("StructDescriptor", at: descriptor.offset) { record in
            record.position("offset") { descriptor.offset }
            record.layout { descriptor.layout }
        }
    }

    func describe(_ descriptor: EnumDescriptor) -> ABIRecord {
        makeRecord("EnumDescriptor", at: descriptor.offset) { record in
            record.position("offset") { descriptor.offset }
            record.layout { descriptor.layout }
            record.value("numberOfCases") { descriptor.numberOfCases }
            record.value("numberOfEmptyCases") { descriptor.numberOfEmptyCases }
            record.value("numberOfPayloadCases") { descriptor.numberOfPayloadCases }
            record.value("hasPayloadSizeOffset") { descriptor.hasPayloadSizeOffset }
            record.value("payloadSizeOffset") { descriptor.payloadSizeOffset }
            record.value("isSingleEmptyCaseOnly") { descriptor.isSingleEmptyCaseOnly }
            record.value("isSinglePayloadCaseOnly") { descriptor.isSinglePayloadCaseOnly }
            record.value("isSinglePayload") { descriptor.isSinglePayload }
            record.value("isMultiPayload") { descriptor.isMultiPayload }
            record.value("hasPayloadCases") { descriptor.hasPayloadCases }
        }
    }

    func describe(_ descriptor: ClassDescriptor) -> ABIRecord {
        makeRecord("ClassDescriptor", at: descriptor.offset) { record in
            record.position("offset") { descriptor.offset }
            // Field by field rather than `record.layout`: with a resilient
            // superclass the first metadata-size word is a relative pointer
            // to the bounds, whose raw value moves with the layout; it is
            // read below as `resilientMetadataBounds` instead.
            record.bits("layout.flags") { descriptor.layout.flags.rawValue }
            record.value("layout.metadataNegativeSizeInWordsOrResilientMetadataBounds") { () -> UInt32? in
                descriptor.hasResilientSuperclass ? nil : descriptor.layout.metadataNegativeSizeInWordsOrResilientMetadataBounds
            }
            record.value("layout.metadataPositiveSizeInWordsOrExtraClassFlags") { descriptor.layout.metadataPositiveSizeInWordsOrExtraClassFlags }
            record.value("layout.numImmediateMembers") { descriptor.layout.numImmediateMembers }
            record.value("layout.numFields") { descriptor.layout.numFields }
            record.value("layout.fieldOffsetVectorOffset") { descriptor.layout.fieldOffsetVectorOffset }
            record.described("resilientSuperclassReferenceKind") { descriptor.resilientSuperclassReferenceKind }
            record.value("hasFieldOffsetVector") { descriptor.hasFieldOffsetVector }
            record.value("hasDefaultOverrideTable") { descriptor.hasDefaultOverrideTable }
            record.value("isActor") { descriptor.isActor }
            record.value("isDefaultActor") { descriptor.isDefaultActor }
            record.value("hasVTable") { descriptor.hasVTable }
            record.value("hasOverrideTable") { descriptor.hasOverrideTable }
            record.value("hasResilientSuperclass") { descriptor.hasResilientSuperclass }
            record.value("areImmediateMembersNegative") { descriptor.areImmediateMembersNegative }
            record.value("immediateMemberSize") { descriptor.immediateMemberSize }
            record.value("nonResilientImmediateMembersOffset") { descriptor.nonResilientImmediateMembersOffset }
            record.value("hasObjCResilientClassStub") { descriptor.hasObjCResilientClassStub }
            // The first metadata-size word is a relative pointer to the
            // bounds only when the superclass is resilient; otherwise it is
            // a size, and resolving it would read an arbitrary place.
            record.position("resilientMetadataBounds") { () throws -> Int? in
                guard descriptor.hasResilientSuperclass else { return nil }
                return try descriptor.resilientMetadataBounds(in: context).offset
            }
            record.field("superclassTypeMangledName") {
                guard let mangledName = try descriptor.superclassTypeMangledName(in: context) else { return .absent }
                return .record(describe(mangledName))
            }
            record.child {
                guard descriptor.hasResilientSuperclass else { return nil }
                return describe(ExtraClassDescriptorFlags(rawValue: descriptor.layout.metadataPositiveSizeInWordsOrExtraClassFlags))
            }
        }
    }

    // MARK: - Assembled types

    /// A type assembled with its trailing objects, and its kind's record.
    func describe(_ wrapper: TypeContextWrapper) -> ABIRecord {
        makeRecord("TypeContextWrapper", at: wrapper.typeContextDescriptorWrapper.contextDescriptor.offset) { record in
            record.position("contextDescriptorWrapper") { wrapper.contextDescriptorWrapper.contextDescriptor.offset }
            record.position("typeContextDescriptorWrapper") { wrapper.typeContextDescriptorWrapper.contextDescriptor.offset }
            record.position("forTypeContextDescriptorWrapper") { () throws -> Int in
                try TypeContextWrapper.forTypeContextDescriptorWrapper(wrapper.typeContextDescriptorWrapper, in: context)
                    .typeContextDescriptorWrapper.contextDescriptor.offset
            }
            record.position("asPointerWrapper (in process)") { () throws -> Int in
                let image = try requiredLoadedImage()
                let pointerWrapper = try wrapper.asPointerWrapper(in: image)
                return positionInLoadedImage(ofPointerWrapperOffset: pointerWrapper.typeContextDescriptorWrapper.contextDescriptor.offset, in: image)
            }
            record.child {
                switch wrapper {
                case .struct(let structure): return describe(structure)
                case .enum(let enumeration): return describe(enumeration)
                case .class(let classType): return describe(classType)
                }
            }
        }
    }

    func describe(_ structure: Struct) -> ABIRecord {
        makeRecord("Struct", at: structure.descriptor.offset) { record in
            record.position("descriptor") { structure.descriptor.offset }
            record.position("genericContext") { structure.genericContext?.offset }
            record.field("invertibleProtocolSet") { Self.value(of: structure.invertibleProtocolSet) }
            record.value("init(descriptor:in:) reads the same trailing objects") {
                let rebuilt = try Struct(descriptor: structure.descriptor, in: context)
                return Self.trailingObjectOffsets(of: rebuilt) == Self.trailingObjectOffsets(of: structure)
            }
            record.child { structure.foreignMetadataInitialization.map { describe($0) } }
            record.child { structure.singletonMetadataInitialization.map { describe($0, resilientClassPatternIfResilient: false) } }
            record.child { structure.canonicalSpecializedMetadatasListCount.map { describe($0) } }
            record.children { structure.canonicalSpecializedMetadatas.map { describe($0) } }
            record.child { structure.canonicalSpecializedMetadatasCachingOnceToken.map { describe($0) } }
            record.child { structure.singletonMetadataPointer.map { describe($0) } }
        }
    }

    func describe(_ enumeration: Enum) -> ABIRecord {
        makeRecord("Enum", at: enumeration.descriptor.offset) { record in
            record.position("descriptor") { enumeration.descriptor.offset }
            record.position("genericContext") { enumeration.genericContext?.offset }
            record.field("invertibleProtocolSet") { Self.value(of: enumeration.invertibleProtocolSet) }
            record.value("init(descriptor:in:) reads the same trailing objects") {
                let rebuilt = try Enum(descriptor: enumeration.descriptor, in: context)
                return Self.trailingObjectOffsets(of: rebuilt) == Self.trailingObjectOffsets(of: enumeration)
            }
            record.child { enumeration.foreignMetadataInitialization.map { describe($0) } }
            record.child { enumeration.singletonMetadataInitialization.map { describe($0, resilientClassPatternIfResilient: false) } }
            record.child { enumeration.canonicalSpecializedMetadatasListCount.map { describe($0) } }
            record.children { enumeration.canonicalSpecializedMetadatas.map { describe($0) } }
            record.child { enumeration.canonicalSpecializedMetadatasCachingOnceToken.map { describe($0) } }
            record.child { enumeration.singletonMetadataPointer.map { describe($0) } }
        }
    }

    // MARK: - Helpers

    static func caseName(of wrapper: TypeContextDescriptorWrapper) -> String {
        switch wrapper {
        case .struct: return "struct"
        case .enum: return "enum"
        case .class: return "class"
        }
    }

    static func value(of invertibleProtocolSet: InvertibleProtocolSet?) -> ABIRecordValue {
        guard let invertibleProtocolSet else { return .absent }
        return .text("Copyable: \(invertibleProtocolSet.hasCopyable), Escapable: \(invertibleProtocolSet.hasEscapable)")
    }

    private static func trailingObjectOffsets(of structure: Struct) -> [Int?] {
        var offsets: [Int?] = [
            structure.genericContext?.offset,
            structure.foreignMetadataInitialization?.offset,
            structure.singletonMetadataInitialization?.offset,
            structure.canonicalSpecializedMetadatasCachingOnceToken?.offset,
            structure.singletonMetadataPointer?.offset,
        ]
        offsets.append(contentsOf: structure.canonicalSpecializedMetadatas.map(\.offset))
        return offsets
    }

    private static func trailingObjectOffsets(of enumeration: Enum) -> [Int?] {
        var offsets: [Int?] = [
            enumeration.genericContext?.offset,
            enumeration.foreignMetadataInitialization?.offset,
            enumeration.singletonMetadataInitialization?.offset,
            enumeration.canonicalSpecializedMetadatasCachingOnceToken?.offset,
            enumeration.singletonMetadataPointer?.offset,
        ]
        offsets.append(contentsOf: enumeration.canonicalSpecializedMetadatas.map(\.offset))
        return offsets
    }

    /// The fixture as this process loaded it: the image itself when walking
    /// it, the loaded image of the file otherwise.
    func requiredLoadedImage() throws -> MachOImage {
        if let image = machO.asMachOImage { return image }
        guard let file = machO.asMachOFile,
              let fileURL = file.url,
              let image = MachOImage(name: fileURL.deletingPathExtension().lastPathComponent)
        else { throw ABIRecordWalkerInProcessError.fixtureImageNotLoaded }
        return image
    }

    /// Where a record a pointer wrapper reads lies in the fixture: the
    /// wrapper's offset is the record's address in this process.
    func positionInLoadedImage(ofPointerWrapperOffset address: Int, in image: MachOImage) -> Int {
        address - Int(bitPattern: image.ptr)
    }
}

enum ABIRecordWalkerInProcessError: Error, CustomStringConvertible {
    case fixtureImageNotLoaded

    var description: String {
        "the fixture is not loaded in this process"
    }
}
