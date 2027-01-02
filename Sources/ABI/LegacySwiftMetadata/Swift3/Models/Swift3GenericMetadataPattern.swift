import MachOBase
import MachOKit
import MachOSwiftSection

/// What the runtime makes the metadata of a generic type from, up to
/// ``privateDataSize`` bytes in front of the metadata itself.
@ResolvableLocatableLayoutWrapper
struct Swift3GenericMetadataPattern {
    static let privateDataSize: UInt64 = 128

    struct Layout: LayoutProtocol {
        let createFunction: UInt64
        let metadataSize: UInt32
        let keyArgumentCount: UInt16
        /// How many bytes of the metadata are in front of its address.
        let addressPoint: UInt16
    }
}

extension Swift3GenericMetadataPattern {
    var metadataAddress: UInt64 {
        end + Self.privateDataSize + UInt64(layout.addressPoint)
    }
}
