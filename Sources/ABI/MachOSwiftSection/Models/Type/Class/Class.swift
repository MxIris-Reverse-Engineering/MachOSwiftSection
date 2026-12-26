import Foundation
import MachOKit
import MachOBase

// template <typename Runtime>
// class swift_ptrauth_struct_context_descriptor(ClassDescriptor)
//    TargetClassDescriptor final
//    : public TargetTypeContextDescriptor<Runtime>,
//      public TrailingGenericContextObjects<TargetClassDescriptor<Runtime>,
//                              TargetTypeGenericContextDescriptorHeader,
//                              additional trailing objects:
//                              TargetResilientSuperclass<Runtime>,
//                              TargetForeignMetadataInitialization<Runtime>,
//                              TargetSingletonMetadataInitialization<Runtime>,
//                              TargetVTableDescriptorHeader<Runtime>,
//                              TargetMethodDescriptor<Runtime>,
//                              TargetOverrideTableHeader<Runtime>,
//                              TargetMethodOverrideDescriptor<Runtime>,
//                              TargetObjCResilientClassStubInfo<Runtime>,
//                              TargetCanonicalSpecializedMetadatasListCount<Runtime>,
//                              TargetCanonicalSpecializedMetadatasListEntry<Runtime>,
//                              TargetCanonicalSpecializedMetadataAccessorsListEntry<Runtime>,
//                              TargetCanonicalSpecializedMetadatasCachingOnceToken<Runtime>,
//                              InvertibleProtocolSet,
//                              TargetSingletonMetadataPointer<Runtime>,
//                              TargetMethodDefaultOverrideTableHeader<Runtime>,
//                              TargetMethodDefaultOverrideDescriptor<Runtime>>

public struct Class: TopLevelType, ContextProtocol {
    public let descriptor: ClassDescriptor
    public private(set) var genericContext: TypeGenericContext?
    public private(set) var resilientSuperclass: ResilientSuperclass?
    public private(set) var foreignMetadataInitialization: ForeignMetadataInitialization?
    public private(set) var singletonMetadataInitialization: SingletonMetadataInitialization?
    public private(set) var vTableDescriptorHeader: VTableDescriptorHeader?
    public private(set) var methodDescriptors: [MethodDescriptor] = []
    public private(set) var overrideTableHeader: OverrideTableHeader?
    public private(set) var methodOverrideDescriptors: [MethodOverrideDescriptor] = []
    public private(set) var objcResilientClassStubInfo: ObjCResilientClassStubInfo?
    public private(set) var canonicalSpecializedMetadatasListCount: CanonicalSpecializedMetadatasListCount?
    public private(set) var canonicalSpecializedMetadatas: [CanonicalSpecializedMetadatasListEntry] = []
    public private(set) var canonicalSpecializedMetadataAccessors: [CanonicalSpecializedMetadataAccessorsListEntry] = []
    public private(set) var canonicalSpecializedMetadatasCachingOnceToken: CanonicalSpecializedMetadatasCachingOnceToken?
    public private(set) var invertibleProtocolSet: InvertibleProtocolSet?
    public private(set) var singletonMetadataPointer: SingletonMetadataPointer?
    public private(set) var methodDefaultOverrideTableHeader: MethodDefaultOverrideTableHeader?
    public private(set) var methodDefaultOverrideDescriptors: [MethodDefaultOverrideDescriptor] = []
}

// MARK: - ReadingContext Support

extension Class {
    public init(descriptor: ClassDescriptor, in context: some ReadingContext) throws {
        self.descriptor = descriptor
        let genericContext = try descriptor.typeGenericContext(in: context)
        self.genericContext = genericContext
        var currentOffset = descriptor.offset + descriptor.layoutSize
        if let genericContext {
            currentOffset += genericContext.size
        }
        try initialize(descriptor: descriptor, currentOffset: &currentOffset, in: context)
    }

