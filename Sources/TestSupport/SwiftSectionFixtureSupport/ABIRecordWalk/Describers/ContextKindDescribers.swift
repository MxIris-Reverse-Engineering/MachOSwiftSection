import Foundation
import MachOFoundation
import BinaryParseSupport
import MachOKit
@testable import MachOSwiftSection

extension ABIRecordWalker {
    /// The members every context descriptor shares (`ContextDescriptorProtocol`):
    /// its flags, parent, generic context, module, and — for a named
    /// context — its name.
    ///
    /// A type's generic context is described by its type's describer, an
    /// extension's, anonymous context's and opaque type's by their contexts;
    /// this record holds where it lies.
    func describeContextDescriptorProtocol(_ descriptor: some ContextDescriptorProtocol) -> ABIRecord {
        makeRecord("ContextDescriptorProtocol", at: descriptor.offset) { record in
            record.described("kind") { descriptor[dynamicMember: \ContextDescriptorFlags.kind] }
            record.value("flags") { describe(descriptor.layout.flags) }
            record.field("parent") {
                referenceValue(try descriptor.parent(in: context)) { $0.contextDescriptor.offset }
            }
            record.position("genericContext") { try descriptor.genericContext(in: context)?.offset }
            record.position("moduleContextDescriptor") { try descriptor.moduleContextDescriptor(in: context)?.offset }
            record.value("isCImportedContextDescriptor") { try descriptor.isCImportedContextDescriptor(in: context) }
            if let namedDescriptor = descriptor as? any NamedContextDescriptorProtocol {
                describeNamedContextDescriptorProtocol(namedDescriptor, into: &record)
            }
            record.value("contextDescriptor") {
                let contextDescriptor: ContextDescriptor = try context.readWrapperElement(at: context.addressFromOffset(descriptor.offset))
                return describe(contextDescriptor)
            }
        }
    }

    /// A context descriptor read as the shape every kind starts with.
    func describe(_ descriptor: ContextDescriptor) -> ABIRecord {
        makeRecord("ContextDescriptor", at: descriptor.offset) { record in
            record.position("offset") { descriptor.offset }
            record.layout { descriptor.layout }
        }
    }

    func describeNamedContextDescriptorProtocol(_ descriptor: some NamedContextDescriptorProtocol, into record: inout ABIRecordBuilder) {
        record.value("name") { try descriptor.name(in: context) }
        record.value("mangledName") { describe(try descriptor.mangledName(in: context)) }
    }

    /// The flag word, with its kind and kind-specific flags spelled out in
    /// the same record (`kind.description`, `kindSpecificFlags.typeFlags`).
    func describe(_ flags: ContextDescriptorFlags) -> ABIRecord {
        makeRecord("ContextDescriptorFlags", at: nil) { record in
            record.bits("rawValue") { flags.rawValue }
            describeContextDescriptorKind(flags.kind, into: &record)
            record.value("version") { flags.version }
            record.bits("kindSpecificFlagsRawValue") { flags.kindSpecificFlagsRawValue }
            if let kindSpecificFlags = flags.kindSpecificFlags {
                describeContextDescriptorKindSpecificFlags(kindSpecificFlags, into: &record)
            } else {
                record.field("kindSpecificFlags") { .absent }
            }
            record.value("hasInvertibleProtocols") { flags.hasInvertibleProtocols }
            record.value("isUnique") { flags.isUnique }
            record.value("isGeneric") { flags.isGeneric }
            record.value("initializedFromRawValueIsEqual") {
                ContextDescriptorFlags(rawValue: flags.rawValue).rawValue == flags.rawValue
                    && flags.contains(ContextDescriptorFlags.hasInvertibleProtocols) == flags.hasInvertibleProtocols
                    && flags.contains(ContextDescriptorFlags.isUnique) == flags.isUnique
                    && flags.contains(ContextDescriptorFlags.isGeneric) == flags.isGeneric
            }
        }
    }

