import Foundation
import MachOKit
import MachOBase

@ResolvableLocatableLayoutWrapper
public struct ClassDescriptor: TypeContextDescriptorProtocol {
    public struct Layout: ClassDescriptorLayout {
        public let flags: ContextDescriptorFlags
        public let parent: RelativeContextPointer
        public let name: RelativeDirectPointer<String>
        public let accessFunctionPtr: RelativeDirectPointer<MetadataAccessorFunction>
        public let fieldDescriptor: RelativeDirectPointer<FieldDescriptor>
        public let superclassType: RelativeDirectPointer<MangledName?>
        public let metadataNegativeSizeInWordsOrResilientMetadataBounds: UInt32
        public let metadataPositiveSizeInWordsOrExtraClassFlags: UInt32
        public let numImmediateMembers: UInt32
        public let numFields: UInt32
        public let fieldOffsetVectorOffset: UInt32
    }
}

extension ClassDescriptor {
    public var resilientSuperclassReferenceKind: TypeReferenceKind? {
        guard let resilientSuperclassReferenceKind = layout.flags.kindSpecificFlags?.typeFlags?.classResilientSuperclassReferenceKind else {
            return nil
        }
        return resilientSuperclassReferenceKind
    }
}

extension ClassDescriptor {
    public var hasFieldOffsetVector: Bool {
        return layout.fieldOffsetVectorOffset != 0
    }

    public var hasDefaultOverrideTable: Bool {
        return layout.flags.kindSpecificFlags?.typeFlags?.classHasDefaultOverrideTable ?? false
    }

    public var isActor: Bool {
        return layout.flags.kindSpecificFlags?.typeFlags?.classIsActor ?? false
    }

    public var isDefaultActor: Bool {
        return layout.flags.kindSpecificFlags?.typeFlags?.classIsDefaultActor ?? false
    }

    public var hasVTable: Bool {
        return layout.flags.kindSpecificFlags?.typeFlags?.classHasVTable ?? false
    }

    public var hasOverrideTable: Bool {
        return layout.flags.kindSpecificFlags?.typeFlags?.classHasOverrideTable ?? false
    }

    public var hasResilientSuperclass: Bool {
        return layout.flags.kindSpecificFlags?.typeFlags?.classHasResilientSuperclass ?? false
    }

    public var areImmediateMembersNegative: Bool {
        return layout.flags.kindSpecificFlags?.typeFlags?.classAreImmdiateMembersNegative ?? false
    }

    public var immediateMemberSize: StoredSize {
        return StoredSize(layout.numImmediateMembers) * MemoryLayout<StoredPointer>.size.cast()
    }

    public var nonResilientImmediateMembersOffset: Int32 {
        areImmediateMembersNegative ? -Int32(layout.metadataNegativeSizeInWordsOrResilientMetadataBounds) : Int32(layout.metadataPositiveSizeInWordsOrExtraClassFlags) - Int32(layout.numImmediateMembers)
    }

    public var hasObjCResilientClassStub: Bool {
        guard hasResilientSuperclass else { return false }
        return ExtraClassDescriptorFlags(rawValue: layout.metadataPositiveSizeInWordsOrExtraClassFlags).hasObjCResilientClassStub
    }
}

// MARK: - ReadingContext Support

extension ClassDescriptor {
    public func resilientMetadataBounds(in context: some ReadingContext) throws -> StoredClassMetadataBounds {
        return try RelativeDirectPointer<StoredClassMetadataBounds>(relativeOffset: Int32(bitPattern: layout.metadataNegativeSizeInWordsOrResilientMetadataBounds)).resolve(at: try context.addressFromOffset(offset(of: \.metadataNegativeSizeInWordsOrResilientMetadataBounds)), in: context)
    }

    /// Where the runtime put the class's own members in the metadata it
    /// built, in words from the address point, for a class with a resilient
    /// superclass. `nil` for a class it has not built, and for any class read
    /// from a file: for whoever reads the metadata itself. What the
    /// descriptors alone say is ``Class/immediateMembersOffsetInWords(in:)``.
    package func resilientImmediateMembersOffsetInWords(in context: some ReadingContext) throws -> Int? {
        guard hasResilientSuperclass else { return nil }
        let immediateMembersOffset = Int(try resilientMetadataBounds(in: context).layout.immediateMembersOffset)
        guard immediateMembersOffset != 0 else { return nil }
        return immediateMembersOffset / MemoryLayout<StoredPointer>.size
    }

    public func superclassTypeMangledName(in context: some ReadingContext) throws -> MangledName? {
        try layout.superclassType.resolve(at: try context.addressFromOffset(offset(of: \.superclassType)), in: context)
    }
}
