#if os(macOS)

import Foundation
import MachOFoundation
import MachOKit
@testable import SwiftSectionKit
import Testing
import TypeRelationships

/// `swift-section relationships` from the request to the report (evolution
/// proposal `type-relationship-queries`), over the images
/// `RelationshipRequestTests` asks the opposite question of. Which types a
/// relationship leads to is `TypeRelationshipsTests`' business; here it is
/// which images are searched and how the answer is written.
@Suite
struct TypeRelationshipsRequestTests {
    /// Runs a request on `image`, with `additionalImages` searched as well.
    private static func output(
        of typeName: String,
        in image: TypeHierarchyFixture.Image = .base,
        and additionalImages: [TypeHierarchyFixture.Image] = [],
        isRecursive: Bool = false,
        report: RelationshipReport = .text,
        destination: ProductDestination = .output
    ) async throws -> RecordingOutput {
        let output = RecordingOutput()
        let request = try TypeRelationshipsRequest(
            typeName: typeName,
            source: TypeHierarchyFixture.source(of: image),
            searchScope: .images(additional: additionalImages.map(TypeHierarchyFixture.source(of:))),
            isRecursive: isRecursive,
            report: report,
            destination: destination
        )
        try await request.run(output: output)
        return output
    }

    /// The line that names both images. They come in the order of their paths,
    /// and each is in a directory numbered in the order the fixtures were
    /// compiled in: `10-…` comes before `9-…`.
    private static func searchedImagesLine() throws -> String {
        let imagePaths = try [TypeHierarchyFixture.Image.base, .dependent].map(TypeHierarchyFixture.path(of:)).sorted()
        return "// Searched 2 images: \(imagePaths.map { URL(fileURLWithPath: $0).lastPathComponent }.joined(separator: ", "))"
    }

    // MARK: - Text

