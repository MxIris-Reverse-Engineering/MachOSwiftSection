import Foundation
import MachOFoundation
import MachOKit
import MachOSwiftSection
import ObjCIndexing
import OrderedCollections
@_spi(Support) import SwiftIndexing
import SwiftSectionFixtureSupport
import SwiftSectionTestingSupport
import Testing
@_spi(Support) @testable import TypeRelationships

/// `RelationshipGraph.declaredTypes(inImageAt:)`: one image's types, each
/// once, whichever side of the language boundary knows it.
@Suite
struct DeclaredTypesTests {
    private static let imagePath = "/Fixture/DeclaredTypes"

    private static let source = """
    import Foundation

    public struct Outer {
        public struct Inner {
            public enum Deepest { case only }
        }
        public protocol Requirement {}
    }
    extension Outer {
        public struct InExtension {}
        public protocol RequirementInExtension {}
    }
    extension String {
        public struct InOtherImagesType {}
    }
    extension ComparisonResult {
        public struct InImportedType {}
    }
    public func describe(_ result: ComparisonResult) -> String { String(describing: result) }

    @objc(DTRenamed) open class Renamed: NSObject {
        public class Nested: NSObject {}
    }
    open class GenericBox<Element>: NSObject {}
    open class RootClass { public init() {} }

    @objc public protocol DTObserving { func observe() }
    public protocol Plain {}

    extension NSDate: DTObserving { public func observe() {} }
    extension NSUUID { @objc public func dt_describe() -> String { "" } }
    """

    private static let tables = Task<TypeRelationshipsFixture.Tables, any Swift.Error> {
        let url = try FixtureCompiler.shared.dynamicLibrary(named: "DeclaredTypes", language: .swift, source: source, arguments: ["-swift-version", "5"])
        let machO = try HostSlice.machOFile(at: url)
        return try await TypeRelationshipsFixture.Tables(
            objcTable: TypeRelationshipsFixture.objcTable(of: machO, imagePath: imagePath),
            swiftTable: TypeRelationshipsFixture.swiftTable(of: machO, imagePath: imagePath, showsImportedTypes: true)
        )
    }

    private static func graph() async throws -> RelationshipGraph {
        let tables = try await tables.value
        var graph = RelationshipGraph()
        graph.insert(tables.objcTable)
        graph.insert(tables.swiftTable)
        return graph
    }

    private static func declaredTypes() async throws -> DeclaredTypes {
        try #require(try await graph().declaredTypes(inImageAt: imagePath))
    }

    private static func type(_ qualifiedName: String, in types: [DeclaredType], sourceLocation: SourceLocation = #_sourceLocation) throws -> DeclaredType {
        let matches = types.filter { $0.type.qualifiedName == qualifiedName }
        try #require(matches.count == 1, "\(matches.count) types named \(qualifiedName) among \(types.map(\.type.qualifiedName))", sourceLocation: sourceLocation)
        return matches[0]
    }

