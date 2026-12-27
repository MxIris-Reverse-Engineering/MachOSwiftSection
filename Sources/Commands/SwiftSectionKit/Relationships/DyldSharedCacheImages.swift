import Foundation
import MachOKit

/// An image a search gets to, opened when its turn comes: thousands of open
/// ones would keep what each has read of itself.
struct SearchableImage {
    let imagePath: String

    let open: () throws -> MachOFile
}

/// The images of a dyld shared cache, for a search to go through.
struct DyldSharedCacheImages {
    /// The path of the cache's main file.
    let cachePath: String

    let images: [SearchableImage]
}

extension DyldSharedCacheImages {
    /// The images `dyldCache` lists, each once: a cache of iOS 12 or earlier
    /// lists an image again under every path that is a symbolic link to it,
    /// after its own.
    init(of dyldCache: FullDyldCache) {
        var listedAddresses: Set<UInt64> = []
        cachePath = dyldCache.url.path
        images = (dyldCache.imageInfos.map(Array.init) ?? [])
            .filter { listedAddresses.insert($0.address).inserted }
            .map { imageInfo in
                let imagePath = imageInfo.path(in: dyldCache) ?? "the image at 0x\(String(imageInfo.address, radix: 16))"
                return SearchableImage(imagePath: imagePath) {
                    guard let (cache, headerOffset) = dyldCache.cacheAndFileOffset(for: imageInfo.address) else {
                        throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: dyldCache.url.path])
                    }
                    return try MachOFile(url: cache.url, imagePath: imagePath, headerStartOffsetInCache: Int(headerOffset), cache: cache)
                }
            }
    }
}

extension MachOFile {
    /// Whether the image has any list a relationship is read from. Without one
    /// both relationship tables come out empty.
    var hasRelationshipMetadata: Bool {
        hasObjCRelationshipMetadata || hasSwiftRelationshipMetadata
    }

    var hasObjCRelationshipMetadata: Bool {
        hasContents(inAnySectionOf: ["__objc_classlist", "__objc_nlclslist", "__objc_catlist", "__objc_nlcatlist", "__objc_catlist2", "__objc_protolist"])
    }

    var hasSwiftRelationshipMetadata: Bool {
        hasContents(inAnySectionOf: ["__swift5_types", "__swift5_types2", "__swift5_protos", "__swift5_proto"])
    }

    private func hasContents(inAnySectionOf sectionNames: Set<String>) -> Bool {
        sections.contains { $0.size > 0 && sectionNames.contains($0.sectionName) }
    }
}