    @Test("A class prints the images searched, itself with its kind, then its direct subclasses beside their images")
    func directSubclasses() async throws {
        let searchedImagesLine = try Self.searchedImagesLine()
        let output = try await Self.output(of: "Panel", and: [.dependent])
        #expect(output.printedProduct == """
        \(searchedImagesLine)
        HierarchyBase.Panel (Swift class, libHierarchyBase.dylib)
          HierarchyDependent.Namespace.Token  libHierarchyDependent.dylib
          HierarchyDependent.SidePanel        libHierarchyDependent.dylib

        """)
    }

    @Test("Recursively, a class prints the subclasses of its subclasses under them")
    func transitiveSubclasses() async throws {
        let searchedImagesLine = try Self.searchedImagesLine()
        let blocks = try await Self.output(of: "NSObject", and: [.dependent], isRecursive: true).printedProduct.components(separatedBy: "\n\n")
        #expect(blocks.first == """
        \(searchedImagesLine)
        NSObject (Objective-C class, not declared in the images searched)
          HierarchyBase.Panel                   libHierarchyBase.dylib
            HierarchyDependent.Namespace.Token  libHierarchyDependent.dylib
            HierarchyDependent.SidePanel        libHierarchyDependent.dylib
          HierarchyDependent.Listener           libHierarchyDependent.dylib
        """)
    }

    /// `SidePanel` and `Token` conform to `Marking` and thereby to `Readable`,
    /// which the compiler records as well.
    @Test("A protocol prints the types with a conformance to it, and no protocol refining it")
    func conformingTypes() async throws {
        let searchedImagesLine = try Self.searchedImagesLine()
        let output = try await Self.output(of: "Readable", and: [.dependent])
        #expect(output.printedProduct == """
        \(searchedImagesLine)
        HierarchyBase.Readable (Swift protocol, libHierarchyBase.dylib)
          HierarchyDependent.Choice     libHierarchyDependent.dylib
          HierarchyDependent.SidePanel  libHierarchyDependent.dylib
          HierarchyDependent.Token      libHierarchyDependent.dylib

        """)
    }

    @Test("Recursively, every protocol lists its conforming types, then the protocols refining it")
    func refiningProtocols() async throws {
        let searchedImagesLine = try Self.searchedImagesLine()
        let output = try await Self.output(of: "Readable", and: [.dependent], isRecursive: true)
        #expect(output.printedProduct == """
        \(searchedImagesLine)
        HierarchyBase.Readable (Swift protocol, libHierarchyBase.dylib)
          HierarchyDependent.Choice              libHierarchyDependent.dylib
          HierarchyDependent.SidePanel           libHierarchyDependent.dylib
          HierarchyDependent.Token               libHierarchyDependent.dylib
          protocol HierarchyBase.Writable        libHierarchyBase.dylib
            HierarchyDependent.SidePanel         libHierarchyDependent.dylib
            HierarchyDependent.Token             libHierarchyDependent.dylib
            protocol HierarchyDependent.Marking  libHierarchyDependent.dylib
              HierarchyDependent.SidePanel       libHierarchyDependent.dylib
              HierarchyDependent.Token           libHierarchyDependent.dylib

        """)
    }

    @Test("Finding nothing is said in so many words, and of which images", arguments: [
        ("Panel", false, "HierarchyBase.Panel (Swift class, libHierarchyBase.dylib)\n  // No subclasses in the image searched"),
        ("Readable", false, "HierarchyBase.Readable (Swift protocol, libHierarchyBase.dylib)\n  // No conforming types in the image searched"),
        ("Writable", true, "HierarchyBase.Writable (Swift protocol, libHierarchyBase.dylib)\n  // No conforming types or refining protocols in the image searched"),
    ])
    func nothingFound(typeName: String, isRecursive: Bool, expectedBlock: String) async throws {
        let output = try await Self.output(of: typeName, isRecursive: isRecursive)
        #expect(output.printedProduct == "// Searched 1 image: libHierarchyBase.dylib\n\(expectedBlock)\n")
    }

    @Test("Every type of the name is printed; a struct says that nothing can derive from it")
    func homonyms() async throws {
        let output = try await Self.output(of: "Token", in: .dependent)
        #expect(output.printedProduct == """
        // Searched 1 image: libHierarchyDependent.dylib
        HierarchyDependent.Namespace.Token (Swift class, libHierarchyDependent.dylib)
          // No subclasses in the image searched

        HierarchyDependent.Token (Swift struct, libHierarchyDependent.dylib)
          // A struct has neither subclasses nor conforming types

        """)
    }

    /// Written by hand, for one image searched and for several.
    @Test("A listed type none of the images searched declares says so, which is no failed lookup as in a hierarchy", arguments: [
        (["/a/libBase.dylib"], "- (not declared in the image searched)"),
        (["/a/libBase.dylib", "/b/libOther.dylib"], "- (not declared in the images searched)"),
    ])
    func undeclaredType(searchedImagePaths: [String], expectedImage: String) {
        let listedType = RelatedType(kind: .objcClass, name: "NSURL", qualifiedName: "NSURL", imagePath: nil)
        let document = RelationshipReportDocument(
            searchedImagePaths: searchedImagePaths,
            results: [.init(type: RelatedType(kind: .objcProtocol, name: "Writing", qualifiedName: "Writing", imagePath: "/a/libBase.dylib"), nodes: [RelationshipNode(type: listedType)])]
        )
        #expect(document.relationshipsText(isRecursive: false).hasSuffix("\nWriting (Objective-C protocol, libBase.dylib)\n  NSURL  \(expectedImage)"))
        #expect(document.hierarchyText.hasSuffix("\n  NSURL           - (declaring image not found)"))
    }

    // MARK: - Images

    @Test("A type another image declares is found, and that image is not indexed for it")
    func typeOfAnotherImage() async throws {
        let output = try await Self.output(of: "HierarchyBase.Panel", in: .dependent)
        #expect(output.printedProduct == """
        // Searched 1 image: libHierarchyDependent.dylib
        HierarchyBase.Panel (Swift class, not declared in the image searched)
          HierarchyDependent.Namespace.Token  libHierarchyDependent.dylib
          HierarchyDependent.SidePanel        libHierarchyDependent.dylib

        """)
        #expect(output.indexingLabels == ["libHierarchyDependent.dylib"])
    }

    @Test("An image named twice is searched once, by another path to its file too")
    func imageNamedTwice() async throws {
        let directoryURL = try FixtureFiles.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directoryURL) }
        let linkURL = directoryURL.appendingPathComponent("link.dylib")
        try FileManager.default.createSymbolicLink(atPath: linkURL.path, withDestinationPath: TypeHierarchyFixture.path(of: .base))

        let output = RecordingOutput()
        try await TypeRelationshipsRequest(
            typeName: "Panel",
            source: TypeHierarchyFixture.source(of: .base),
            searchScope: .images(additional: [TypeHierarchyFixture.source(of: .base), .file(path: linkURL.path, architecture: nil)])
        ).run(output: output)
        #expect(output.printedProduct.hasPrefix("// Searched 1 image: libHierarchyBase.dylib\n"))
        #expect(output.indexingLabels == ["libHierarchyBase.dylib"])
    }

    /// Of the running system's cache, whose images have no file to be read from
    /// instead.
    @Test("Beside an image of a cache, a name and an install path both lead to the cache's image")
    func imagesOfTheSameCache() async throws {
        let cachePath = try #require(FullDyldCache.cachedHost).url.path
        let systemSource = MachOSource.systemDyldSharedCache(image: .name("ScreenSaver"))
        let cacheFileSource = MachOSource.dyldSharedCache(cachePath: cachePath, image: .name("ScreenSaver"))
        for (source, namedImage) in [
            (systemSource, MachOSource.systemDyldSharedCache(image: .name("libobjc.A"))),
            (cacheFileSource, .dyldSharedCache(cachePath: cachePath, image: .name("libobjc.A"))),
        ] {
            let output = RecordingOutput()
            try await TypeRelationshipsRequest(
                typeName: "ScreenSaverView",
                source: source,
                searchScope: .images(additional: [namedImage, .file(path: "/usr/lib/libobjc.A.dylib", architecture: nil)])
            ).run(output: output)
            #expect(output.printedProduct.hasPrefix("// Searched 2 images: ScreenSaver, libobjc.A.dylib\nScreenSaverView (Objective-C class, ScreenSaver)\n"))
        }
    }

    // MARK: - Errors

    @Test("An image to search that cannot be read is an error naming it, before anything is indexed", arguments: [
        MachOSource.file(path: "/nonexistent/Kit", architecture: nil),
        .systemDyldSharedCache(image: .name("NoSuchImageInAnyCache")),
    ])
    func unreadableSearchImage(additionalSource: MachOSource) async throws {
        for source in [try TypeHierarchyFixture.source(of: .base), .systemDyldSharedCache(image: .name("ScreenSaver"))] {
            let output = RecordingOutput()
            let request = TypeRelationshipsRequest(typeName: "Panel", source: source, searchScope: .images(additional: [additionalSource]))
            let error = await #expect(throws: TypeRelationshipsRequestError.self) {
                try await request.run(output: output)
            }
            guard case .searchImageNotReadable(let unreadableSource, _) = error else {
                Issue.record("unexpected error \(String(describing: error))")
                continue
            }
            #expect(unreadableSource == additionalSource)
            #expect(error?.localizedDescription.contains(additionalSource == .file(path: "/nonexistent/Kit", architecture: nil) ? "/nonexistent/Kit" : "NoSuchImageInAnyCache") == true)
            #expect(output.indexingLabels.isEmpty)
            #expect(output.products.isEmpty)
        }
    }

    @Test("A name no image searched has is an error listing all of them")
    func unknownType() async throws {
        let searchedImagePaths = try [TypeHierarchyFixture.Image.base, .dependent].map(TypeHierarchyFixture.path(of:))
        let error = await #expect(throws: TypeRelationshipsRequestError.self) {
            try await Self.output(of: "Nowhere", and: [.dependent])
        }
        guard case .typeNotFound("Nowhere", let reportedImagePaths) = error else {
            Issue.record("unexpected error \(String(describing: error))")
            return
        }
        #expect(Set(reportedImagePaths) == Set(searchedImagePaths))
        #expect(searchedImagePaths.allSatisfy { error?.localizedDescription.contains($0) == true })
    }

    // MARK: - JSON and Destinations

    @Test("The JSON decodes into the library's types, with every image searched in full")
    func json() async throws {
        let product = try await Self.output(of: "Writable", and: [.dependent, .unrelated], isRecursive: true, report: .json).printedProduct
        let document = try JSONDecoder().decode(DecodedRelationshipReport.self, from: Data(product.utf8))
        #expect(document.formatVersion == 1)
        #expect(document.searchedDyldSharedCache == nil)
        #expect(Set(document.searchedImagePaths) == Set(try TypeHierarchyFixture.Image.allCases.map(TypeHierarchyFixture.path(of:))))

        let result = try #require(document.results.first)
        #expect(document.results.count == 1)
        #expect(result.type.kind == .swiftProtocol)
        #expect(result.type.imagePath == (try TypeHierarchyFixture.path(of: .base)))
        #expect(result.nodes.map(\.type.qualifiedName) == ["HierarchyDependent.SidePanel", "HierarchyDependent.Token", "HierarchyDependent.Marking"])
        #expect(result.nodes.last?.children.map(\.type.qualifiedName) == ["HierarchyDependent.SidePanel", "HierarchyDependent.Token"])
        #expect(result.nodes.allSatisfy { $0.type.imagePath?.hasSuffix("/libHierarchyDependent.dylib") == true })
    }

    @Test("In the JSON finding nothing is an empty list")
    func jsonWithoutNodes() async throws {
        let product = try await Self.output(of: "Panel", report: .json).printedProduct
        let document = try JSONDecoder().decode(DecodedRelationshipReport.self, from: Data(product.utf8))
        #expect(document.results.map(\.type.qualifiedName) == ["HierarchyBase.Panel"])
        #expect(document.results.first?.nodes.isEmpty == true)
    }

    @Test("A file destination gets the report and leaves the output with diagnostics alone")
    func fileDestination() async throws {
        let directoryURL = try FixtureFiles.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directoryURL) }
        let reportURL = directoryURL.appendingPathComponent("relationships.txt")
        let output = try await Self.output(of: "Panel", destination: .file(path: reportURL.path))
        #expect(output.products.isEmpty)
        #expect(!output.messages(of: .progress).isEmpty)
        let expectedText = try await Self.output(of: "Panel").printedProduct
        #expect(try String(contentsOf: reportURL, encoding: .utf8) + "\n" == expectedText)
    }
}

#endif
