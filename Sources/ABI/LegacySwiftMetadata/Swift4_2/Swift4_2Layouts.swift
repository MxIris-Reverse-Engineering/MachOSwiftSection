import SwiftStdlibToolbox

/// The records whose layout Swift 5.0 changed, as Swift 4.2 wrote them
/// (`include/swift/Runtime/Metadata.h` and `lib/IRGen/GenMeta.cpp` of
/// `swift-4.2-RELEASE`). An `Int32` is a relative reference. Modules,
/// extensions, anonymous contexts and field descriptors kept their layout and
/// are read by `MachOSwiftSection`'s.
enum Swift4_2Layout {
    /// Laid out as an Objective-C protocol up to the flags, which tell the two
    /// apart. A 64-bit field is a pointer.
    struct ProtocolDescriptor {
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
        let flags: UInt32
        let requirementCount: UInt32
        let requirements: Int32
        /// Never written.
        let superclass: Int32
        /// The names, separated by spaces, in the order of the requirements.
        let associatedTypeNames: Int32
    }

    struct ProtocolRequirement {
        let flags: UInt32
        /// The function other images call the requirement through. Only a
        /// method, an initializer or an accessor of a resilient protocol has
        /// one.
        let dispatchThunk: Int32
        let defaultImplementation: Int32
    }
}

enum Swift4_2ProtocolRequirementKind: UInt8 {
    case baseProtocol
    case method
    case initializer
    case getter
    case setter
    case materializeForSet
    case associatedTypeAccessFunction
    case associatedConformanceAccessFunction
}

struct Swift4_2ProtocolRequirementFlags {
    let rawValue: UInt32

    init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    /// `nil` for a kind no 4.2 compiler writes.
    @BitField(bits: 0..<4)
    var kind: Swift4_2ProtocolRequirementKind?

    @BitField(bits: 4)
    var isInstance: Bool
}
