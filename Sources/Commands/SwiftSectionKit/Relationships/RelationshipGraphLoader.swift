import Foundation
import MachODependencies
import MachOFoundation
import MachOKit
import ObjCIndexing
import ObjCMetadataSource
@_spi(Support) import SwiftIndexing
@_spi(Support) import TypeRelationships

/// Fills a `RelationshipGraph` one image at a time.
///
/// An image is indexed, its two relationship tables go into the graph, and the
/// index is released again: only one image's index is in memory at any time,
/// however many images a request reads.
struct RelationshipGraphLoader {
    private(set) var graph = RelationshipGraph()

    private let dependencySearchPaths: [DependencySearchPath]

    private let output: any SwiftSectionOutput

    /// The images inserted on request, whose dependencies are looked in.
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
        try await insertImage(source.load())
    }

    /// Inserts an image that is loaded already, as ``insertImage(from:)`` does.
    /// One the graph has already is left as it is.
    mutating func insertImage(_ machOFile: MachOFile) async throws {
        let imagePath = Self.imagePath(of: machOFile)
        guard !graph.imagePaths.contains(imagePath) else { return }
        // An install name is no path to follow links along: the cache can be
        // another system's.
        if !machOFile.isLoadedFromDyldCache {
            guard resolvedRootFilePaths.insert(URL(fileURLWithPath: imagePath).resolvingSymlinksInPath().path).inserted else { return }
        }
        output.reportProgress("Indexing \(imagePath.lastPathComponent)…")
        try await insertTables(of: machOFile, imagePath: imagePath)
        rootImages.append(machOFile)
        dependencyImages = nil
        // The new image's dependencies may have what the others' do not.
        soughtTypes = []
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
            guard !graph.imagePaths.contains(imagePath) else { continue }
            output.reportProgress("Indexing \(imagePath.lastPathComponent), which declares \(type.qualifiedName)…")
            do {
                try await insertTables(of: machOFile, imagePath: imagePath)
                hasInsertedImage = true
            } catch let error as CancellationError {
                throw error
            } catch {
                output.reportWarning("warning: \(imagePath) declares \(type.qualifiedName) but could not be indexed: \(error)")
            }
        }
        return hasInsertedImage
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

    private mutating func insertTables(of machOFile: MachOFile, imagePath: String) async throws {
        // No search paths: what an index reads from a dependency are facts
        // about members (property wrappers, overrides), which no relationship
        // depends on.
        let swiftIndexer = SwiftDeclarationIndexer(
            configuration: SwiftDeclarationIndexConfiguration(showCImportedTypes: true, dependencySearchPaths: []),
            eventHandlers: output.indexEventHandlers(forInputLabeled: imagePath.lastPathComponent),
            in: machOFile
        )
        try await swiftIndexer.prepare()
        let swiftTable = try await SwiftRelationshipTable(indexer: swiftIndexer, imagePath: imagePath)

        // While the Swift indexer lives, because finding the classes without
        // class objects fills caches of the image that go with that indexer.
        let objcIndexer = ObjCInterfaceIndexer(
            machO: machOFile,
            imagePath: imagePath,
            suppliedClasses: ObjCSuppliedClass.swiftClassesWithoutClassObjects(in: machOFile),
            recordsRelationships: true
        )
        try await objcIndexer.prepare()
        withExtendedLifetime(swiftIndexer) {}

        graph.insert(swiftTable)
        if let objcTable = objcIndexer.relationshipTable {
            graph.insert(objcTable)
        }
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
