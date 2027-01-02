import MachOBase
import MachOKit
import MachOSwiftSection
import SwiftStdlibToolbox

/// Followed by a byte for each parameter, padding, and the
/// ``Swift4_2GenericRequirementDescriptor``s.
@ResolvableLocatableLayoutWrapper
struct Swift4_2GenericContextDescriptorHeader {
    struct Layout: LayoutProtocol {
        let parameterCount: UInt16
        let requirementCount: UInt16
        let keyArgumentCount: UInt16
        /// The witness tables, which Swift 5 counts as key arguments.
        let extraArgumentCount: UInt16
    }
}

extension Swift4_2GenericContextDescriptorHeader {
    func parameters(in context: LegacyImageContext) throws -> [Swift4_2GenericParameterFlags] {
        try context.readElements(at: Int(end), numberOfElements: Int(layout.parameterCount))
    }

    /// Where each constraint is. The lists of a damaged file may overlap, so
    /// the constraints are read one by one.
    func requirementAddresses(in context: LegacyImageContext) throws -> StrideTo<UInt64> {
        try context.image.recordAddresses(at: requirementsAddress, count: Int(layout.requirementCount), stride: Swift4_2GenericRequirementDescriptor.layoutSize)
    }

    /// Where what follows the constraints starts.
    var signatureEnd: UInt64 {
        requirementsAddress + UInt64(Int(layout.requirementCount) * Swift4_2GenericRequirementDescriptor.layoutSize)
    }

    private var requirementsAddress: UInt64 {
        end + UInt64((Int(layout.parameterCount) + 3) & ~3)
    }
}

struct Swift4_2GenericParameterFlags: Sendable, Equatable {
    let rawValue: UInt8

    init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    @BitField(bits: 0..<6)
    var kind: UInt8

    @BitField(bits: 6)
    var hasExtraArgument: Bool

    @BitField(bits: 7)
    var hasKeyArgument: Bool
}
