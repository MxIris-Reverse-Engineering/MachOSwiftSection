import MachOBase
import MachOKit
import MachOSwiftSection

@ResolvableLocatableLayoutWrapper
struct Swift4_2MethodDescriptor {
    struct Layout: LayoutProtocol {
        let implementation: RelativeDirectRawPointer
        /// These mean what they mean in Swift 5, except that kind 4 was
        /// `materializeForSet`, which became `modify`.
        let flags: MethodDescriptorFlags
    }
}

extension Swift4_2MethodDescriptor {
    func implementationAddress(in context: LegacyImageContext) throws -> UInt64? {
        try targetAddress(of: \.implementation, in: context)
    }
}
