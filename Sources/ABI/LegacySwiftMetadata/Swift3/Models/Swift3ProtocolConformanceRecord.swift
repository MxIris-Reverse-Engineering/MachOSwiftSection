import MachOBase
import MachOKit
import MachOSwiftSection

/// One entry of `__swift2_proto`, which is the conformance itself.
@ResolvableLocatableLayoutWrapper
struct Swift3ProtocolConformanceRecord {
    struct Layout: LayoutProtocol {
        let protocolDescriptor: RelativeIndirectableRawPointer
        /// By the kind in the flags.
        let conformingType: RelativeIndirectableRawPointer
        let witnessTable: RelativeDirectRawPointer
        let flags: Swift3TypeReferenceFlags
    }
}

extension Swift3ProtocolConformanceRecord {
    /// `nil` for a conformance of no type in particular.
    func conformingType(in context: LegacyImageContext) throws -> Swift3TypeReference? {
        try Swift3TypeReference(layout.conformingType, at: address(of: \.conformingType), flags: layout.flags, in: context)
    }

    func protocolReference(in context: LegacyImageContext) throws -> Swift3ProtocolReference {
        try Swift3ProtocolReference(layout.protocolDescriptor, at: address(of: \.protocolDescriptor), in: context)
    }

    func witnessTableAddress(in context: LegacyImageContext) throws -> UInt64? {
        try targetAddress(of: \.witnessTable, in: context)
    }
}
