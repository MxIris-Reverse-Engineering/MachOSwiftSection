@_spi(Support) @testable import SwiftSpecialization
@_spi(Support) @testable import SwiftDeclaration
@_spi(Support) @testable import SwiftIndexing
import Foundation
import Testing
import MachOKit
import OrderedCollections
import Demangling
@testable import MachOSwiftSection
import SwiftSectionTestingSupport
import SwiftSectionFixtureSupport

/// `IndexerConformanceProvider` follows the sub-indexers of its indexer: an
/// image added after the provider answered once is part of the next answer, and
/// a removed one no longer is. A provider lives as long as the specializer
/// holding it, while a host keeps loading images into the aggregate indexer.
///
/// Indexes `SwiftFixtureDependency`, whose per-image caches another suite
/// asserts the eviction of.
@Suite(ExclusiveImageAccess(.SwiftFixtureDependency))
struct SubIndexerClassHierarchyTests {
    /// An indexer over `SwiftFixtureDependency`, which declares `Object` and
    /// `ResilientBase`, and one over `SwiftFixture`, which subclasses both.
    private func preparedIndexers() async throws -> (dependency: SwiftDeclarationIndexer<MachOFile>, dependent: SwiftDeclarationIndexer<MachOFile>) {
        let dependency = SwiftDeclarationIndexer(in: try HostSlice.machOFile(at: MachOFileName.SwiftFixtureDependency.url))
        let dependent = SwiftDeclarationIndexer(in: try HostSlice.machOFile(at: MachOFileName.SwiftFixture.url))
        try await dependency.prepare()
        try await dependent.prepare()
        return (dependency, dependent)
    }

    private func typeName(named declaredName: String, in indexer: SwiftDeclarationIndexer<MachOFile>) throws -> TypeName {
        try #require(indexer.allTypeDefinitions.keys.first { $0.declaredNameForTesting == declaredName })
    }

    private func declaredNames(of typeNames: [TypeName]) -> [String] {
        typeNames.map(\.declaredNameForTesting)
    }

    @Test("a sub-indexer added after the first query contributes its classes")
    func subIndexerAddedAfterFirstQuery() async throws {
        let (dependency, dependent) = try await preparedIndexers()
        let objectName = try typeName(named: "Object", in: dependency)
        let resilientBaseName = try typeName(named: "ResilientBase", in: dependency)
        let resilientChildName = try typeName(named: "ResilientChild", in: dependent)
        let provider = IndexerConformanceProvider(indexer: dependency)

        #expect(declaredNames(of: provider.subclasses(of: objectName)) == ["Object"])
        #expect(provider.superclassLink(of: resilientChildName) == .unknown)

        dependency.addSubIndexer(dependent)

        #expect(Set(declaredNames(of: provider.subclasses(of: objectName))) == ["Object", "ExternalSwiftSubclassTest", "ResilientObjCStubChild"])
        #expect(declaredNames(of: provider.subclasses(of: resilientBaseName)) == ["ResilientBase", "ResilientChild"])
        #expect(provider.superclassLink(of: resilientChildName) == .inherits(from: resilientBaseName))
        #expect(provider.superclassLink(of: objectName) == .root)
    }

    @Test("a sub-indexer of a sub-indexer contributes its classes")
    func nestedSubIndexerAddedAfterFirstQuery() async throws {
        let (dependency, dependent) = try await preparedIndexers()
        let objectName = try typeName(named: "Object", in: dependency)
        let aggregate = SwiftDeclarationIndexer(in: try HostSlice.machOFile(at: MachOFileName.SwiftFixtureDependency.url))
        aggregate.addSubIndexer(dependency)
        let provider = IndexerConformanceProvider(indexer: aggregate)

        #expect(declaredNames(of: provider.subclasses(of: objectName)) == ["Object"])

        dependency.addSubIndexer(dependent)

        #expect(Set(declaredNames(of: provider.subclasses(of: objectName))) == ["Object", "ExternalSwiftSubclassTest", "ResilientObjCStubChild"])
    }

    @Test("a removed sub-indexer no longer contributes its classes")
    func subIndexerRemovedAfterQuery() async throws {
        let (dependency, dependent) = try await preparedIndexers()
        let objectName = try typeName(named: "Object", in: dependency)
        dependency.addSubIndexer(dependent)
        let provider = IndexerConformanceProvider(indexer: dependency)

        #expect(declaredNames(of: provider.subclasses(of: objectName)).contains("ExternalSwiftSubclassTest"))

        dependency.removeSubIndexer(dependent)

        #expect(declaredNames(of: provider.subclasses(of: objectName)) == ["Object"])
    }
}