    @Test("a nested type is under the type it is declared in, by the body or an extension")
    func nesting() async throws {
        let types = try await Self.declaredTypes().types
        let outer = try Self.type("DeclaredTypes.Outer", in: types)
        #expect(outer.type.kind == .swiftStruct && outer.counterpart == nil)
        #expect(Set(outer.children.map(\.type.qualifiedName)) == [
            "DeclaredTypes.Outer.Inner", "DeclaredTypes.Outer.Requirement",
            "DeclaredTypes.Outer.InExtension", "DeclaredTypes.Outer.RequirementInExtension",
        ])
        let inner = try Self.type("DeclaredTypes.Outer.Inner", in: outer.children)
        #expect(inner.children.map(\.type.kind) == [.swiftEnum])
        #expect(!types.contains { $0.type.qualifiedName.hasPrefix("DeclaredTypes.Outer.") })
    }

    @Test("a type in an extension of another image's type is at the top level, one in a C type's under the C type")
    func typesInExtensions() async throws {
        let types = try await Self.declaredTypes().types
        #expect(types.contains { $0.type.qualifiedName.hasSuffix("InOtherImagesType") })
        let importedType = try #require(types.first { $0.type.qualifiedName.hasSuffix("ComparisonResult") }, "\(types.map(\.type.qualifiedName))")
        #expect(importedType.children.map(\.type.qualifiedName).contains { $0.hasSuffix("InImportedType") })
    }

    @Test("a Swift class registered with Objective-C is listed once, its other side beside it")
    func bridgedClasses() async throws {
        let types = try await Self.declaredTypes().types
        let renamed = try Self.type("DeclaredTypes.Renamed", in: types)
        #expect(renamed.type.kind == .swiftClass)
        #expect(renamed.counterpart == .objcClass(named: "DTRenamed", imagePath: Self.imagePath))
        #expect(renamed.children.map(\.counterpart?.kind) == [.objcClass])
        #expect(!types.contains { $0.type.kind == .objcClass }, "every class of the fixture is written in Swift")

        // Neither has an Objective-C record to pair with.
        #expect(try Self.type("DeclaredTypes.GenericBox", in: types).counterpart == nil)
    }

    @Test("an @objc protocol goes by its Objective-C side, a Swift one by its own")
    func protocols() async throws {
        let types = try await Self.declaredTypes().types
        let observing = try #require(types.first { $0.counterpart?.qualifiedName == "DeclaredTypes.DTObserving" })
        #expect(observing.type.kind == .objcProtocol)
        #expect(types.filter { $0.type.qualifiedName.hasSuffix("DTObserving") || $0.type.name.contains("DTObserving") }.count == 1)
        #expect(try Self.type("DeclaredTypes.Plain", in: types).type.kind == .swiftProtocol)
    }

    @Test("a category goes with its class when the image declares it, and is listed apart otherwise")
    func categories() async throws {
        let declaredTypes = try await Self.declaredTypes()
        #expect(declaredTypes.categoryNamesOfOtherImagesClasses.contains { $0.hasPrefix("NSDate(") })
        #expect(declaredTypes.categoryNamesOfOtherImagesClasses.contains { $0.hasPrefix("NSUUID(") })

        let graph = try await TypeRelationshipsFixture.graph(ofCategoryImages: [.declaring, .extending], readBy: .file)
        let declaringImage = try #require(graph.declaredTypes(inImageAt: TypeRelationshipsFixture.CategoryImage.declaring.path))
        #expect(try Self.type("RODocument", in: declaringImage.types).categoryNames == ["RODocument(Exporting)"])
        #expect(declaringImage.categoryNamesOfOtherImagesClasses.isEmpty)
        let extendingImage = try #require(graph.declaredTypes(inImageAt: TypeRelationshipsFixture.CategoryImage.extending.path))
        #expect(!extendingImage.types.contains { $0.type.name == "RODocument" })
        #expect(extendingImage.categoryNamesOfOtherImagesClasses == ["RODocument(Sharing)"])
    }

    @Test("an image the graph does not have has no answer")
    func unknownImage() async throws {
        #expect(try await Self.graph().declaredTypes(inImageAt: "/Fixture/Unknown") == nil)
    }

    // MARK: - Real frameworks

    @Test(.enabled(if: FullDyldCache.cachedHost != nil, "needs the host's dyld shared cache"))
    func everyTypeOfASmallFrameworkOnce() async throws {
        try await Self.expectEveryTypeOnce(inImageNamed: "CoreTransferable")
    }

    @Test(
        .enabled(if: ProcessInfo.processInfo.environment["SWIFT_SECTION_LARGE_SYSTEM_IMAGES"] != nil, "set SWIFT_SECTION_LARGE_SYSTEM_IMAGES to run"),
        arguments: ["AppKit", "SwiftUI"]
    )
    func everyTypeOfALargeFrameworkOnce(imageName: String) async throws {
        try await Self.expectEveryTypeOnce(inImageNamed: imageName)
    }

    /// The list holds what the image's class list, protocol list, type records
    /// and protocol records hold, less the pairs.
    private static func expectEveryTypeOnce(inImageNamed imageName: String, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let cache = try #require(FullDyldCache.cachedHost)
        let machO = try #require(try cache.mainCache.machOFile(by: .name(imageName)), "no \(imageName) in the dyld cache")
        let indexer = SwiftDeclarationIndexer(configuration: SwiftDeclarationIndexConfiguration(showCImportedTypes: true), in: machO)
        try await indexer.prepare()
        let swiftTable = try await SwiftRelationshipTable(indexer: indexer, imagePath: machO.imagePath)
        let objcIndexer = ObjCInterfaceIndexer(machO: machO, imagePath: machO.imagePath, recordsRelationships: true)
        try await objcIndexer.prepare()
        var graph = RelationshipGraph()
        graph.insert(swiftTable)
        graph.insert(try #require(objcIndexer.relationshipTable))
        let declaredTypes = try #require(graph.declaredTypes(inImageAt: machO.imagePath))

        func flattened(_ types: [DeclaredType]) -> [DeclaredType] { types.flatMap { [$0] + flattened($0.children) } }
        let everyType = flattened(declaredTypes.types)
        #expect(Set(everyType.map(\.type)).count == everyType.count, sourceLocation: sourceLocation)

        let ownPairs = everyType.filter { $0.counterpart?.imagePath == machO.imagePath }
        // A generic class has a name on the Objective-C side only when a host
        // tells the Objective-C indexer of it, which this one was not.
        let swiftCount = indexer.allTypeDefinitions.count + indexer.allProtocolDefinitions.count + indexer.objcProtocolDefinitions.count
        #expect(everyType.count == swiftCount + objcIndexer.classNames.count + objcIndexer.protocolNames.count - ownPairs.count, sourceLocation: sourceLocation)
        #expect(!ownPairs.isEmpty || objcIndexer.classNames.isEmpty, sourceLocation: sourceLocation)

        let listedCategoryNames = everyType.flatMap(\.categoryNames) + declaredTypes.categoryNamesOfOtherImagesClasses
        #expect(listedCategoryNames.count == objcIndexer.categoryNames.count, sourceLocation: sourceLocation)
        #expect(Set(listedCategoryNames) == Set(objcIndexer.categoryNames), sourceLocation: sourceLocation)
    }
}