    func describeContextDescriptorKind(_ kind: ContextDescriptorKind, into record: inout ABIRecordBuilder) {
        record.value("kind.description") { kind.description }
        record.value("kind.mangledType") { kind.mangledType }
        record.bits("kind.rawValue") { kind.rawValue }
    }

    /// Only the flags of the descriptor's own kind are spelled; the other
    /// two accessors answer `nil` for every descriptor.
    func describeContextDescriptorKindSpecificFlags(_ flags: ContextDescriptorKindSpecificFlags, into record: inout ABIRecordBuilder) {
        if flags.protocolFlags != nil {
            record.field("kindSpecificFlags.protocolFlags") { flags.protocolFlags.map { .bits(UInt64($0.rawValue)) } ?? .absent }
        }
        if flags.typeFlags != nil {
            record.field("kindSpecificFlags.typeFlags") { flags.typeFlags.map { .bits(UInt64($0.rawValue)) } ?? .absent }
        }
        if flags.anonymousFlags != nil {
            record.value("kindSpecificFlags.anonymousFlags") { flags.anonymousFlags.map { describe($0) } }
        }
    }

    // MARK: - Contexts the image lists nowhere

    /// The context descriptors `__swift5_types` does not list, each once:
    /// the modules, extensions and anonymous contexts that the listed
    /// descriptors — and the opaque types — are nested in, found through
    /// their parent chains, and the opaque types, found only through their
    /// `…MQ` symbols. A type or protocol met on a chain is left out: its own
    /// family lists it. The `.contextDescriptors` family describes these
    /// after the listed ones, so that every context kind has a record.
    func unlistedContextDescriptors(nestingListed listedDescriptors: [ContextDescriptorWrapper]) throws -> [ContextDescriptorWrapper] {
        var seenOffsets = Set(listedDescriptors.map(\.contextDescriptor.offset))
        var unlisted: [ContextDescriptorWrapper] = []
        func collect(_ wrapper: ContextDescriptorWrapper) {
            guard !wrapper.isType, !wrapper.isProtocol,
                  seenOffsets.insert(wrapper.contextDescriptor.offset).inserted
            else { return }
            unlisted.append(wrapper)
        }
        var opaqueTypes: [ContextDescriptorWrapper] = []
        for symbol in machO.symbols where symbol.nlist.flags?.stab == nil && symbol.name.hasPrefix("_$s") && symbol.name.hasSuffix("MQ") {
            let wrapper = try ContextDescriptorWrapper.resolve(at: context.addressFromOffset(symbol.offset), in: context) as ContextDescriptorWrapper
            if wrapper.isOpaqueType { opaqueTypes.append(wrapper) }
        }
        for descriptor in listedDescriptors + opaqueTypes {
            collect(descriptor)
            var parent = try descriptor.parent(in: context)?.resolved
            while let currentParent = parent {
                collect(currentParent)
                parent = try currentParent.parent(in: context)?.resolved
            }
        }
        return unlisted
    }

    // MARK: - Contexts

    /// A context built from its descriptor, with the members every context
    /// shares and the context of its own kind. Only the kinds without a
    /// describer of their own — extension, module, anonymous and opaque
    /// type — are built here; a type's or protocol's context is its own
    /// family's.
    func describe(_ wrapper: ContextWrapper) -> ABIRecord {
        makeRecord("ContextWrapper", at: wrapper.context.descriptor.offset) { record in
            record.field("parent") {
                referenceValue(try wrapper.parent(in: context)) { $0.context.descriptor.offset }
            }
            record.value("rebuiltFromItsDescriptorWrapper") {
                let descriptorWrapper = try ContextDescriptorWrapper.resolve(at: context.addressFromOffset(wrapper.context.descriptor.offset), in: context) as ContextDescriptorWrapper
                let rebuilt = try ContextWrapper.forContextDescriptorWrapper(descriptorWrapper, in: context)
                return rebuilt.context.descriptor.offset == wrapper.context.descriptor.offset
            }
            record.child { describeContextProtocol(wrapper.context) }
            record.child {
                switch wrapper {
                case .extension(let extensionContext):
                    return describe(extensionContext)
                case .module(let moduleContext):
                    return describe(moduleContext)
                case .anonymous(let anonymousContext):
                    return describe(anonymousContext)
                case .opaqueType(let opaqueType):
                    return describe(opaqueType)
                case .type,
                     .protocol:
                    return nil
                }
            }
        }
    }

