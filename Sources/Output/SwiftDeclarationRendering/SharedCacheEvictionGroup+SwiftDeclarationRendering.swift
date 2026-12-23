@_spi(Internals) import MachOCaches

/// The eviction groups of this module's per-image caches. None of them
/// points into another group's storage.
extension SharedCacheEvictionGroup {
    /// `PropertyWrapperTypeCatalogStore`.
    package static let propertyWrapperCatalog = SharedCacheEvictionGroup("propertyWrapperCatalog")

    /// `MultiPayloadEnumDescriptorCache`.
    package static let multiPayloadEnumDescriptors = SharedCacheEvictionGroup("multiPayloadEnumDescriptors")

    /// `DependentMemberProjection`: the root's dependency-closure universes.
    package static let dependentMemberProjection = SharedCacheEvictionGroup("dependentMemberProjection")

    /// `LoadedImageThunkAnswers`: what a loaded image's accessor thunks were
    /// read as in the files of the thunks' images. Follows the symbol index,
    /// for when it is evicted rather than for what it points into.
    package static let loadedImageThunkAnswers = SharedCacheEvictionGroup("loadedImageThunkAnswers")
}
