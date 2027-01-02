import MachOBase
import MachOKit
import MachOSwiftSection

/// What is in front of the metadata of a type imported from C that can be in
/// several images, up to the metadata itself.
@ResolvableLocatableLayoutWrapper
struct Swift3ForeignMetadataHeader {
    struct Layout: LayoutProtocol {
        /// The type's whole mangling, without a prefix.
        let name: UInt64
        let uniqueMetadata: UInt64
        let flags: UInt64
        let valueWitnessTable: UInt64
    }
}

extension Swift3ForeignMetadataHeader {
    func nameAddress(in context: LegacyImageContext) throws -> UInt64? {
        try pointerTargetAddress(of: \.name, in: context)
    }
}
