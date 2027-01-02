@_spi(Internals) import MachOCaches

/// The eviction groups of this module's per-image caches. Which of them
/// follow another group is declared where the cache is created — by the
/// cache that holds the reference.
extension SharedCacheEvictionGroup {
    /// `SymbolicManglingIndex`: holds the symbol store's symbolic-mangling
    /// table, so it follows `swiftSymbolStore`.
    package static let symbolicMangling = SharedCacheEvictionGroup("symbolicMangling")

    /// `ParameterPackIndex`: holds names alone. It is first built while
    /// printing, when the indexer can no longer claim its group, so it goes
    /// with `swiftSymbolStore`.
    package static let parameterPacks = SharedCacheEvictionGroup("parameterPacks")

    /// `ClassMemberSymbolIndex`: its trees are the symbol store's, so it
    /// follows `swiftSymbolStore`.
    package static let classMemberSymbols = SharedCacheEvictionGroup("classMemberSymbols")

    /// `SymbolicDemanglerCache` and `AnonymousContextNameIndex`:
    /// the memo's values are references into the interned arena, so the
    /// group follows `internedNames`.
    package static let demangleMemo = SharedCacheEvictionGroup("demangleMemo")
}
