import Foundation
import MachOFoundation
import MachOKit
import MachOKitExtensions
import TypeRelationships

/// `swift-section relationships`: print what derives from a type — a class's
/// subclasses, the types conforming to a protocol.
///
/// The opposite direction of `TypeHierarchyRequest`, and one that has no end of
/// its own: any image can subclass a class. The answer is that of the images
/// searched, which the report names; see ``RelationshipSearchScope``.
public struct TypeRelationshipsRequest: Sendable, Equatable {
    /// A runtime name (`NSView`) or mangled name, else a Swift type's
    /// qualified name (`SwiftUI.View`), else its own name (`View`). The first
    /// of these that finds a type is the only one tried, and every type it
    /// finds is reported.
    public var typeName: String
    /// The image searched, and looked up the name in. The type may be one the
    /// image only refers to, as AppKit does to `NSObject`.
    public var source: MachOSource
    /// Which images are searched besides `source`.
    public var searchScope: RelationshipSearchScope
    /// Whether to go on from what is found: to the subclasses of the
    /// subclasses, and to the protocols refining a protocol, each with the
    /// types conforming to it. Without it a class lists its direct subclasses
    /// and a protocol the types declaring a conformance to it.
    public var isRecursive: Bool
    public var report: RelationshipReport
    public var destination: ProductDestination

    public init(
        typeName: String,
        source: MachOSource,
        searchScope: RelationshipSearchScope = .images(),
        isRecursive: Bool = false,
        report: RelationshipReport = .text,
        destination: ProductDestination = .output
    ) {
        self.typeName = typeName
        self.source = source
        self.searchScope = searchScope
        self.isRecursive = isRecursive
        self.report = report
        self.destination = destination
    }

    /// Indexes the images searched, one at a time, and delivers the report. A
    /// type nothing derives from is reported with nothing under it.
    ///
    /// Throws `TypeRelationshipsRequestError`: `typeNotFound` when no image
    /// searched has a type by the name, and `searchImageNotReadable` before
    /// anything is indexed when one of the additional images cannot be read. An
    /// image of `.entireDyldSharedCache` that cannot be read is no error; a
    /// warning names it. What writing to `destination` would throw is thrown
    /// before anything is indexed too.
    public func run(output: some SwiftSectionOutput) async throws {
        try destination.checkCanBeWritten()
        let machOFile = try source.load()
        switch searchScope {
        case .images(let additionalSources):
            // All of them before the first is indexed, so that a mistyped image
            // is an error at once rather than after the ones before it.
            let machOFiles = try [machOFile] + additionalSources.map { try loadAdditionalImage(from: $0, besides: machOFile) }
            var loader = RelationshipGraphLoader(output: output)
            for machOFile in machOFiles {
                try await loader.insertImage(machOFile)
            }
            try deliverReport(on: loader, to: output)
        case .entireDyldSharedCache:
            if let dyldCache = machOFile.fullCache {
                try await search(DyldSharedCacheImages(of: dyldCache), output: output)
            } else if let dyldCache = FullDyldCache.cachedHost {
                try await search(DyldSharedCacheImages(of: dyldCache), besides: machOFile, output: output)
            } else {
                throw MachOSourceError.systemDyldSharedCacheUnavailable
            }
        }
    }

    /// Searches `cacheImages` and the file the request names when that is none
    /// of them, and delivers the report.
    func search(_ cacheImages: DyldSharedCacheImages, besides standaloneFile: MachOFile? = nil, output: some SwiftSectionOutput) async throws {
        var loader = RelationshipGraphLoader(output: output)
        if let standaloneFile {
            try await loader.searchFile(standaloneFile)
        }
        // The file is the one image there can be so far, unless it was not read
        // in full.
        let standaloneFilePath = loader.searchedImagePaths.first
        try await loader.searchImages(cacheImages.images)
        try deliverReport(
            on: loader,
            searchedDyldSharedCache: RelationshipReportDocument.SearchedDyldSharedCache(
                path: cacheImages.cachePath,
                incompletelyReadImagePaths: loader.incompletelyReadImagePaths.sorted(),
                standaloneFilePath: standaloneFilePath
            ),
            to: output
        )
    }

    private func deliverReport(
        on loader: RelationshipGraphLoader,
        searchedDyldSharedCache: RelationshipReportDocument.SearchedDyldSharedCache? = nil,
        to output: some SwiftSectionOutput
    ) throws {
        let graph = loader.graph
        let searchedImagePaths = loader.searchedImagePaths.sorted()
        let types = graph.types(named: typeName)
        guard !types.isEmpty else {
            throw TypeRelationshipsRequestError.typeNotFound(name: typeName, searchedImagePaths: searchedImagePaths)
        }

        let document = RelationshipReportDocument(
            searchedImagePaths: searchedImagePaths,
            searchedDyldSharedCache: searchedDyldSharedCache,
            results: try types.map { RelationshipReportDocument.Result(type: $0, nodes: try nodes(derivingFrom: $0, in: graph)) }
        )
        let text = try document.rendered(as: report) { $0.relationshipsText(isRecursive: isRecursive) }
        try destination.deliver(text, to: output, announcingFileWith: { "Report written to \($0)" })
    }

    // MARK: - Images

    private func loadAdditionalImage(from additionalSource: MachOSource, besides machOFile: MachOFile) throws -> MachOFile {
        let dyldCache = machOFile.fullCache
        var isMissingInCache = false
        do {
            switch (additionalSource, dyldCache) {
            case (.file(let path, _), let dyldCache?):
                if let cacheImage = dyldCache.machOFile(by: .path(path)) { return cacheImage }
                isMissingInCache = true
                return try additionalSource.load()
            case (.dyldSharedCache(let cachePath, let image), let dyldCache?) where source.dyldSharedCachePath == cachePath:
                // Open already: opening a cache maps every file of it.
                return try image.machOFile(in: dyldCache)
            default:
                return try additionalSource.load()
            }
        } catch {
            let reason = isMissingInCache ? "The dyld shared cache has no image at this path. \(error.localizedDescription)" : error.localizedDescription
            throw TypeRelationshipsRequestError.searchImageNotReadable(additionalSource, reason: reason)
        }
    }

    // MARK: - Results

    private func nodes(derivingFrom type: RelatedType, in graph: RelationshipGraph) throws -> [RelationshipNode] {
        switch type.kind {
        case .objcClass, .swiftClass:
            guard isRecursive else { return graph.directSubclasses(of: type).map { RelationshipNode(type: $0) } }
            return try graph.descendants(of: type)
        case .objcProtocol, .swiftProtocol:
            return conformingTypeNodes(of: type, refiningProtocols: isRecursive ? try graph.descendants(of: type) : [], in: graph)
        case .swiftStruct, .swiftEnum:
            return []
        }
    }

    /// The types conforming to `type`, then the protocols refining it, each
    /// with the same underneath.
    private func conformingTypeNodes(of type: RelatedType, refiningProtocols: [RelationshipNode], in graph: RelationshipGraph) -> [RelationshipNode] {
        graph.conformers(to: type).map { RelationshipNode(type: $0) }
            + refiningProtocols.map { refiningProtocol in
                RelationshipNode(
                    type: refiningProtocol.type,
                    children: conformingTypeNodes(of: refiningProtocol.type, refiningProtocols: refiningProtocol.children, in: graph)
                )
            }
    }
}

extension MachOSource {
    /// The cache file an image is read from by path.
    fileprivate var dyldSharedCachePath: String? {
        if case .dyldSharedCache(let cachePath, _) = self { cachePath } else { nil }
    }
}
