@_spi(Internals) import Demangling
import MachOBase
import MachOKit
import MachOSwiftSection

/// What a record of `__swift2_types` or `__swift2_proto` refers to a type by.
enum Swift3TypeReference {
    /// What another image has of a type.
    enum ExternalKind {
        case descriptor
        case metadata
        case classObject
    }

    /// A descriptor of this image.
    case descriptor(UInt64)
    /// The metadata of a type that is not generic. Not every kind of metadata
    /// has a descriptor (``Swift3TypeMetadata/init(at:in:)``).
    case metadata(UInt64)
    /// The class object of a Swift or an Objective-C class.
    case classObject(UInt64)
    /// The slot dyld binds the symbol into.
    case external(ExternalKind, symbolName: String, slot: UInt64)

    /// Follows `pointer`, read from `address`; the answer is `nil` when it is
    /// null, as it is for no type in particular.
    init?(_ pointer: RelativeIndirectableRawPointer, at address: UInt64, flags: Swift3TypeReferenceFlags, in context: LegacyImageContext) throws {
        let externalKind: ExternalKind
        var isSlot = false
        switch flags.kind {
        case .universal: return nil
        case .metadata, .nonuniqueMetadata: externalKind = .metadata
        case .classObjectSlot:
            externalKind = .classObject
            isSlot = true
        case .descriptor: externalKind = .descriptor
        case .classObject: externalKind = .classObject
        case nil: throw UnreadableRecordError(reason: "0x\(String(flags.rawValue, radix: 16)) is no kind of reference to a type")
        }
        guard let directTarget = try context.targetAddress(of: pointer, at: address) else { return nil }

        var target = directTarget
        if isSlot || pointer.isIndirect {
            switch try context.image.pointerSlot(at: directTarget) {
            case .address(let targetInImage):
                target = targetInImage
            case .symbol(let symbolName):
                self = .external(externalKind, symbolName: symbolName, slot: directTarget)
                return
            case .null:
                throw UnreadableRecordError(reason: "it refers to a type behind a null pointer at \(directTarget.hexadecimalDescription)")
            }
        }
        self = switch externalKind {
        case .descriptor: .descriptor(target)
        case .metadata: .metadata(target)
        case .classObject: .classObject(target)
        }
    }

    /// The address of the type's descriptor, or `nil` when this image has
    /// none: for another image's type, an Objective-C class and a type whose
    /// metadata has no place for one.
    func descriptorAddress(in image: LegacyImage) throws -> UInt64? {
        switch self {
        case .descriptor(let address): address
        case .metadata, .classObject: try metadata(in: image)?.descriptorAddress
        case .external: nil
        }
    }

    /// The type's metadata, where the reference leads there and it has a
    /// descriptor.
    func metadata(in image: LegacyImage) throws -> Swift3TypeMetadata? {
        switch self {
        case .metadata(let address): try Swift3TypeMetadata(at: address, in: image)
        case .classObject(let address): try Swift3TypeMetadata(classObjectAt: address, in: image)
        case .descriptor, .external: nil
        }
    }

    /// A class imported from C, which has no descriptor in a file of the time.
    enum ImportedClass {
        /// By the name the runtime has for it.
        case objectiveC(name: String)
        /// A Core Foundation class, by its declaration and its name in Swift.
        case coreFoundation(Swift3Declaration, swiftName: String)
    }

    /// The type where it is such a class. Throws for anything else.
    func importedClass(in image: LegacyImage, mangling: Swift3Mangling) throws -> ImportedClass {
        let importedClass: ImportedClass? = switch self {
        case .classObject(let address): try Self.objectiveCClassName(ofClassObjectAt: address, in: image).map { ImportedClass.objectiveC(name: $0) }
        case .metadata(let address): try Self.foreignClass(ofMetadataAt: address, in: image, mangling: mangling)
        case .descriptor, .external: nil
        }
        guard let importedClass else {
            throw UnreadableRecordError(reason: "the conforming type has no descriptor, and nothing says what it is called")
        }
        return importedClass
    }

    /// `nil` for a Swift class.
    private static func objectiveCClassName(ofClassObjectAt address: UInt64, in image: LegacyImage) throws -> String? {
        guard try !image.isSwiftClass(at: address) else { return nil }
        // Its own error speaks of a superclass.
        guard let name = try? image.objectiveCClassName(at: address), !name.isEmpty else {
            throw UnreadableRecordError(reason: "the conforming class at \(address.hexadecimalDescription) has no name")
        }
        return name
    }

