import MachOFoundation
import MachOKit
import MachOSwiftSection
import OrderedCollections
import SwiftDeclaration
@_spi(Support) import SwiftIndexing
import SwiftInspection
import SwiftSectionFixtureSupport
import Testing

/// A type the image has several records of is one definition, listed once by
/// the type it is nested in. No compiled fixture has such a type; the running
/// system's libswiftCore has a handful (`Dictionary.Iterator`), and its whole
/// interface printed each once per record.
@Suite(.enabled(if: FullDyldCache.cachedHost != nil, "needs the running system's dyld cache"))
struct RepeatedTypeRecordTests {
    @Test("a nested type with several records is its parent's child once")
    func nestedTypes() async throws {
        let cache = try #require(FullDyldCache.cachedHost)
        let machO = try #require(try cache.mainCache.machOFile(by: .name("libswiftCore")))
        let indexer = SwiftDeclarationIndexer(configuration: SwiftDeclarationIndexConfiguration(showCImportedTypes: true), in: machO)
        try await indexer.prepare()

        let recordCount = try machO.swift.types.count
        guard recordCount > indexer.allTypeDefinitions.count else {
            try Test.cancel("no type of this system's libswiftCore has a second record")
        }
        for (typeName, typeDefinition) in indexer.allTypeDefinitions {
            let childNames = typeDefinition.typeChildren.map(\.typeName)
            #expect(Set(childNames).count == childNames.count, "\(typeName.name) lists \(childNames.map(\.name))")
        }
    }
}