    private mutating func initialize(descriptor: ClassDescriptor, currentOffset: inout Int, in context: some ReadingContext) throws {
        if descriptor.hasResilientSuperclass {
            let resilientSuperclass: ResilientSuperclass = try context.readWrapperElement(at: try context.addressFromOffset(currentOffset))
            self.resilientSuperclass = resilientSuperclass
            currentOffset.offset(of: ResilientSuperclass.self)
        } else {
            self.resilientSuperclass = nil
        }

        if descriptor.hasForeignMetadataInitialization {
            let foreignMetadataInitialization: ForeignMetadataInitialization = try context.readWrapperElement(at: try context.addressFromOffset(currentOffset))
            self.foreignMetadataInitialization = foreignMetadataInitialization
            currentOffset.offset(of: ForeignMetadataInitialization.self)
        } else {
            self.foreignMetadataInitialization = nil
        }

        if descriptor.hasSingletonMetadataInitialization {
            let singletonMetadataInitialization: SingletonMetadataInitialization = try context.readWrapperElement(at: try context.addressFromOffset(currentOffset))
            self.singletonMetadataInitialization = singletonMetadataInitialization
            currentOffset.offset(of: SingletonMetadataInitialization.self)
        } else {
            self.singletonMetadataInitialization = nil
        }

        if descriptor.hasVTable {
            let vTableDescriptorHeader: VTableDescriptorHeader = try context.readWrapperElement(at: try context.addressFromOffset(currentOffset))
            self.vTableDescriptorHeader = vTableDescriptorHeader
            currentOffset.offset(of: VTableDescriptorHeader.self)
            let methodDescriptors: [MethodDescriptor] = try context.readWrapperElements(at: try context.addressFromOffset(currentOffset), numberOfElements: vTableDescriptorHeader.vTableSize.cast())
            self.methodDescriptors = methodDescriptors
            currentOffset.offset(of: MethodDescriptor.self, numbersOfElements: vTableDescriptorHeader.vTableSize.cast())
        } else {
            self.vTableDescriptorHeader = nil
            self.methodDescriptors = []
        }

        if descriptor.hasOverrideTable {
            let overrideTableHeader: OverrideTableHeader = try context.readWrapperElement(at: try context.addressFromOffset(currentOffset))
            self.overrideTableHeader = overrideTableHeader
            currentOffset.offset(of: OverrideTableHeader.self)
            let methodOverrideDescriptors: [MethodOverrideDescriptor] = try context.readWrapperElements(at: try context.addressFromOffset(currentOffset), numberOfElements: overrideTableHeader.numEntries.cast())
            self.methodOverrideDescriptors = methodOverrideDescriptors
            currentOffset.offset(of: MethodOverrideDescriptor.self, numbersOfElements: overrideTableHeader.numEntries.cast())
        } else {
            self.overrideTableHeader = nil
            self.methodOverrideDescriptors = []
        }

        if descriptor.hasObjCResilientClassStub {
            let objcResilientClassStubInfo: ObjCResilientClassStubInfo = try context.readWrapperElement(at: try context.addressFromOffset(currentOffset))
            self.objcResilientClassStubInfo = objcResilientClassStubInfo
            currentOffset.offset(of: ObjCResilientClassStubInfo.self)
        } else {
            self.objcResilientClassStubInfo = nil
        }

        if descriptor.hasCanonicalMetadataPrespecializations {
            let count: CanonicalSpecializedMetadatasListCount = try context.readElement(at: try context.addressFromOffset(currentOffset))
            self.canonicalSpecializedMetadatasListCount = count
            currentOffset.offset(of: CanonicalSpecializedMetadatasListCount.self)
            let countValue = count.rawValue
            let canonicalSpecializedMetadatas: [CanonicalSpecializedMetadatasListEntry] = try context.readWrapperElements(at: try context.addressFromOffset(currentOffset), numberOfElements: countValue.cast())
            self.canonicalSpecializedMetadatas = canonicalSpecializedMetadatas
            currentOffset.offset(of: CanonicalSpecializedMetadatasListEntry.self, numbersOfElements: countValue.cast())
            let canonicalSpecializedMetadataAccessors: [CanonicalSpecializedMetadataAccessorsListEntry] = try context.readWrapperElements(at: try context.addressFromOffset(currentOffset), numberOfElements: countValue.cast())
            self.canonicalSpecializedMetadataAccessors = canonicalSpecializedMetadataAccessors
            currentOffset.offset(of: CanonicalSpecializedMetadataAccessorsListEntry.self, numbersOfElements: countValue.cast())
            let canonicalSpecializedMetadatasCachingOnceToken: CanonicalSpecializedMetadatasCachingOnceToken = try context.readWrapperElement(at: try context.addressFromOffset(currentOffset))
            self.canonicalSpecializedMetadatasCachingOnceToken = canonicalSpecializedMetadatasCachingOnceToken
            currentOffset.offset(of: CanonicalSpecializedMetadatasCachingOnceToken.self)
        } else {
            self.canonicalSpecializedMetadatasListCount = nil
            self.canonicalSpecializedMetadatas = []
            self.canonicalSpecializedMetadataAccessors = []
            self.canonicalSpecializedMetadatasCachingOnceToken = nil
        }

        if descriptor.flags.contains(.hasInvertibleProtocols) {
            let invertibleProtocolSet: InvertibleProtocolSet = try context.readElement(at: try context.addressFromOffset(currentOffset))
            self.invertibleProtocolSet = invertibleProtocolSet
            currentOffset.offset(of: InvertibleProtocolSet.self)
        } else {
            self.invertibleProtocolSet = nil
        }

        if descriptor.hasSingletonMetadataPointer {
            let singletonMetadataPointer: SingletonMetadataPointer = try context.readWrapperElement(at: try context.addressFromOffset(currentOffset))
            self.singletonMetadataPointer = singletonMetadataPointer
            currentOffset.offset(of: SingletonMetadataPointer.self)
        } else {
            self.singletonMetadataPointer = nil
        }

        if descriptor.hasDefaultOverrideTable {
            let methodDefaultOverrideTableHeader: MethodDefaultOverrideTableHeader = try context.readWrapperElement(at: try context.addressFromOffset(currentOffset))
            self.methodDefaultOverrideTableHeader = methodDefaultOverrideTableHeader
            currentOffset.offset(of: MethodDefaultOverrideTableHeader.self)
            let methodDefaultOverrideDescriptors: [MethodDefaultOverrideDescriptor] = try context.readWrapperElements(at: try context.addressFromOffset(currentOffset), numberOfElements: methodDefaultOverrideTableHeader.numEntries.cast())
            self.methodDefaultOverrideDescriptors = methodDefaultOverrideDescriptors
            currentOffset.offset(of: MethodDefaultOverrideDescriptor.self, numbersOfElements: methodDefaultOverrideTableHeader.numEntries.cast())
        } else {
            self.methodDefaultOverrideTableHeader = nil
            self.methodDefaultOverrideDescriptors = []
        }
    }
}

