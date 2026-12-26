#if os(macOS)

import Foundation
import MachODependencies
import MachOFoundation
@testable import SwiftSectionKit
import Testing
import TypeRelationships

/// `swift-section hierarchy` from the request to the report (evolution
/// proposal `type-relationship-queries`), over images compiled for it. The
/// levels themselves are `TypeRelationshipsTests`' business; here it is which
/// images are read for them and how they are written.
@Suite
struct RelationshipRequestTests {
    /// Runs a request on the dependent image with both its dependencies named.
    private static func output(
        of typeName: String,
        dependencies: [TypeHierarchyFixture.Image] = [.unrelated, .base],
        includesAdoptedProtocols: Bool = false,
        report: RelationshipReport = .text,
        destination: ProductDestination = .output
    ) async throws -> RecordingOutput {
        let output = RecordingOutput()
        let request = try TypeHierarchyRequest(
            typeName: typeName,
            source: TypeHierarchyFixture.source(of: .dependent),
            dependencySearchPaths: dependencies.map { .machOFile(path: try TypeHierarchyFixture.path(of: $0)) },
            includesAdoptedProtocols: includesAdoptedProtocols,
            report: report,
            destination: destination
        )
        try await request.run(output: output)
        return output
    }

    // MARK: - Text

    @Test("A class prints itself, then its superclasses, each two spaces further in and beside its image")
    func superclassChain() async throws {
        let output = try await Self.output(of: "SidePanel")
        #expect(output.printedProduct == """
        HierarchyDependent.SidePanel  libHierarchyDependent.dylib
          HierarchyBase.Panel         libHierarchyBase.dylib
            NSObject                  libobjc.A.dylib

        """)
    }

    @Test("With its protocols, every class lists what it adopts, on lines that say so")
    func adoptedProtocols() async throws {
        let output = try await Self.output(of: "SidePanel", includesAdoptedProtocols: true)
        // Each line as its name and its image, whatever its depth.
        let lines = output.printedProduct.split(separator: "\n").map { line in
            line.components(separatedBy: "  ").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        #expect(lines.contains(["protocol HierarchyDependent.Marking", "libHierarchyDependent.dylib"]))
        #expect(lines.contains(["protocol HierarchyBase.Writable", "libHierarchyBase.dylib"]))
        #expect(lines.contains(["protocol NSCopying", "libHierarchyDependent.dylib"]))
        #expect(lines.contains(["HierarchyBase.Panel", "libHierarchyBase.dylib"]))
        #expect(lines.contains(["NSObject", "libobjc.A.dylib"]))
        #expect(lines.last == ["protocol NSObject", "libobjc.A.dylib"])
    }

    /// The compiler writes an implied conformance, and the `Equatable` and
    /// `Hashable` of an enum without associated values, as records like any
    /// other.
    @Test("A protocol prints the ones it refines, a struct and an enum the ones they conform to", arguments: [
        ("Marking", """
        protocol HierarchyDependent.Marking  libHierarchyDependent.dylib
          protocol HierarchyBase.Writable    libHierarchyBase.dylib
            protocol HierarchyBase.Readable  libHierarchyBase.dylib

        """),
        ("HierarchyDependent.Choice", """
        HierarchyDependent.Choice          libHierarchyDependent.dylib
          protocol Swift.Equatable         libswiftCore.dylib
          protocol Swift.Hashable          libswiftCore.dylib
            protocol Swift.Equatable       libswiftCore.dylib
          protocol HierarchyBase.Readable  libHierarchyBase.dylib

        """),
        ("HierarchyDependent.Token", """
        HierarchyDependent.Token               libHierarchyDependent.dylib
          protocol HierarchyDependent.Marking  libHierarchyDependent.dylib
            protocol HierarchyBase.Writable    libHierarchyBase.dylib
              protocol HierarchyBase.Readable  libHierarchyBase.dylib
          protocol HierarchyBase.Writable      libHierarchyBase.dylib
            protocol HierarchyBase.Readable    libHierarchyBase.dylib
          protocol HierarchyBase.Readable      libHierarchyBase.dylib

        """),
    ])
    func otherKinds(typeName: String, expectedProduct: String) async throws {
        #expect(try await Self.output(of: typeName).printedProduct == expectedProduct)
    }

    @Test("Every type of the name is printed, whatever its kind")
    func homonyms() async throws {
        let blocks = try await Self.output(of: "Token").printedProduct.components(separatedBy: "\n\n")
        try #require(blocks.count == 2)
        #expect(blocks[0].hasPrefix("HierarchyDependent.Namespace.Token  libHierarchyDependent.dylib\n  HierarchyBase.Panel "))
        #expect(blocks[1].hasPrefix("HierarchyDependent.Token  "))
    }

    @Test("Two types of one name each say which image they are from")
    func homonymsOfTwoImages() async throws {
        let output = try await Self.output(of: "NSObject")
        #expect(Set(output.printedProduct.components(separatedBy: "\n").filter { !$0.isEmpty }) == [
            "NSObject  libobjc.A.dylib",
            "protocol NSObject  libHierarchyDependent.dylib",
        ])
    }

    @Test("A dependency's type of the same name is not printed: the name is the image's")
    func homonymInADependency() async throws {
        let output = try await Self.output(of: "Choice")
        #expect(output.printedProduct == """
        HierarchyDependent.Choice          libHierarchyDependent.dylib
          protocol Swift.Equatable         libswiftCore.dylib
          protocol Swift.Hashable          libswiftCore.dylib
            protocol Swift.Equatable       libswiftCore.dylib
          protocol HierarchyBase.Readable  libHierarchyBase.dylib

        """)
    }

    // MARK: - Images

    @Test("Of the dependencies only those declaring a level are indexed, in the order they are reached")
    func indexedImages() async throws {
        let output = try await Self.output(of: "SidePanel")
        #expect(output.indexingLabels == ["libHierarchyDependent.dylib", "libHierarchyBase.dylib", "libobjc.A.dylib"])
    }

    @Test("A type the image only refers to is found in the dependency declaring it")
    func typeOfADependency() async throws {
        let output = try await Self.output(of: "HierarchyBase.Panel")
        #expect(output.printedProduct == """
        HierarchyBase.Panel  libHierarchyBase.dylib
          NSObject           libobjc.A.dylib

        """)
    }

    @Test("A superclass whose image is not found keeps its name, and a warning names it")
    func missingDependency() async throws {
        let output = try await Self.output(of: "SidePanel", dependencies: [])
        #expect(output.printedProduct == """
        HierarchyDependent.SidePanel  libHierarchyDependent.dylib
          HierarchyBase.Panel         - (declaring image not found)

        """)
        let warnings = output.messages(of: .warning)
        #expect(warnings.count == 1)
        #expect(warnings.first?.contains("HierarchyBase.Panel") == true)
    }

    /// Over an image of the running system's cache, whose class objects lead to
    /// the whole chain; a standalone file's name the nearest superclass only.
    @Test("The levels above a superclass without an image are listed too")
    func levelsAboveAMissingDependency() async throws {
        let source = MachOSource.systemDyldSharedCache(image: .name("ScreenSaver"))
        var loader = RelationshipGraphLoader(output: RecordingOutput())
        try await loader.insertImage(from: source)
        for includesAdoptedProtocols in [false, true] {
            let request = TypeHierarchyRequest(typeName: "ScreenSaverView", source: source, includesAdoptedProtocols: includesAdoptedProtocols)
            let results = try request.results(for: loader.graph.types(named: "ScreenSaverView"), in: loader.graph)
            var superclasses: [RelatedType] = []
            var nodes = try #require(results.first).nodes
            while let superclass = nodes.first(where: { $0.type.kind == .objcClass }) {
                superclasses.append(superclass.type)
                nodes = superclass.children
            }
            #expect(superclasses.map(\.name) == ["NSView", "NSResponder", "NSObject"])
            #expect(superclasses.allSatisfy { $0.imagePath == nil })
        }
    }

    @Test("A name the image does not have is an error listing the images searched")
    func unknownType() async throws {
        let searchedImagePath = try TypeHierarchyFixture.path(of: .dependent)
        let expectedError = TypeRelationshipsRequestError.typeNotFound(name: "Bystander2", searchedImagePaths: [searchedImagePath])
        await #expect(throws: expectedError) {
            try await Self.output(of: "Bystander2")
        }
        #expect(expectedError.localizedDescription.contains(searchedImagePath))
    }

    // MARK: - JSON and Destinations

    /// What a consumer of the JSON writes to read it.
    private struct Document: Decodable {
        struct Result: Decodable {
            let type: RelatedType
            let nodes: [RelationshipNode]
        }

        let formatVersion: Int
        let searchedImagePaths: [String]
        let results: [Result]
    }

    @Test("The JSON decodes into the library's types, with the image paths in full")
    func json() async throws {
        let product = try await Self.output(of: "SidePanel", report: .json).printedProduct
        let document = try JSONDecoder().decode(Document.self, from: Data(product.utf8))
        let dependentPath = try TypeHierarchyFixture.path(of: .dependent)
        let basePath = try TypeHierarchyFixture.path(of: .base)

        #expect(document.formatVersion == 1)
        #expect(Set(document.searchedImagePaths) == [dependentPath, basePath, "/usr/lib/libobjc.A.dylib"])
        let result = try #require(document.results.first)
        #expect(document.results.count == 1)
        #expect(result.type.kind == .swiftClass)
        #expect(result.type.imagePath == dependentPath)

        let superclass = try #require(result.nodes.first)
        #expect(result.nodes.count == 1)
        #expect(superclass.type.qualifiedName == "HierarchyBase.Panel")
        #expect(superclass.type.imagePath == basePath)
        #expect(superclass.children.map(\.type) == [
            RelatedType(kind: .objcClass, name: "NSObject", qualifiedName: "NSObject", imagePath: "/usr/lib/libobjc.A.dylib"),
        ])
    }

    @Test("The JSON sorts its keys and leaves slashes alone, so two runs write the same text")
    func jsonText() async throws {
        let product = try await Self.output(of: "SidePanel", report: .json).printedProduct
        let topLevelKeys = product.split(separator: "\n").filter { $0.hasPrefix("  \"") }.compactMap { $0.split(separator: "\"").dropFirst().first }
        #expect(topLevelKeys == ["formatVersion", "results", "searchedImagePaths"])
        #expect(product.contains("\"/usr/lib/libobjc.A.dylib\""))
        #expect(try await Self.output(of: "SidePanel", report: .json).printedProduct == product)
    }

    @Test("A level without a declaring image has none in the JSON either")
    func jsonOfAMissingDependency() async throws {
        let product = try await Self.output(of: "SidePanel", dependencies: [], report: .json).printedProduct
        let document = try JSONDecoder().decode(Document.self, from: Data(product.utf8))
        let superclass = try #require(document.results.first?.nodes.first?.type)
        #expect(superclass.qualifiedName == "HierarchyBase.Panel")
        #expect(superclass.imagePath == nil)
    }

    @Test("The product is the report alone; progress is a diagnostic")
    func channels() async throws {
        let output = try await Self.output(of: "SidePanel")
        #expect(output.products.count == 1)
        #expect(output.messages(of: .progress).count == 3)
    }

    @Test("A file destination gets the report and leaves the output without a product")
    func fileDestination() async throws {
        let directoryURL = try FixtureFiles.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directoryURL) }
        let reportURL = directoryURL.appendingPathComponent("hierarchy.txt")
        let output = try await Self.output(of: "SidePanel", destination: .file(path: reportURL.path))
        #expect(output.products.isEmpty)
        let expectedText = try await Self.output(of: "SidePanel").printedProduct
        #expect(try String(contentsOf: reportURL, encoding: .utf8) + "\n" == expectedText)
    }
}

#endif
