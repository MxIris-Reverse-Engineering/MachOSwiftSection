@_spi(Internals) import MachOCaches

/// The eviction group of this module's per-image caches.
extension SharedCacheEvictionGroup {
    /// `MetadataAccessorIndex`, `DependencyImageResolver`, `CacheImageLocator`
    /// and the image's own runtime symbols `MachOThunkEnvironment` names call
    /// targets by: the thunk reader's per-root accessor index, dependency
    /// image handles, cache image table and symbol table extract — and the
    /// runtime names of the image's class objects it names Objective-C
    /// classes by, and the image's protocol requirement descriptors it
    /// names a stripped associated type descriptor by.
    package static let thunkResolution = SharedCacheEvictionGroup("thunkResolution")
}
