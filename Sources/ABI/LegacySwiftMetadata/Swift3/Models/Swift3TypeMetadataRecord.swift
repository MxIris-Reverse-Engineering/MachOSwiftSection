import MachOBase
import MachOKit
import MachOSwiftSection

/// One entry of `__swift2_types`.
@ResolvableLocatableLayoutWrapper
struct Swift3TypeMetadataRecord {
    struct Layout: LayoutProtocol {
        /// By the kind in the flags.
        let type: RelativeIndirectableRawPointer
        let flags: Swift3TypeReferenceFlags
    }
}

extension Swift3TypeMetadataRecord {
    /// `nil` where the entry is of no type in particular.
    func type(in context: LegacyImageContext) throws -> Swift3TypeReference? {
        try Swift3TypeReference(layout.type, at: address(of: \.type), flags: layout.flags, in: context)
    }
}