    func describeContextProtocol(_ contextValue: some ContextProtocol) -> ABIRecord {
        makeRecord("ContextProtocol", at: contextValue.descriptor.offset) { record in
            record.field("parent") {
                referenceValue(try contextValue.parent(in: context)) { $0.context.descriptor.offset }
            }
        }
    }

    // MARK: - Module

    func describe(_ descriptor: ModuleContextDescriptor) -> ABIRecord {
        makeRecord("ModuleContextDescriptor", at: descriptor.offset) { record in
            record.position("offset") { descriptor.offset }
            record.layout { descriptor.layout }
            record.child { describe(try ContextWrapper.forContextDescriptorWrapper(.module(descriptor), in: context)) }
        }
    }

    func describe(_ moduleContext: ModuleContext) -> ABIRecord {
        makeRecord("ModuleContext", at: moduleContext.descriptor.offset) { record in
            record.position("descriptor") { moduleContext.descriptor.offset }
            record.value("name") { moduleContext.name }
            record.value("initializedAgainIsEqual") {
                try ModuleContext(descriptor: moduleContext.descriptor, in: context).name == moduleContext.name
            }
        }
    }

    // MARK: - Extension

    func describe(_ descriptor: ExtensionContextDescriptor) -> ABIRecord {
        makeRecord("ExtensionContextDescriptor", at: descriptor.offset) { record in
            record.position("offset") { descriptor.offset }
            record.layout { descriptor.layout }
            describeExtensionContextDescriptorProtocol(descriptor, into: &record)
            record.child { describe(try ContextWrapper.forContextDescriptorWrapper(.extension(descriptor), in: context)) }
        }
    }

    func describeExtensionContextDescriptorProtocol(_ descriptor: some ExtensionContextDescriptorProtocol, into record: inout ABIRecordBuilder) {
        record.value("extendedContext") { try descriptor.extendedContext(in: context).map { describe($0) } }
    }

    func describe(_ extensionContext: ExtensionContext) -> ABIRecord {
        makeRecord("ExtensionContext", at: extensionContext.descriptor.offset) { record in
            record.position("descriptor") { extensionContext.descriptor.offset }
            // The descriptor's record spells the name; this is the same read.
            record.value("extendedContextMangledNameIsTheDescriptors") {
                try extensionContext.extendedContextMangledName == extensionContext.descriptor.extendedContext(in: context)
            }
            record.value("genericContext") { extensionContext.genericContext.map { describe($0) } }
            record.value("initializedAgainIsEqual") {
                let initializedAgain = try ExtensionContext(descriptor: extensionContext.descriptor, in: context)
                return initializedAgain.extendedContextMangledName == extensionContext.extendedContextMangledName
                    && initializedAgain.genericContext?.offset == extensionContext.genericContext?.offset
                    && initializedAgain.genericContext?.size == extensionContext.genericContext?.size
            }
            record.child {
                try describeGenericContextInitializer(extensionContext.genericContext, of: extensionContext.descriptor)
            }
        }
    }

    // MARK: - Anonymous

    func describe(_ descriptor: AnonymousContextDescriptor) -> ABIRecord {
        makeRecord("AnonymousContextDescriptor", at: descriptor.offset) { record in
            record.position("offset") { descriptor.offset }
            record.layout { descriptor.layout }
            describeAnonymousContextDescriptorProtocol(descriptor, into: &record)
            record.child { describe(try ContextWrapper.forContextDescriptorWrapper(.anonymous(descriptor), in: context)) }
        }
    }

