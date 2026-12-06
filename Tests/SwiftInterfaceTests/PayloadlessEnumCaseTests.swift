import Foundation
import Testing
import MachOKit
import MachOSwiftSection
@_spi(Internals) import Demangling
import SwiftDiffing
import OrderedCollections
@_spi(Support) @testable import SwiftDeclaration
@_spi(Support) @testable import SwiftIndexing
@testable import SwiftSectionTestingSupport
import SwiftSectionFixtureSupport
@testable import SwiftInterface

/// A case without a payload has a field record whose type name is empty. The
/// indexer handed that empty name to the demangler, which answered it with a
/// `.suffix` of nothing until swift-demangling followed upstream and rejected
/// an empty type mangling: from then on every enum with such a case — every
/// `CodingKeys` among them — failed to index and fell out of dump, interface
/// and the ABI snapshot. The node stays the one the demangler used to return,
/// because the ABI snapshot spells a case's payload key from it and a
/// persisted baseline carries that spelling.
@Suite
final class PayloadlessEnumCaseTests: MachOFileTests, @unchecked Sendable {
    override class var fileName: MachOFileName { .SymbolTestsCore }

    private static let enumName = "SymbolTestsCore.Enums.NoPayloadEnumTest"

    @Test func aPayloadlessCaseIndexesAsAnEmptySuffix() async throws {
        let indexer = SwiftDeclarationIndexer(in: machOFile)
        try await indexer.prepare()
        let definition = try #require(indexer.allTypeDefinitions.values.first { $0.typeName.name == Self.enumName })
        try definition.index(in: machOFile)
        #expect(definition.fields.map(\.name) == ["north", "south", "east", "west"])
        for field in definition.fields {
            #expect(!field.flags.contains(.hasMangledTypeName), "\(field.name)")
            let typeNode = field.typeNode.materialize()
            #expect(typeNode.kind == .suffix, "\(field.name)")
            #expect(typeNode.text == "", "\(field.name)")
        }
    }

    @Test func aPayloadlessCaseKeepsThePayloadKeyPersistedSnapshotsCarry() async throws {
        let builder = SwiftDiffableInterfaceBuilder(in: machOFile)
        try await builder.prepare()
        let snapshot = builder.snapshot()
        let enumContainer = try #require(snapshot.types.first { $0.name == Self.enumName })
        let cases = enumContainer.members.filter { $0.kind == .enumCase }
        #expect(cases.map(\.signature) == ["case north", "case south", "case east", "case west"])
        for (tag, enumCase) in cases.enumerated() {
            #expect(enumCase.payloadKey == .printed("tag:\(tag)| with unmangled suffix \"\""), "\(enumCase.signature)")
        }
    }
}
