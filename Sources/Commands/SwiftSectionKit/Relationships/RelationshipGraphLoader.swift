import Foundation
import MachODependencies
import MachOFoundation
import MachOKit
import MachOSwiftSection
import ObjCIndexing
import ObjCMetadataSource
import SwiftDeclaration
@_spi(Support) import SwiftIndexing
@_spi(Support) import TypeRelationships

/// Fills a `RelationshipGraph` one image at a time.
///
/// An image is indexed, its two relationship tables go into the graph, and the
/// index is released again: only one image's index is in memory at any time,
/// however many images a request reads.
struct RelationshipGraphLoader {
    private(set) var graph = RelationshipGraph()

    /// The images that were read in full, those without a type among them: the
    /// graph has nothing of such an image and does not know its path.
    private(set) var searchedImagePaths: Set<String> = []

    /// The images ``searchFile(_:)`` and ``searchImages(_:)`` could not read, or
    /// not all of. The graph has what could be read.
    private(set) var incompletelyReadImagePaths: [String] = []

    /// How many images ``searchImages(_:)`` goes through from one progress line
    /// to the next.
    private static let imagesPerProgressLine = 100

    private let dependencySearchPaths: [DependencySearchPath]

    private let output: any SwiftSectionOutput

    /// The images whose dependencies are looked in.
    private var rootImages: [MachOFile] = []

    /// The files inserted on request, symbolic links resolved: one named by two
    /// paths is one image.
    private var resolvedRootFilePaths: Set<String> = []

    /// The dependencies of `rootImages`, located on first use.
    private var dependencyImages: [MachOFile]?

    /// The types whose declaring image was looked for already, found or not.
    private var soughtTypes: Set<RelatedType> = []

    /// - Parameter dependencySearchPaths: Where the images a standalone file
    ///   links are looked for, before the places its own location implies and
    ///   the running system's shared cache.
    init(dependencySearchPaths: [DependencySearchPath] = [], output: any SwiftSectionOutput) {
        self.dependencySearchPaths = dependencySearchPaths
        self.output = output
    }

    // MARK: - Inserting Images

    /// Inserts the image `source` names. Its dependencies become ones
    /// ``insertImages(declaring:)`` looks in.
    mutating func insertImage(from source: MachOSource) async throws {
        let machOFile = try source.load()
        guard try await insertImage(machOFile) else { return }
        rootImages.append(machOFile)
        dependencyImages = nil
        // The new image's dependencies may have what the others' do not.
        soughtTypes = []
    }

    /// Inserts an image that is loaded already, and does not keep it: its
    /// dependencies are not looked in.
    ///
    /// - Returns: `false` for an image the graph has already, which is left as
    ///   it is.
    @discardableResult
    mutating func insertImage(_ machOFile: MachOFile) async throws -> Bool {
        let imagePath = Self.imagePath(of: machOFile)
        guard !searchedImagePaths.contains(imagePath) else { return false }
        // An install name is no path to follow links along: the cache can be
        // another system's.
        if !machOFile.isLoadedFromDyldCache {
            guard resolvedRootFilePaths.insert(URL(fileURLWithPath: imagePath).resolvingSymlinksInPath().path).inserted else { return false }
        }
        output.reportProgress("Indexing \(imagePath.lastPathComponent)…")
        try await insertTablesOfNamedImage(machOFile, imagePath: imagePath)
        return true
    }

    /// Inserts, for each of `types` no image of the graph declares, the one
    /// dependency that does. The others are left alone: which image declares a
    /// type is read off the export tries, not found out by indexing.
    ///
    /// A type without such a dependency stays undeclared, and a dependency
    /// that cannot be indexed is reported and left out.
    ///
    /// - Returns: Whether the graph has a new image, and with it possibly new
    ///   undeclared types.
    mutating func insertImages(declaring types: [RelatedType]) async throws -> Bool {
        var hasInsertedImage = false
        for type in types {
            // An image inserted for an earlier type may declare this one.
            guard graph.representative(of: type).imagePath == nil,
                  soughtTypes.insert(type).inserted,
                  let machOFile = dependencyImage(declaring: type)
            else { continue }
            let imagePath = Self.imagePath(of: machOFile)
            guard !searchedImagePaths.contains(imagePath) else { continue }
            output.reportProgress("Indexing \(imagePath.lastPathComponent), which declares \(type.qualifiedName)…")
            do {
                try await insertTablesOfNamedImage(machOFile, imagePath: imagePath)
                hasInsertedImage = true
            } catch let error as CancellationError {
                throw error
            } catch {
                output.reportWarning("warning: \(imagePath) declares \(type.qualifiedName) but could not be indexed: \(error)")
            }
        }
        return hasInsertedImage
    }

