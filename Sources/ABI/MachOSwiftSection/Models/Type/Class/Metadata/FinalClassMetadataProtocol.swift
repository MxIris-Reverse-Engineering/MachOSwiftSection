import Foundation
import MachOKit
import MachOBase

public protocol FinalClassMetadataProtocol: HeapMetadataProtocol {}

// MARK: - ReadingContext Support

extension FinalClassMetadataProtocol where Layout: FinalClassMetadataLayout {
    public func fieldOffsets(for descriptor: ClassDescriptor? = nil, in context: some ReadingContext) throws -> [StoredPointer] {
        guard let descriptor = try descriptor ?? layout.descriptor.resolve(in: context) else { return [] }
        guard let vectorOffset = try fieldOffsetVectorOffset(for: descriptor, in: context) else { return [] }
        let fieldOffsetsOffset = offset.offseting(of: StoredPointer.self, numbersOfElements: vectorOffset)
        return try context.readElements(at: try context.addressFromOffset(fieldOffsetsOffset), numberOfElements: descriptor.numFields.cast())
    }

    /// Where the field offset vector starts, in words from the metadata's
    /// address point, or `nil` when the class has none or the start cannot be
    /// told.
    ///
    /// Under a resilient superclass the descriptor counts from the class's own
    /// members (`TargetClassDescriptor::getFieldOffsetVectorOffset`), so zero
    /// is an offset like any other: a class that is not generic keeps the
    /// vector first. Taken for an offset into the metadata, it read the
    /// superclass pointer of a generic one as a field's offset.
    private func fieldOffsetVectorOffset(for descriptor: ClassDescriptor, in context: some ReadingContext) throws -> Int? {
        let declaredOffset = Int(descriptor.fieldOffsetVectorOffset)
        guard descriptor.hasResilientSuperclass else { return declaredOffset == 0 ? nil : declaredOffset }
        // The metadata's own reference to the descriptor: the caller's may
        // have been read through another context, and the bounds are found
        // from where the descriptor lies in this one.
        guard descriptor.numFields > 0, let ownDescriptor = try layout.descriptor.resolve(in: context),
              let immediateMembersOffset = try ownDescriptor.resilientImmediateMembersOffsetInWords(in: context)
        else { return nil }
        return immediateMembersOffset + declaredOffset
    }

    public func descriptor(in context: some ReadingContext) throws -> ClassDescriptor? {
        try layout.descriptor.resolve(in: context)
    }
}
