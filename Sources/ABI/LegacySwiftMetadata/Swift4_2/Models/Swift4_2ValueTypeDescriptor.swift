import MachOBase
import MachOKit
import MachOSwiftSection

/// A struct or an enum. The last two words are what they are in Swift 5.
@ResolvableLocatableLayoutWrapper
struct Swift4_2ValueTypeDescriptor {
    struct Layout: LayoutProtocol {
        let flags: ContextDescriptorFlags
        let parent: RelativeIndirectableRawPointer
        let name: RelativeDirectPointer<String?>
        let accessFunction: RelativeDirectRawPointer
        let firstLayoutWord: UInt32
        let secondLayoutWord: UInt32
    }
}

extension Swift4_2ValueTypeDescriptor: Swift4_2TypeContextDescriptorProtocol {
    var typeFlags: Swift4_2TypeDescriptorFlags {
        Swift4_2TypeDescriptorFlags(rawValue: layout.flags.kindSpecificFlagsRawValue)
    }

    func nameAddress(in context: LegacyImageContext) throws -> UInt64? {
        try targetAddress(of: \.name, in: context)
    }

    func accessFunctionAddress(in context: LegacyImageContext) throws -> UInt64? {
        try targetAddress(of: \.accessFunction, in: context)
    }
}