    /// Searches a file the way ``searchImages(_:)`` does each of its images, for
    /// a search of both. Only the ones that can be opened get here, and one that
    /// then cannot be indexed at all is an error: it was asked for by name.
    mutating func searchFile(_ machOFile: MachOFile) async throws {
        let imagePath = Self.imagePath(of: machOFile)
        output.reportProgress("Indexing \(imagePath.lastPathComponent)…")
        try await searchImage(machOFile, imagePath: imagePath)
    }

    /// Goes through `images` one at a time, and lets go of each before the next
    /// is opened. One without relationship metadata is searched without being
    /// indexed; one that cannot be read, or not all of it, is reported and
    /// ends up in ``incompletelyReadImagePaths``.
    ///
    /// - Throws: `CancellationError` when the task is cancelled, and nothing
    ///   else.
    mutating func searchImages(_ images: [SearchableImage]) async throws {
        for (imageIndex, image) in images.enumerated() {
            try Task.checkCancellation()
            if imageIndex.isMultiple(of: Self.imagesPerProgressLine) {
                output.reportProgress("Searching image \(imageIndex + 1) of \(images.count), \(image.imagePath.lastPathComponent)…")
            }
            guard !searchedImagePaths.contains(image.imagePath), !incompletelyReadImagePaths.contains(image.imagePath) else { continue }
            do {
                try await searchImage(image.open(), imagePath: image.imagePath)
            } catch {
                // Whatever a cancelled read throws, the image is not at fault.
                try Task.checkCancellation()
                incompletelyReadImagePaths.append(image.imagePath)
                output.reportWarning("warning: \(image.imagePath) could not be read: \(error)")
            }
        }
    }

    /// What the graph files an image under and a report names it by: where a
    /// standalone file is on disk, since its install name can be an `@rpath`
    /// one or, for an executable, missing; the install name of a cache image,
    /// which is no file of its own.
    private static func imagePath(of machOFile: MachOFile) -> String {
        guard !machOFile.isLoadedFromDyldCache, let url = machOFile.url else { return machOFile.imagePath }
        return url.path
    }

    // MARK: - Tables

    /// Inserts one image of a search, and files it under what could be read of
    /// it.
    private mutating func searchImage(_ machOFile: MachOFile, imagePath: String) async throws {
        guard machOFile.hasRelationshipMetadata else {
            searchedImagePaths.insert(imagePath)
            return
        }
        let failureHandler = IndexingFailureHandler(hostHandlers: output.indexEventHandlers(forInputLabeled: imagePath.lastPathComponent))
        let undispatchedFailureDescriptions = try await insertTables(of: machOFile, imagePath: imagePath, eventHandlers: [failureHandler])
        let failureDescriptions = failureHandler.relationshipFailureDescriptions + undispatchedFailureDescriptions
        if failureDescriptions.isEmpty {
            searchedImagePaths.insert(imagePath)
        } else {
            incompletelyReadImagePaths.append(imagePath)
            reportIncompletelyReadImage(at: imagePath, failureDescriptions)
        }
    }

    /// Inserts an image named by the request, or a dependency of one. The
    /// host's handlers hear of most failures; the ones without an event are
    /// reported here.
    private mutating func insertTablesOfNamedImage(_ machOFile: MachOFile, imagePath: String) async throws {
        let undispatchedFailureDescriptions = try await insertTables(of: machOFile, imagePath: imagePath, eventHandlers: output.indexEventHandlers(forInputLabeled: imagePath.lastPathComponent))
        if !undispatchedFailureDescriptions.isEmpty {
            reportIncompletelyReadImage(at: imagePath, undispatchedFailureDescriptions)
        }
        searchedImagePaths.insert(imagePath)
    }

    private func reportIncompletelyReadImage(at imagePath: String, _ failureDescriptions: [String]) {
        output.reportWarning("warning: \(imagePath) could not be read in full: \(failureDescriptions.joined(separator: "; "))")
    }

