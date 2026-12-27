#if os(macOS)

import Foundation
import SwiftSectionFixtureSupport
import MachOFoundation
import MachOKit
@testable import SwiftSectionKit
import Testing
import TypeRelationships

/// `swift-section relationships --search-entire-cache` (evolution proposal
/// `type-relationship-queries`). A whole cache takes minutes, so the images are
/// compiled ones passed off as a cache's; the last tests are what a real cache
/// adds to that.
@Suite
struct EntireDyldSharedCacheSearchTests {
    private static let cachePath = "/caches/dyld_shared_cache_arm64e"

    /// Exports a function and declares no type.
    private static func imageWithoutTypes() throws -> SearchableImage {
        let path = try FixtureCompiler.shared.dynamicLibrary(named: "WithoutTypes", language: .c, source: "int answer(void) { return 42; }").path
        return searchableImage(at: path)
    }

    private static func searchableImage(at path: String) -> SearchableImage {
        SearchableImage(imagePath: path) { try MachOFile(url: URL(fileURLWithPath: path)) }
    }

    private static func searchableImage(_ image: TypeHierarchyFixture.Image) throws -> SearchableImage {
        try searchableImage(at: TypeHierarchyFixture.path(of: image))
    }

    private static func dependentImageWithUnreadableConformances() throws -> URL {
        try CompiledFixtureCopies.patchedCopy(of: URL(fileURLWithPath: TypeHierarchyFixture.path(of: .dependent))) { bytes, machOFile in
            let conformances = try #require(machOFile.sections64.first { $0.sectionName == "__swift5_proto" })
            CompiledFixtureCopies.write(Int32.max, at: Int(conformances.offset), in: &bytes)
        }
    }

    private static func request(
        for typeName: String,
        source: MachOSource = .systemDyldSharedCache(image: .name("AppKit")),
        isRecursive: Bool = false,
        report: RelationshipReport = .text,
        destination: ProductDestination = .output
    ) -> TypeRelationshipsRequest {
        TypeRelationshipsRequest(typeName: typeName, source: source, searchScope: .entireDyldSharedCache, isRecursive: isRecursive, report: report, destination: destination)
    }

    private static func output(
        of typeName: String,
        in images: [SearchableImage],
        besides standaloneFile: MachOFile? = nil,
        report: RelationshipReport = .text
    ) async throws -> RecordingOutput {
        let output = RecordingOutput()
        try await request(for: typeName, report: report)
            .search(DyldSharedCacheImages(cachePath: cachePath, images: images), besides: standaloneFile, output: output)
        return output
    }

    // MARK: - Report

