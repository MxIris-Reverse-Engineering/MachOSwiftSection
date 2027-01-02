import MachOBase
import MachOKit
import MachOSwiftSection

/// The generic signature of a type, which only says more at the start than that
/// of an extension.
@ResolvableLocatableLayoutWrapper
struct Swift4_2TypeGenericContextDescriptorHeader {
    struct Layout: LayoutProtocol {
        let instantiationCache: RelativeDirectRawPointer
        let instantiationPattern: RelativeDirectRawPointer
        let base: Swift4_2GenericContextDescriptorHeader.Layout
    }
}

extension Swift4_2TypeGenericContextDescriptorHeader {
    func instantiationCacheAddress(in context: LegacyImageContext) throws -> UInt64? {
        try targetAddress(of: \.instantiationCache, in: context)
    }

    func instantiationPatternAddress(in context: LegacyImageContext) throws -> UInt64? {
        try targetAddress(of: \.instantiationPattern, in: context)
    }

    var contextHeader: Swift4_2GenericContextDescriptorHeader {
        Swift4_2GenericContextDescriptorHeader(layout: layout.base, offset: offset(of: \.base))
    }
}