// MARK: - Metadata extent

extension Class {
    /// How far a class's metadata reaches on both sides of its address point,
    /// and where the class's own members start in it, all in words.
    struct MetadataExtent: Equatable {
        var negativeSize: Int
        var positiveSize: Int
        var immediateMembersOffset: Int

        /// The metadata of a Swift class with no superclass and no members.
        static var rootClass: MetadataExtent {
            let headerSize = ClassMetadataObjCInterop.HeaderType.layoutSize / MemoryLayout<StoredPointer>.size
            let totalSize = FullMetadata<ClassMetadataObjCInterop>.layoutSize / MemoryLayout<StoredPointer>.size
            return MetadataExtent(negativeSize: headerSize, positiveSize: totalSize - headerSize, immediateMembersOffset: totalSize - headerSize)
        }

        /// The extent of a subclass adding `memberCount` words, in front of
        /// the address point or behind what is there.
        func extended(byMemberCount memberCount: Int, areNegative: Bool) -> MetadataExtent {
            areNegative
                ? MetadataExtent(negativeSize: negativeSize + memberCount, positiveSize: positiveSize, immediateMembersOffset: -(negativeSize + memberCount))
                : MetadataExtent(negativeSize: negativeSize, positiveSize: positiveSize + memberCount, immediateMembersOffset: positiveSize)
        }
    }

    /// Superclasses followed before giving up: a chain no compiler emits
    /// leads back into itself.
    private static let maximumSuperclassChainLength = 256

    /// Where the class's own members start in its metadata, in words from the
    /// address point, or `nil` when a superclass on the way cannot be read —
    /// another image's, seen from a file that holds its name alone.
    ///
    /// Under a resilient superclass the descriptor does not say; the sum is
    /// the runtime's (`computeMetadataBoundsFromSuperclass`), made from the
    /// descriptors rather than read from where the runtime leaves it. That
    /// word is empty until the class is first used, and the answer would
    /// change in the middle of a process.
    package func immediateMembersOffsetInWords(in context: some ReadingContext) -> Int? {
        metadataExtent(in: context, remainingSuperclassCount: Self.maximumSuperclassChainLength)?.immediateMembersOffset
    }

    private func metadataExtent(in context: some ReadingContext, remainingSuperclassCount: Int) -> MetadataExtent? {
        guard descriptor.hasResilientSuperclass else {
            return MetadataExtent(
                negativeSize: Int(descriptor.layout.metadataNegativeSizeInWordsOrResilientMetadataBounds),
                positiveSize: Int(descriptor.layout.metadataPositiveSizeInWordsOrExtraClassFlags),
                immediateMembersOffset: Int(descriptor.nonResilientImmediateMembersOffset)
            )
        }
        guard remainingSuperclassCount > 0, let resilientSuperclass, let referenceKind = descriptor.resilientSuperclassReferenceKind else { return nil }
        if resilientSuperclass.layout.superclass.relativeOffset == 0 {
            return MetadataExtent.rootClass.extended(byMemberCount: Int(descriptor.numImmediateMembers), areNegative: descriptor.areImmediateMembersNegative)
        }
        let superclassReference = try? TypeReference.forKind(referenceKind, at: resilientSuperclass.layout.superclass.relativeOffset)
            .resolve(at: resilientSuperclass.offset(of: \.superclass), in: context)
        let superclassContext: ContextDescriptorWrapper?
        switch superclassReference {
        case .directTypeDescriptor(let descriptor): superclassContext = descriptor
        case .indirectTypeDescriptor(let descriptor): superclassContext = descriptor?.resolved
        // An Objective-C class says nothing here about being a Swift one too.
        case .directObjCClassName, .indirectObjCClass, nil: superclassContext = nil
        }
        guard case .type(.class(let superclassDescriptor))? = superclassContext,
              let superclass = try? Class(descriptor: superclassDescriptor, in: context),
              let superclassExtent = superclass.metadataExtent(in: context, remainingSuperclassCount: remainingSuperclassCount - 1)
        else { return nil }
        return superclassExtent.extended(byMemberCount: Int(descriptor.numImmediateMembers), areNegative: descriptor.areImmediateMembersNegative)
    }
}
