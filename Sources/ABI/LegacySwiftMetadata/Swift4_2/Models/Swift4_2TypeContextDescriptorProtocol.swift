import MachOBase
import MachOKit
import MachOSwiftSection

/// What the descriptor of a struct or an enum and that of a class both begin
/// with.
protocol Swift4_2TypeContextDescriptorProtocol: LocatableLayoutWrapper {
    var typeFlags: Swift4_2TypeDescriptorFlags { get }

    func nameAddress(in context: LegacyImageContext) throws -> UInt64?

    func accessFunctionAddress(in context: LegacyImageContext) throws -> UInt64?
}