    /// `nil` for metadata of another kind.
    private static func foreignClass(ofMetadataAt address: UInt64, in image: LegacyImage, mangling: Swift3Mangling) throws -> ImportedClass? {
        let foreignClassKind: UInt64 = 16
        let headerSize = UInt64(Swift3ForeignMetadataHeader.layoutSize)
        let metadata: Metadata = try image.record(at: address)
        guard metadata.layout.kind == foreignClassKind, address >= headerSize else { return nil }
        let header: Swift3ForeignMetadataHeader = try image.record(at: address - headerSize)
        guard let nameAddress = try header.nameAddress(in: image.context) else { return nil }
        let mangledName = try image.string(at: nameAddress)
        let declaration = try Swift3Declaration(mangling.typeDeclarationNode(mangledAs: mangledName))
        // The typedef, or the class where that is not known.
        guard declaration.isImportedFromC, [.typeAlias, .class].contains(declaration.node.kind), case .module = declaration.scope else {
            throw UnreadableRecordError(reason: "'\(mangledName)' is not the name of a class imported from C")
        }
        return try .coreFoundation(declaration, swiftName: mangling.swiftName(ofTypeMangledAs: mangledName))
    }
}

/// The metadata of a type of the image, or the pattern a generic type's is
/// made from.
///
/// It has the descriptor's distance from the field itself, all 64 bits of it.
/// Swift 5 has the address there, and dyld's list of the pointers to slide,
/// which readers go by, does not know of the field.
struct Swift3TypeMetadata {
    let address: UInt64
    /// Where the distance is.
    let descriptorSlot: UInt64
    let descriptorAddress: UInt64
    let isClass: Bool

    /// Reads the metadata at `address`; the answer is `nil` for a kind without
    /// a descriptor, such as a Core Foundation class's, and for an
    /// Objective-C class.
    init?(at address: UInt64, in image: LegacyImage) throws {
        // All that every kind of metadata has.
        let metadata: Metadata = try image.record(at: address)
        let kind = metadata.layout.kind
        // The metaclass may be another image's, and nothing is stored then.
        guard kind != 0, kind <= Swift3ValueMetadataKind.last else {
            try self.init(classObjectAt: address, in: image)
            return
        }
        guard Swift3ValueMetadataKind(rawValue: kind) != nil else { return nil }
        try self.init(at: address, isClass: false, in: image)
    }

    init?(classObjectAt address: UInt64, in image: LegacyImage) throws {
        guard try image.isSwiftClass(at: address) else { return nil }
        try self.init(at: address, isClass: true, in: image)
    }

    /// The metadata in the pattern at `patternAddress`, or `nil` when it is not
    /// that of the type with the descriptor at `descriptorAddress`.
    init?(inPatternAt patternAddress: UInt64, ofTypeAt descriptorAddress: UInt64, isClass: Bool, in image: LegacyImage) throws {
        let pattern: Swift3GenericMetadataPattern = try image.record(at: patternAddress)
        try self.init(at: pattern.metadataAddress, isClass: isClass, in: image)
        guard self.descriptorAddress == descriptorAddress else { return nil }
    }

    private init?(at address: UInt64, isClass: Bool, in image: LegacyImage) throws {
        self.address = address
        self.isClass = isClass
        let distance: UInt64
        if isClass {
            let metadata: ClassMetadataObjCInterop = try image.record(at: address)
            descriptorSlot = metadata.address(of: \.descriptor)
            distance = metadata.layout.descriptor.address
        } else {
            let metadata: Swift3ValueMetadata = try image.record(at: address)
            descriptorSlot = metadata.address(of: \.descriptorDistance)
            distance = metadata.descriptorDistance
        }
        // The slot is written to later, and a damaged reference can lead to
        // anything that happens to begin like metadata.
        guard image.isInDataSegment(descriptorSlot) else {
            throw UnreadableRecordError(reason: "it refers to metadata at \(address.hexadecimalDescription), in \(image.locationName(of: address)), where there is none")
        }
        guard distance != 0 else { return nil }
        descriptorAddress = descriptorSlot &+ distance
        guard image.contains(descriptorAddress) else {
            throw image.outOfBounds(descriptorAddress)
        }
    }
}
