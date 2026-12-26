@_spi(Support) @testable import SwiftDeclaration
@_spi(Support) @testable import SwiftIndexing
import Demangling
import Foundation
import MachOKit
import OrderedCollections
@testable import MachOSwiftSection
import SwiftSectionFixtureSupport
import SwiftSectionTestingSupport
import Testing

/// `SwiftDeclarationIndexer.mangledNameTable`: the types and protocols the
/// indexer's own image declares, under the names a host files them by.
@Suite
struct MangledNameTableTests {
    private func preparedFixtureIndexer() async throws -> SwiftDeclarationIndexer<MachOFile> {
        let indexer = SwiftDeclarationIndexer(in: try HostSlice.machOFile(at: MachOFileName.SwiftFixture.url))
        try await indexer.prepare()
        return indexer
    }

    // MARK: - From a mangled name to the declaration

    @Test(
        "a type is found by its mangled name",
        arguments: [
            ("12SwiftFixture7ClassesO9ClassTestC", "SwiftFixture.Classes.ClassTest"),
            ("12SwiftFixture7ClassesO", "SwiftFixture.Classes"),
            // A generic type is filed without arguments.
            ("12SwiftFixture18GenericFieldLayoutO0C9BaseClassC", "SwiftFixture.GenericFieldLayout.GenericBaseClass"),
        ]
    )
    func typesAreFoundByMangledName(mangledName: String, qualifiedName: String) async throws {
        let indexer = try await preparedFixtureIndexer()

        #expect(indexer.typeName(forMangledName: mangledName)?.name == qualifiedName)
        #expect(indexer.protocolName(forMangledName: mangledName) == nil)
    }

    @Test("a protocol is found by its mangled name")
    func protocolsAreFoundByMangledName() async throws {
        let indexer = try await preparedFixtureIndexer()
        let mangledName = "12SwiftFixture9ProtocolsO12ProtocolTestP"

        #expect(indexer.protocolName(forMangledName: mangledName)?.name == "SwiftFixture.Protocols.ProtocolTest")
        #expect(indexer.typeName(forMangledName: mangledName) == nil)
    }

    @Test("an @objc protocol is found by its mangled name, whatever its runtime name")
    func objcProtocolsAreFoundByMangledName() async throws {
        let libraryURL = try FixtureCompiler.shared.dynamicLibrary(
            named: "MangledObjCProtocolFixture",
            language: .swift,
            source: """
            import Foundation
            @objc public protocol Plain { func perform() }
            @objc(MOPRenamed) public protocol Renamed { func perform() }
            """
        )
        let indexer = SwiftDeclarationIndexer(in: try HostSlice.machOFile(at: libraryURL))
        try await indexer.prepare()
        try #require(indexer.allProtocolDefinitions.isEmpty, "an @objc protocol has no protocol descriptor")

        #expect(indexer.protocolName(forMangledName: "26MangledObjCProtocolFixture5PlainP")?.name == "MangledObjCProtocolFixture.Plain")
        #expect(indexer.protocolName(forMangledName: "26MangledObjCProtocolFixture7RenamedP")?.name == "MangledObjCProtocolFixture.Renamed")
    }

    @Test("two private types of one name are told apart by their mangled names")
    func sameNamedPrivateTypesStayApart() async throws {
        let table = try await preparedFixtureIndexer().mangledNameTable
        let doppelgangers = table.mangledNamesByTypeName.filter { $0.key.declaredNameForTesting == "PrivateDoppelganger" }
        try #require(doppelgangers.count == 2)

        #expect(Set(doppelgangers.values).count == 2)
        for (typeName, mangledName) in doppelgangers {
            #expect(table.typeName(forMangledName: mangledName) == typeName)
        }
    }

    @Test("a name the image does not declare is found as neither")
    func unknownNamesAreNotFound() async throws {
        let indexer = try await preparedFixtureIndexer()

        for mangledName in ["Si", "12SwiftFixture7MissingV", "$s12SwiftFixture7ClassesO9ClassTestC", ""] {
            #expect(indexer.typeName(forMangledName: mangledName) == nil)
            #expect(indexer.protocolName(forMangledName: mangledName) == nil)
        }
    }

    // MARK: - From the declarations to their mangled names

    @Test("the table lists every type and protocol in the indexer's order")
    func tableFollowsTheIndexersOrder() async throws {
        let indexer = try await preparedFixtureIndexer()
        let table = indexer.mangledNameTable

        #expect(Array(table.mangledNamesByTypeName.keys) == Array(indexer.allTypeDefinitions.keys))
        #expect(Array(table.mangledNamesByProtocolName.keys) == Array(indexer.allProtocolDefinitions.keys) + Array(indexer.objcProtocolDefinitions.keys))
    }

    // MARK: - Lifetime

    /// Takes a type out of the index without starting a new table, so that a
    /// table built from now on lacks it and one built before still has it.
    private func removeType(withMangledName mangledName: String, from indexer: SwiftDeclarationIndexer<MachOFile>) throws {
        let typeName = try #require(indexer.typeName(forMangledName: mangledName))
        indexer.currentStorage.allTypeDefinitions.removeValue(forKey: typeName)
    }

    @Test("a sub-indexer's types stay out, and adding one does not build the table again")
    func subIndexersLeaveTheTableAlone() async throws {
        let indexer = try await preparedFixtureIndexer()
        let mangledName = "12SwiftFixture7ClassesO9ClassTestC"
        try removeType(withMangledName: mangledName, from: indexer)

        let subIndexerLibraryURL = try FixtureCompiler.shared.dynamicLibrary(
            named: "MangledNameSubIndexerFixture",
            language: .swift,
            source: "public struct Widget {}"
        )
        let subIndexer = SwiftDeclarationIndexer(in: try HostSlice.machOFile(at: subIndexerLibraryURL))
        try await subIndexer.prepare()
        let subIndexerMangledName = "28MangledNameSubIndexerFixture6WidgetV"
        try #require(subIndexer.typeName(forMangledName: subIndexerMangledName) != nil)

        indexer.addSubIndexer(subIndexer)
        #expect(indexer.typeName(forMangledName: subIndexerMangledName) == nil)
        #expect(indexer.typeName(forMangledName: mangledName) != nil)

        indexer.removeSubIndexer(subIndexer)
        #expect(indexer.typeName(forMangledName: mangledName) != nil)
    }

    @Test("a configuration change that indexes the image again also rebuilds the table")
    func reindexingRebuildsTheTable() async throws {
        let indexer = try await preparedFixtureIndexer()
        let mangledName = "12SwiftFixture7ClassesO9ClassTestC"
        try removeType(withMangledName: mangledName, from: indexer)
        indexer.allStorageCache = .init()
        try #require(indexer.typeName(forMangledName: mangledName) == nil)

        var configuration = indexer.configuration
        configuration.showCImportedTypes.toggle()
        try await indexer.updateConfiguration(configuration)

        #expect(indexer.typeName(forMangledName: mangledName) != nil)
    }
}
