import MachOBase
import MachOKit
import MachOSwiftSection

/// Laid out as an Objective-C protocol up to the flags, which tell the two
/// apart. A 64-bit field is a pointer.
@ResolvableLocatableLayoutWrapper
struct Swift4_2ProtocolDescriptor {
    struct Layout: LayoutProtocol {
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
        let flags: ProtocolDescriptorFlags
        let requirementCount: UInt32
        let requirements: RelativeDirectPointer<Swift4_2ProtocolRequirement?>
        /// The metadata of a class, which for an Objective-C class is the class
        /// object. Never written.
        let superclass: RelativeDirectRawPointer
        /// The names, separated by spaces, in the order of the requirements.
        let associatedTypeNames: RelativeDirectPointer<String?>
    }
}

extension Swift4_2ProtocolDescriptor {
    /// The record at `address`, or `nil` for an Objective-C protocol, which
    /// ends where the two kinds part.
    static func swiftProtocol(at address: UInt64, in context: LegacyImageContext) throws -> Self? {
        let flags: ProtocolDescriptorFlags = try context.readElement(at: Int(truncatingIfNeeded: address) &+ layoutOffset(of: \.flags))
        guard flags.isSwift else { return nil }
        return try context.image.record(at: address)
    }

    func mangledNameAddress(in context: LegacyImageContext) throws -> UInt64? {
        try pointerTargetAddress(of: \.mangledName, in: context)
    }

    /// The pointer slots of the protocols it refines.
    func inheritedProtocolSlots(in context: LegacyImageContext) throws -> [UInt64] {
        guard let listAddress = try pointerTargetAddress(of: \.inheritedProtocols, in: context) else { return [] }
        return try context.pointerSlots(inListAt: listAddress)
    }

    func superclass(in context: LegacyImageContext) throws -> Swift4_2Protocol.Superclass? {
        guard let classAddress = try targetAddress(of: \.superclass, in: context) else { return nil }
        let image = context.image
        guard try image.isSwiftClass(at: classAddress) else {
            return try .objectiveCClass(name: image.objectiveCClassName(at: classAddress))
        }
        let classMetadata: ClassMetadataObjCInterop = try image.record(at: classAddress)
        guard case .address(let descriptorAddress) = try image.pointerSlot(at: classMetadata.address(of: \.descriptor)) else {
            throw UnreadableRecordError(reason: "the class at \(classAddress.hexadecimalDescription), which conforming types have to inherit from, has no descriptor")
        }
        return .context(descriptorAddress)
    }

    func requirements(in context: LegacyImageContext) throws -> [Swift4_2ProtocolRequirement] {
        guard layout.requirementCount > 0 else { return [] }
        guard let requirementsAddress = try targetAddress(of: \.requirements, in: context) else {
            throw UnreadableRecordError(reason: "the protocol at \(address.hexadecimalDescription) does not say where its requirements are")
        }
        return try context.readWrapperElements(at: Int(requirementsAddress), numberOfElements: Int(layout.requirementCount))
    }

    func associatedTypeNamesAddress(in context: LegacyImageContext) throws -> UInt64? {
        try targetAddress(of: \.associatedTypeNames, in: context)
    }
}
