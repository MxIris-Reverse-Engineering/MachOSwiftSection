import MachOBase
import MachOKit
import MachOSwiftSection
import SwiftStdlibToolbox

@ResolvableLocatableLayoutWrapper
struct Swift4_2ProtocolRequirement {
    struct Layout: LayoutProtocol {
        let flags: Swift4_2ProtocolRequirementFlags
        /// The function other images call the requirement through. Only a
        /// method, an initializer or an accessor of a resilient protocol has
        /// one.
        let dispatchThunk: RelativeDirectRawPointer
        let defaultImplementation: RelativeDirectRawPointer
    }
}

extension Swift4_2ProtocolRequirement {
    func dispatchThunkAddress(in context: LegacyImageContext) throws -> UInt64? {
        try targetAddress(of: \.dispatchThunk, in: context)
    }

    func defaultImplementationAddress(in context: LegacyImageContext) throws -> UInt64? {
        try targetAddress(of: \.defaultImplementation, in: context)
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

struct Swift4_2ProtocolRequirementFlags: Sendable, Equatable {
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
