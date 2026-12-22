import Foundation
import MachOKit
@_spi(Internals) import MachOAddressResolution
import MachOFoundation
@_spi(Internals) import MachOCaches

/// Finds, among the images a standalone root binary links, the one that
/// exports a given symbol name — the offline stand-in for what dyld does
/// with a GOT bind.
///
/// Inside a shared cache every cross-image call is a rebase to a concrete
/// address and `CacheImageLocator` finds the image by address. A file
/// that is not in a cache — a third-party app, an older simulator runtime's
/// framework, a build product — calls into other images through binds, and
/// a bind is a *name* plus the load command it came from. The images are
/// located through `MachODependencies` (the root's direct dependencies and
/// the libraries they re-export, each looked up across the caller's search
/// paths) and the name is searched in
/// their export tries. A specialized accessor is never exported, so a hit
/// is always a descriptor's own accessor, which that image's
/// ``MetadataAccessorIndex`` maps back to the descriptor.
///
/// One resolver per root image, shared process-wide through the same cache
/// ``MetadataAccessorIndex`` uses: ``MachOThunkEnvironment`` is built per
/// thunk, and opening a dependency's file per thunk would open SwiftUICore
/// twenty times for one dump. Search paths key every lookup, since two
/// callers may name different ones for the same root.
package final class DependencyImageResolver: @unchecked Sendable {
    /// Where an exported symbol was found: the image, and the symbol's
    /// `ExportedSymbol.offset` in it — an offset from the mach header, which
    /// ``ImageAddressSpace/address(forExportedSymbolOffset:)`` turns into an
    /// address.
    package struct Location {
        package let image: MachOFile
        package let exportedSymbolOffset: Int
    }

    private struct LookupKey: Hashable {
        let searchPaths: [DependencySearchPath]
        let name: String
    }

    private let root: MachOFile
    private let lock = NSLock()
    private var imagesBySearchPaths: [[DependencySearchPath]: [MachOFile]] = [:]
    private var locationsByKey: [LookupKey: Location?] = [:]

    private init(root: MachOFile) {
        self.root = root
    }

    package static func resolver(for root: MachOFile) -> DependencyImageResolver {
        cache.storage(in: root) { DependencyImageResolver(root: $0) } ?? DependencyImageResolver(root: root)
    }

    private static let cache = SharedCache<DependencyImageResolver>(evictionGroup: .thunkResolution)

    /// The image among the root's direct dependencies and the libraries they
    /// re-export — located through `searchPaths` — that exports `name`, and
    /// where; direct dependencies are searched first. A bind may spell the
    /// name with or without the leading underscore an export trie carries,
    /// so both are tried. `nil` when no located image exports it, which is
    /// also what an unlocatable dependency looks like.
    package func location(ofExportedSymbol name: String, searchPaths: [DependencySearchPath]) -> Location? {
        let key = LookupKey(searchPaths: searchPaths, name: name)
        lock.lock()
        defer { lock.unlock() }
        if let cached = locationsByKey[key] { return cached }
        var located: Location?
        for image in images(for: searchPaths) {
            for spelling in [name, "_" + name] {
                guard let exported = image.exportTrie?.search(by: spelling), let exportedSymbolOffset = exported.offset else { continue }
                located = Location(image: image, exportedSymbolOffset: exportedSymbolOffset)
                break
            }
            if located != nil { break }
        }
        locationsByKey[key] = located
        return located
    }

    /// The image among those ``location(ofExportedSymbol:searchPaths:)``
    /// searches whose segments hold `address` — what a GOT slot of the root
    /// that dyld bound holds the address of. Only an image of the dyld
    /// cache the root was read from qualifies
    /// (``image(holding:among:sharingDyldCacheOf:)``). `nil` when none
    /// does.
    package func image(holding address: UInt64, searchPaths: [DependencySearchPath]) -> MachOFile? {
        lock.lock()
        defer { lock.unlock() }
        return Self.image(holding: address, among: images(for: searchPaths), sharingDyldCacheOf: root)
    }

    /// The first of `images` whose segments hold `address`, among those read
    /// from the same dyld cache as `root`; `nil` for a root read from no
    /// cache.
    ///
    /// The address is one of the root's cache, which dyld bound a slot to.
    /// A dependency the root's cache lacks can be located in another cache
    /// the search paths name — the host's, when the root comes from an
    /// archived one — and that cache lays its images out over the same
    /// range of addresses: its image whose segments hold the address holds
    /// it by coincidence, and naming the address there names some other
    /// type. Two images are of one cache when their identifiers carry the
    /// same main cache UUID (`MachOTargetIdentifier.dyldCacheImage`).
    package static func image(holding address: UInt64, among images: [MachOFile], sharingDyldCacheOf root: MachOFile) -> MachOFile? {
        guard let rootCacheUUID = dyldCacheUUID(of: root) else { return nil }
        return images.first { image in
            dyldCacheUUID(of: image) == rootCacheUUID && ImageAddressSpace(of: image).containsAddress(address)
        }
    }

    /// The UUID of the main cache `image` was read from; `nil` for an image
    /// read from no cache.
    private static func dyldCacheUUID(of image: MachOFile) -> UUID? {
        guard case .dyldCacheImage(_, _, let cacheUUID) = image.identifier else { return nil }
        return cacheUUID
    }

    /// The images a bind of the root can resolve to, as `searchPaths` locate
    /// them: the root's direct dependencies, then every library one of them
    /// re-exports (`LC_REEXPORT_DYLIB`), recursively. A bind names a library
    /// the root itself links (its ordinal indexes the root's own load
    /// commands), but dyld looks the symbol up in that library AND in what it
    /// re-exports — SwiftUI exports nothing under its own name for
    /// `ModifiedContent`'s accessor or `onChange`'s opaque type descriptors,
    /// which SwiftUICore exports and SwiftUI re-exports. Not transitive: a
    /// library a dependency merely links is never searched by dyld for the
    /// root's binds, and SwiftUI's full closure is hundreds of images.
    /// Caller holds `lock`.
    private func images(for searchPaths: [DependencySearchPath]) -> [MachOFile] {
        if let cached = imagesBySearchPaths[searchPaths] { return cached }
        let closure = DependencyClosure(root: root, searchPaths: searchPaths, traversal: .directAndReexported)
        imagesBySearchPaths[searchPaths] = closure.images
        return closure.images
    }
}
