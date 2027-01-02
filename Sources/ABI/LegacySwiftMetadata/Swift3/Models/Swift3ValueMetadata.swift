import MachOBase
import MachOKit
import MachOSwiftSection

/// The metadata of a struct or an enum.
@ResolvableLocatableLayoutWrapper
struct Swift3ValueMetadata {
    struct Layout: LayoutProtocol {
        /// ``Swift3ValueMetadataKind``.
        let kind: UInt64
        /// How far away the descriptor is, counted from here; zero for none.
        /// A class has the same in the place Swift 5 has the pointer.
        let descriptorDistance: UInt64
    }
}

/// The metadata kinds with a descriptor. A class has the address of its
/// metaclass there instead of a kind.
enum Swift3ValueMetadataKind: UInt64 {
    case structure = 1
    case enumeration = 2
    case optional = 3

    /// Greater numbers are addresses.
    static let last: UInt64 = 2047
}