    func describeAnonymousContextDescriptorProtocol(_ descriptor: some AnonymousContextDescriptorProtocol, into record: inout ABIRecordBuilder) {
        record.value("hasMangledName") { descriptor.hasMangledName }
        record.value("mangledName") { try descriptor.mangledName(in: context).map { describe($0) } }
    }

    func describe(_ flags: AnonymousContextDescriptorFlags) -> ABIRecord {
        makeRecord("AnonymousContextDescriptorFlags", at: nil) { record in
            record.bits("rawValue") { flags.rawValue }
            record.value("hasMangledName") { flags.hasMangledName }
            record.value("initializedFromRawValueIsEqual") { AnonymousContextDescriptorFlags(rawValue: flags.rawValue).rawValue == flags.rawValue }
        }
    }

    func describe(_ anonymousContext: AnonymousContext) -> ABIRecord {
        makeRecord("AnonymousContext", at: anonymousContext.descriptor.offset) { record in
            record.position("descriptor") { anonymousContext.descriptor.offset }
            // The descriptor's record spells the name; this is the same read.
            record.value("mangledNameIsTheDescriptors") {
                try anonymousContext.mangledName == anonymousContext.descriptor.mangledName(in: context)
            }
            record.value("genericContext") { anonymousContext.genericContext.map { describe($0) } }
            record.value("initializedAgainIsEqual") {
                let initializedAgain = try AnonymousContext(descriptor: anonymousContext.descriptor, in: context)
                return initializedAgain.mangledName == anonymousContext.mangledName
                    && initializedAgain.genericContext?.offset == anonymousContext.genericContext?.offset
                    && initializedAgain.genericContext?.size == anonymousContext.genericContext?.size
            }
        }
    }

    // MARK: - Opaque type

    func describe(_ descriptor: OpaqueTypeDescriptor) -> ABIRecord {
        makeRecord("OpaqueTypeDescriptor", at: descriptor.offset) { record in
            record.position("offset") { descriptor.offset }
            record.layout { descriptor.layout }
            describeOpaqueTypeDescriptorProtocol(descriptor, into: &record)
            record.child { describe(try ContextWrapper.forContextDescriptorWrapper(.opaqueType(descriptor), in: context)) }
        }
    }

    func describeOpaqueTypeDescriptorProtocol(_ descriptor: some OpaqueTypeDescriptorProtocol, into record: inout ABIRecordBuilder) {
        record.value("numUnderlyingTypeArguments") { descriptor.numUnderlyingTypeArguments }
    }

    func describe(_ opaqueType: OpaqueType) -> ABIRecord {
        makeRecord("OpaqueType", at: opaqueType.descriptor.offset) { record in
            record.position("descriptor") { opaqueType.descriptor.offset }
            record.value("underlyingTypeArgumentMangledNames") { opaqueType.underlyingTypeArgumentMangledNames.map { describe($0) } }
            record.field("invertedProtocols") { opaqueType.invertedProtocols.map { .bits(UInt64($0.rawValue)) } ?? .absent }
            record.value("genericContext") { opaqueType.genericContext.map { describe($0) } }
            record.value("initializedAgainIsEqual") {
                let initializedAgain = try OpaqueType(descriptor: opaqueType.descriptor, in: context)
                return initializedAgain.underlyingTypeArgumentMangledNames == opaqueType.underlyingTypeArgumentMangledNames
                    && initializedAgain.invertedProtocols == opaqueType.invertedProtocols
                    && initializedAgain.genericContext?.offset == opaqueType.genericContext?.offset
                    && initializedAgain.genericContext?.size == opaqueType.genericContext?.size
            }
        }
    }
}
