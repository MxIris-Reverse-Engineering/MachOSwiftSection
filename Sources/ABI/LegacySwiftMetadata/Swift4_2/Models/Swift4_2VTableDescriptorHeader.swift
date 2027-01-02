import MachOBase
import MachOKit
import MachOSwiftSection

/// Followed by the ``Swift4_2MethodDescriptor``s.
@ResolvableLocatableLayoutWrapper
struct Swift4_2VTableDescriptorHeader {
    struct Layout: LayoutProtocol {
        let offsetInWords: UInt32
        let methodCount: UInt32
    }
}

extension Swift4_2VTableDescriptorHeader {
    func methods(in context: LegacyImageContext) throws -> [Swift4_2MethodDescriptor] {
        try context.readWrapperElements(at: Int(end), numberOfElements: Int(layout.methodCount))
    }
}
