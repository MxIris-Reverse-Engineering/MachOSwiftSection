import MachOBase
import MachOKit
import MachOSwiftSection

@ResolvableLocatableLayoutWrapper
struct Swift4_2ClassDescriptor {
    struct Layout: LayoutProtocol {
        let flags: ContextDescriptorFlags
        let parent: RelativeIndirectableRawPointer
        let name: RelativeDirectPointer<String?>
        let accessFunction: RelativeDirectRawPointer
        /// By the kind in the flags: the superclass's descriptor, or a pointer
        /// slot with the address of its descriptor or class object.
        let superclass: RelativeDirectRawPointer
        /// A relative reference to the bounds under a resilient superclass.
        let negativeSizeInWordsOrBounds: RelativeOffset
        let positiveSizeInWords: UInt32
        let immediateMemberCount: UInt32
        let fieldCount: UInt32
        let fieldOffsetVectorOffset: UInt32
    }
}

extension Swift4_2ClassDescriptor: Swift4_2TypeContextDescriptorProtocol {
    var typeFlags: Swift4_2TypeDescriptorFlags {
        Swift4_2TypeDescriptorFlags(rawValue: layout.flags.kindSpecificFlagsRawValue)
    }

    func nameAddress(in context: LegacyImageContext) throws -> UInt64? {
        try targetAddress(of: \.name, in: context)
    }

    func accessFunctionAddress(in context: LegacyImageContext) throws -> UInt64? {
        try targetAddress(of: \.accessFunction, in: context)
    }
}

extension Swift4_2ClassDescriptor {
    /// `nil` for a class without one.
    func superclass(in context: LegacyImageContext) throws -> Swift4_2Context.ClassDescriptor.Superclass? {
        guard let target = try targetAddress(of: \.superclass, in: context) else { return nil }
        let image = context.image
        let kind = typeFlags.superclassReferenceKind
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
            return try .objectiveCClass(name: Self.objectiveCClassName(inSlotAt: target, of: image), slot: target)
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
            return try image.objectiveCClassName(at: classAddress)
        case .null:
            throw UnreadableRecordError(reason: "its superclass is behind a null pointer")
        }
    }

    /// The bounds' record when the superclass is resilient; the class then does
    /// not say its negative size.
    func boundsAddress(in context: LegacyImageContext) throws -> UInt64? {
        guard typeFlags.hasResilientSuperclass else { return nil }
        return try context.targetAddress(
            of: RelativeDirectRawPointer(relativeOffset: layout.negativeSizeInWordsOrBounds),
            at: address(of: \.negativeSizeInWordsOrBounds)
        )
    }

    /// Zero when the bounds have it.
    var negativeSizeInWords: UInt32 {
        typeFlags.hasResilientSuperclass ? 0 : UInt32(bitPattern: layout.negativeSizeInWordsOrBounds)
    }
}