    @Test("The first line has the number of images and the cache, not their names; one without types counts and is not indexed")
    func report() async throws {
        let output = try await Self.output(of: "Panel", in: [Self.imageWithoutTypes(), Self.searchableImage(.base), Self.searchableImage(.dependent)])
        #expect(output.printedProduct == """
        // Searched 3 images: /caches/dyld_shared_cache_arm64e
        HierarchyBase.Panel (Swift class, libHierarchyBase.dylib)
          HierarchyDependent.Namespace.Token  libHierarchyDependent.dylib
          HierarchyDependent.SidePanel        libHierarchyDependent.dylib

        """)
        #expect(output.indexingLabels == ["libHierarchyBase.dylib", "libHierarchyDependent.dylib"])
        #expect(output.messages(of: .warning).isEmpty)
    }

    @Test("A standalone file is searched beside the cache and named in the first line")
    func standaloneFile() async throws {
        let standaloneFile = try MachOFile(url: URL(fileURLWithPath: TypeHierarchyFixture.path(of: .dependent)))
        let output = try await Self.output(of: "Panel", in: [Self.searchableImage(.base)], besides: standaloneFile)
        #expect(output.printedProduct.hasPrefix("// Searched 2 images: libHierarchyDependent.dylib and /caches/dyld_shared_cache_arm64e\n"))
        #expect(output.printedProduct.contains("  HierarchyDependent.SidePanel        libHierarchyDependent.dylib\n"))
    }

    @Test("The JSON has the path of every image searched, the cache's, and those of the images not read in full")
    func json() async throws {
        let images = try [Self.imageWithoutTypes(), Self.searchableImage(.base), Self.searchableImage(at: "/nonexistent/Kit"), Self.searchableImage(.dependent)]
        let product = try await Self.output(of: "Panel", in: images, report: .json).printedProduct
        let document = try JSONDecoder().decode(DecodedRelationshipReport.self, from: Data(product.utf8))
        #expect(document.searchedImagePaths == images.map(\.imagePath).filter { $0 != "/nonexistent/Kit" }.sorted())
        #expect(document.searchedDyldSharedCache == .init(path: Self.cachePath, incompletelyReadImagePaths: ["/nonexistent/Kit"]))
        #expect(document.results.first?.nodes.map(\.type.qualifiedName) == ["HierarchyDependent.Namespace.Token", "HierarchyDependent.SidePanel"])
    }

    @Test("A name none of the images has is an error that does not list a cache's thousands of images")
    func unknownType() async throws {
        let library = try Self.imageWithoutTypes()
        let images = (1 ... 30).map { SearchableImage(imagePath: "/usr/lib/lib\($0).dylib", open: library.open) }
        let error = await #expect(throws: TypeRelationshipsRequestError.self) {
            try await Self.output(of: "Nowhere", in: images)
        }
        #expect(error?.localizedDescription == "No class, protocol, struct or enum named 'Nowhere' in the 30 images searched.")
    }

    // MARK: - Images That Cannot Be Read

    @Test("An image that cannot be opened is reported and skipped, and the first line counts it")
    func unreadableImage() async throws {
        let output = try await Self.output(of: "Panel", in: [Self.searchableImage(at: "/nonexistent/Kit"), Self.searchableImage(.base), Self.searchableImage(.dependent)])
        #expect(output.printedProduct.hasPrefix("// Searched 2 images: /caches/dyld_shared_cache_arm64e; 1 more could not be read in full\nHierarchyBase.Panel "))
        #expect(output.printedProduct.contains("HierarchyDependent.SidePanel"))
        let warnings = output.messages(of: .warning)
        #expect(warnings.count == 1)
        #expect(warnings.first?.hasPrefix("warning: /nonexistent/Kit could not be read: ") == true)
    }

    /// Indexing goes on without a list it cannot read, and tells its event
    /// handlers alone.
    @Test("An image with an unreadable conformance list is reported and counted, and what else it declares is found")
    func partlyReadableImage() async throws {
        let damagedImageURL = try Self.dependentImageWithUnreadableConformances()
        let output = try await Self.output(of: "Panel", in: [Self.searchableImage(.base), Self.searchableImage(at: damagedImageURL.path)])
        #expect(output.printedProduct.hasPrefix("// Searched 1 image: /caches/dyld_shared_cache_arm64e; 1 more could not be read in full\n"))
        #expect(output.printedProduct.contains("HierarchyDependent.SidePanel"))
        let warnings = output.messages(of: .warning)
        #expect(warnings.count == 1)
        #expect(warnings.first?.hasPrefix("warning: \(damagedImageURL.path) could not be read in full: extraction failed for protocolConformances: ") == true)
    }

    /// The library that reads the lists takes one it cannot read for an empty
    /// one, and tells nobody.
    @Test("An image with an unreadable Objective-C list is reported and counted", arguments: [
        "__objc_classlist", "__objc_nlclslist", "__objc_protolist", "__objc_catlist", "__objc_nlcatlist",
    ])
    func unreadableObjCList(sectionName: String) async throws {
        let damagedImageURL = try ObjCRelationshipFixture.copyWithUnreadableList(in: sectionName)
        try await Self.expectIncompletelyRead(damagedImageURL, because: "\(sectionName) could not be read")
    }

    @Test("An image with an Objective-C list some entries of which lead nowhere is reported and counted", arguments: [
        ("__objc_classlist", 2), ("__objc_nlclslist", 1), ("__objc_protolist", 2), ("__objc_catlist", 1), ("__objc_nlcatlist", 1),
    ])
    func unreadableObjCListEntry(sectionName: String, entryCount: Int) async throws {
        let damagedImageURL = try ObjCRelationshipFixture.copyWithUnreadableEntry(in: sectionName)
        try await Self.expectIncompletelyRead(damagedImageURL, because: "1 of \(entryCount) entries of \(sectionName) could not be read")
    }

    @Test("An image with a class, protocol or category that cannot be read is reported and counted", arguments: [
        (ObjCRelationshipFixture.Declaration.class, "1 of 2 Objective-C classes could not be read"),
        (.protocol, "1 of 2 Objective-C protocols could not be read"),
        (.category, "1 of 1 Objective-C categories could not be read"),
    ])
    func unreadableObjCDeclaration(declaration: ObjCRelationshipFixture.Declaration, expectedReason: String) async throws {
        let damagedImageURL = try ObjCRelationshipFixture.copyWithUnreadableDeclaration(declaration)
        try await Self.expectIncompletelyRead(damagedImageURL, because: expectedReason)
    }

    /// The compiler lists the types that cannot be copied apart from the others,
    /// and the reader takes that list for an empty one when it cannot read it.
    @Test("An image with an unreadable list of noncopyable types is reported and counted, one with a readable list is not", arguments: [true, false])
    func noncopyableTypeList(isReadable: Bool) async throws {
        let libraryURL = try FixtureCompiler.shared.dynamicLibrary(
            named: "NoncopyableTypes",
            language: .swift,
            source: "public class Easel {}\npublic struct Handle: ~Copyable {}",
            arguments: ["-swift-version", "5"]
        )
        let imageURL = try CompiledFixtureCopies.patchedCopy(of: libraryURL) { bytes, _ in
            guard !isReadable else { return }
            try CompiledFixtureCopies.placeContentsBeyondEnd(ofSection: "__swift5_types2", inSegment: "__TEXT", in: &bytes)
        }
        let output = try await Self.output(of: "Easel", in: [Self.searchableImage(at: imageURL.path)])
        #expect(output.printedProduct.hasPrefix("// Searched \(isReadable ? "1 image: /caches/dyld_shared_cache_arm64e" : "0 images: /caches/dyld_shared_cache_arm64e; 1 more could not be read in full")\nNoncopyableTypes.Easel "))
        #expect(output.messages(of: .warning) == (isReadable ? [] : ["warning: \(imageURL.path) could not be read in full: __swift5_types2 could not be read"]))
    }

    /// Such an image has the second list alone.
    @Test("The types of an image are found when none of them can be copied")
    func noncopyableTypesAlone() async throws {
        let libraryURL = try FixtureCompiler.shared.dynamicLibrary(
            named: "NoncopyableTypesAlone",
            language: .swift,
            source: "public protocol Closing: ~Copyable {}\npublic struct Handle: ~Copyable, Closing {}",
            arguments: ["-swift-version", "5"]
        )
        let output = try await Self.output(of: "Closing", in: [Self.searchableImage(at: libraryURL.path)])
        #expect(output.printedProduct == """
        // Searched 1 image: /caches/dyld_shared_cache_arm64e
        NoncopyableTypesAlone.Closing (Swift protocol, libNoncopyableTypesAlone.dylib)
          NoncopyableTypesAlone.Handle  libNoncopyableTypesAlone.dylib

        """)
        #expect(output.messages(of: .warning).isEmpty)
    }

    @Test("An Objective-C image read in full is not reported, however its classes and categories are listed twice")
    func readableObjCImage() async throws {
        let output = try await Self.output(of: "Canvas", in: [Self.searchableImage(at: ObjCRelationshipFixture.libraryURL().path)])
        #expect(output.printedProduct == """
        // Searched 1 image: /caches/dyld_shared_cache_arm64e
        Canvas (Objective-C class, libObjCRelationships.dylib)
          Easel  libObjCRelationships.dylib

        """)
        #expect(output.messages(of: .warning).isEmpty)
    }

    /// macOS 27.2 has one: AudioDSPGraph extends a class the system lacks.
    @Test("A category on a class the system does not have is nothing left unread")
    func categoryOfMissingClass() async throws {
        let imageURL = try ObjCRelationshipFixture.copyWithCategoryOfMissingClass()
        let output = try await Self.output(of: "Canvas", in: [Self.searchableImage(at: imageURL.path)])
        #expect(output.printedProduct.hasPrefix("// Searched 1 image: /caches/dyld_shared_cache_arm64e\n"))
        #expect(output.messages(of: .warning).isEmpty)
    }

    /// Searches the image at `imageURL` for a class every damaged copy of the
    /// Objective-C fixture still declares or refers to.
    private static func expectIncompletelyRead(_ imageURL: URL, because expectedReason: String, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let output = try await output(of: "NSObject", in: [searchableImage(at: imageURL.path), searchableImage(.base)])
        #expect(output.printedProduct.hasPrefix("// Searched 1 image: /caches/dyld_shared_cache_arm64e; 1 more could not be read in full\n"), sourceLocation: sourceLocation)
        #expect(output.messages(of: .warning) == ["warning: \(imageURL.path) could not be read in full: \(expectedReason)"], sourceLocation: sourceLocation)
    }

    @Test("A standalone file not read in full is reported and counted like an image of the cache")
    func partlyReadableStandaloneFile() async throws {
        let damagedImageURL = try Self.dependentImageWithUnreadableConformances()
        let images = try [Self.searchableImage(.base)]
        let output = try await Self.output(of: "Panel", in: images, besides: MachOFile(url: damagedImageURL))
        #expect(output.printedProduct.hasPrefix("// Searched 1 image: /caches/dyld_shared_cache_arm64e; 1 more could not be read in full\n"))
        #expect(output.printedProduct.contains("HierarchyDependent.SidePanel"))
        let warnings = output.messages(of: .warning)
        #expect(warnings.count == 1)
        #expect(warnings.first?.hasPrefix("warning: \(damagedImageURL.path) could not be read in full: extraction failed for protocolConformances: ") == true)

        let product = try await Self.output(of: "Panel", in: images, besides: MachOFile(url: damagedImageURL), report: .json).printedProduct
        let document = try JSONDecoder().decode(DecodedRelationshipReport.self, from: Data(product.utf8))
        #expect(document.searchedImagePaths == images.map(\.imagePath))
        #expect(document.searchedDyldSharedCache == .init(path: Self.cachePath, incompletelyReadImagePaths: [damagedImageURL.path]))
    }

    // MARK: - Destination

    /// Cancelled once anything is indexed, so that a check that comes too late
    /// does not take the minutes a cache does.
    @Test("A path that cannot be written to is the error writing there is, before anything is indexed", arguments: UnwritableDestination.allCases)
    func unwritableDestination(_ destination: UnwritableDestination) async throws {
        try await destination.withPath { path in
            let expectedError = try #require(UnwritableDestination.writeError(at: path))
            let request = Self.request(for: "Panel", source: try TypeHierarchyFixture.source(of: .base), destination: .file(path: path))
            let output = CancellingOutput(progressPrefix: "")
            let error = await #expect(throws: CocoaError.self) {
                try await Task { try await request.run(output: output) }.value
            }
            #expect(error?.code == expectedError.code)
            #expect(error?.localizedDescription == expectedError.localizedDescription)
            #expect(output.recordingOutput.messages(of: .progress).isEmpty)
        }
    }

    // MARK: - One Image at a Time

    /// Everything an index is made of holds on to the file it reads.
    @Test("An image is closed before the next one is opened")
    func oneImageAtATime() async throws {
        let openedImages = OpenedImages()
        // Copies, because another suite may be indexing the originals and
        // share the caches of an image.
        let images = try TypeHierarchyFixture.Image.allCases.map { image in
            let copyURL = try CompiledFixtureCopies.patchedCopy(of: URL(fileURLWithPath: TypeHierarchyFixture.path(of: image))) { _, _ in }
            return SearchableImage(imagePath: copyURL.path) { try openedImages.open(copyURL) }
        }
        let output = try await Self.output(of: "NSObject", in: images)
        #expect(output.printedProduct.contains("HierarchyDependent.Listener"))
        #expect(openedImages.numbersStillOpenAtEachOpening == [0, 0, 0])
        #expect(openedImages.numberStillOpen == 0)
    }

    // MARK: - Progress

    @Test("Progress says which image of how many every hundred images, and stays out of the product")
    func progress() async throws {
        let library = try Self.imageWithoutTypes()
        let emptyImages = (1 ... 248).map { SearchableImage(imagePath: "/usr/lib/lib\($0).dylib", open: library.open) }
        let output = try await Self.output(of: "Panel", in: emptyImages + [Self.searchableImage(.base), Self.searchableImage(.dependent)])
        #expect(output.messages(of: .progress) == [
            "Searching image 1 of 250, lib1.dylib…",
            "Searching image 101 of 250, lib101.dylib…",
            "Searching image 201 of 250, lib201.dylib…",
        ])
        #expect(output.products.count == 1)
        #expect(!output.printedProduct.contains("Searching"))
    }

    // MARK: - Cancellation

    @Test("Cancelled, the search throws and neither blames an image nor reports half an answer", arguments: [false, true])
    func cancellation(failsToOpen: Bool) async throws {
        let output = RecordingOutput()
        await #expect(throws: CancellationError.self) {
            try await Task {
                let baseImage = try Self.searchableImage(.base)
                let cancellingImage = SearchableImage(imagePath: "/usr/lib/cancelling.dylib") {
                    withUnsafeCurrentTask { $0?.cancel() }
                    if failsToOpen { throw CocoaError(.fileReadUnknown) }
                    return try baseImage.open()
                }
                try await Self.request(for: "Panel").search(DyldSharedCacheImages(cachePath: Self.cachePath, images: [cancellingImage, baseImage]), output: output)
            }.value
        }
        #expect(output.products.isEmpty)
        #expect(output.messages(of: .warning).isEmpty)
    }

    // MARK: - The Running System's Cache

    @Test("A cache's images are found and read by their install paths")
    func imagesOfACache() async throws {
        let dyldCache = try #require(FullDyldCache.cachedHost)
        let cacheImages = DyldSharedCacheImages(of: dyldCache)
        #expect(cacheImages.images.count == dyldCache.imageInfos?.count)
        #expect(Set(cacheImages.images.map(\.imagePath)).count == cacheImages.images.count)

        let namedImages = cacheImages.images.filter { $0.imagePath.hasSuffix("/ScreenSaver") || $0.imagePath == "/usr/lib/libobjc.A.dylib" }
        let searchedImages = Array(cacheImages.images.prefix(5)) + namedImages
        let output = RecordingOutput()
        try await Self.request(for: "ScreenSaverView").search(DyldSharedCacheImages(cachePath: cacheImages.cachePath, images: searchedImages), output: output)
        #expect(output.printedProduct.hasPrefix("// Searched \(Set(searchedImages.map(\.imagePath)).count) images: \(dyldCache.url.path)\nScreenSaverView (Objective-C class, ScreenSaver)\n"))
        #expect(output.messages(of: .warning).isEmpty)
    }

    /// Cancelled at the first image: which images there are to search is known
    /// by then.
    @Test("An image of a cache is searched for in that cache, a file in itself and the running system's cache", arguments: [false, true])
    func imagesOfTheRequest(isFile: Bool) async throws {
        let imageCount = try #require(FullDyldCache.cachedHost?.imageInfos?.count)
        let source: MachOSource = isFile ? try TypeHierarchyFixture.source(of: .base) : .systemDyldSharedCache(image: .name("libobjc.A"))
        let output = CancellingOutput(progressPrefix: "Searching image 1 of")
        await #expect(throws: CancellationError.self) {
            try await Task { try await Self.request(for: "Panel", source: source).run(output: output) }.value
        }
        let progress = output.recordingOutput.messages(of: .progress)
        #expect(progress.dropLast() == (isFile ? ["Indexing libHierarchyBase.dylib…"] : []))
        #expect(progress.last?.hasPrefix("Searching image 1 of \(imageCount), ") == true)
    }
}

// MARK: - Support

/// Opens images and tells how many of them somebody still holds on to.
///
/// `@unchecked Sendable`: every access goes through `lock`.
private final class OpenedImages: @unchecked Sendable {
    private struct WeakImage {
        weak var machOFile: MachOFile?
    }

    private let lock = NSLock()
    private var images: [WeakImage] = []
    private var recordedNumbersStillOpen: [Int] = []

    func open(_ url: URL) throws -> MachOFile {
        let machOFile = try MachOFile(url: url)
        lock.withLock {
            recordedNumbersStillOpen.append(images.count { $0.machOFile != nil })
            images.append(WeakImage(machOFile: machOFile))
        }
        return machOFile
    }

    var numberStillOpen: Int {
        lock.withLock { images.count { $0.machOFile != nil } }
    }

    /// How many of the images opened earlier were open when each was.
    var numbersStillOpenAtEachOpening: [Int] {
        lock.withLock { recordedNumbersStillOpen }
    }
}

/// Cancels the task it is told a certain progress line in.
private struct CancellingOutput: SwiftSectionOutput {
    let progressPrefix: String
    let recordingOutput = RecordingOutput()

    func write(_ product: SwiftSectionProduct) {
        recordingOutput.write(product)
    }

    func report(_ diagnostic: SwiftSectionDiagnostic) {
        recordingOutput.report(diagnostic)
        if diagnostic.message.hasPrefix(progressPrefix) {
            withUnsafeCurrentTask { $0?.cancel() }
        }
    }
}

#endif