    /// Indexes the image for the languages it has metadata of. A kernel has
    /// none of Objective-C, and at its addresses that index would stop the
    /// process.
    ///
    /// - Returns: What could not be read of the image and is missing from its
    ///   tables without the event handlers being told: anything on the
    ///   Objective-C side, and one list on the Swift side.
    private mutating func insertTables(of machOFile: MachOFile, imagePath: String, eventHandlers: [any SwiftIndexEvents.Handler]) async throws -> [String] {
        var failureDescriptions: [String] = []
        var classesWithoutClassObject: [ObjCSuppliedClass] = []
        if machOFile.hasSwiftRelationshipMetadata {
            // No search paths: what an index reads from a dependency are facts
            // about members (property wrappers, overrides), which no
            // relationship depends on.
            let swiftIndexer = SwiftDeclarationIndexer(
                configuration: SwiftDeclarationIndexConfiguration(showCImportedTypes: true, dependencySearchPaths: []),
                eventHandlers: eventHandlers,
                in: machOFile
            )
            try await swiftIndexer.prepare()
            try await graph.insert(SwiftRelationshipTable(indexer: swiftIndexer, imagePath: imagePath))
            // While the indexer lives, because finding them fills caches of the
            // image that go with it.
            classesWithoutClassObject = ObjCSuppliedClass.swiftClassesWithoutClassObjects(in: machOFile)
            if machOFile.swift.hasUnreadableSecondTypeList {
                failureDescriptions.append("__swift5_types2 could not be read")
            }
        }
        if machOFile.hasObjCRelationshipMetadata {
            let failureDetector = ObjCIndexingFailureDetector()
            // The Swift table answers for the supplied classes. The index is told
            // of them for the categories on their stubs, which it could not read
            // otherwise once the local symbols are stripped.
            let objcIndexer = ObjCInterfaceIndexer(
                machO: machOFile,
                imagePath: imagePath,
                suppliedClasses: classesWithoutClassObject,
                recordsRelationships: true,
                eventHandler: { failureDetector.handle($0) }
            )
            try await objcIndexer.prepare()
            if let objcTable = objcIndexer.relationshipTable {
                graph.insert(objcTable)
            }
            failureDescriptions += failureDetector.failureDescriptions(for: machOFile)
        }
        return failureDescriptions
    }

    // MARK: - Dependencies

    /// The dependency exporting the declaration of `type`, the nearest first.
    private mutating func dependencyImage(declaring type: RelatedType) -> MachOFile? {
        guard let symbolName = type.exportedDeclarationSymbolName else { return nil }
        return locatedDependencyImages().first { machOFile in
            // An umbrella framework lists what it re-exports too, without an
            // offset: the declaration is in another image.
            machOFile.exportTrie?.search(by: symbolName)?.offset != nil
        }
    }

    private mutating func locatedDependencyImages() -> [MachOFile] {
        if let dependencyImages { return dependencyImages }
        var locatedImages: [MachOFile] = []
        for rootImage in rootImages {
            // Transitive: a superclass of a superclass is declared by a
            // dependency's dependency, which the root need not link itself.
            let closure = DependencyClosure(
                root: rootImage,
                searchPaths: dependencySearchPaths + DependencySearchPath.inferred(forRoot: rootImage) + [.systemDyldSharedCache],
                traversal: .transitive
            )
            for loadFailure in closure.searchPathLoadFailures {
                output.reportWarning("warning: dependency search path \(loadFailure.searchPath) could not be opened: \(loadFailure.error)")
            }
            locatedImages += closure.images
        }
        dependencyImages = locatedImages
        return locatedImages
    }
}

extension RelatedType {
    /// The symbol the image declaring the type exports for another image to
    /// name it by. `nil` for an Objective-C protocol, which has none: every
    /// image naming one carries a copy of it.
    fileprivate var exportedDeclarationSymbolName: String? {
        switch kind {
        case .objcClass: "_OBJC_CLASS_$_\(name)"
        case .objcProtocol: nil
        case .swiftClass, .swiftStruct, .swiftEnum: "_$s\(name)Mn"
        // A protocol descriptor's symbol has no operator for the kind of the
        // context it describes: `…4ViewP` becomes `…4ViewMp`. The standard
        // library's short names (`SQ`) have none to drop.
        case .swiftProtocol: "_$s\(name.hasSuffix("P") ? String(name.dropLast()) : name)Mp"
        }
    }
}
