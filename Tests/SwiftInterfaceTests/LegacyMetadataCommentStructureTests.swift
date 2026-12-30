#if os(macOS)

import Foundation
import MachOFoundation
import MachOKit
import Semantic
import SwiftInterface
import SwiftPrinting
import SwiftSectionFixtureSupport
@testable import SwiftSectionTestingSupport
import Testing

/// The comments saying what a compiler from before Swift 5.0 did not write
/// down are marked like every other (evolution proposal `comment-structure`).
/// No file a current compiler makes has them, so `CommentStructureContractTests`
/// never meets one.
@Suite
struct LegacyMetadataCommentStructureTests {
    /// The module `Drawing` of Swift 3: `struct Point { var x: ? }` and
    /// `enum Shape { case circle(?), empty }`.
    private static var libraryWithUntypedFields: LegacyMetadataFixture {
        LegacyMetadataFixture(
            swift3Library: "UntypedFieldCommentStructure",
            release: .swift3,
            types: ["Point", "Shape"].map { Swift3Assembly.typeRecord(.descriptor($0)) },
            records: [
                Swift3Assembly.type("Point", kind: .structure, mangledName: "V7Drawing5Point", layout: (1, 2), fieldNames: ["x"]),
                Swift3Assembly.type("Shape", kind: .enumeration, mangledName: "O7Drawing5Shape", layout: (1, 1), fieldNames: ["circle", "empty"]),
            ]
        )
    }

    /// The module `Drawing` of Swift 4.2, which does not say what the private
    /// `Style` is declared in.
    private static var libraryWithUnplacedType: LegacyMetadataFixture {
        LegacyMetadataFixture(
            swift4_2Library: "UnplacedTypeCommentStructure",
            types: ["Style"],
            records: [
                Swift4_2Assembly.module("Module", name: "Drawing"),
                Swift4_2Assembly.anonymousContext("Style_context", parent: "Module"),
                Swift4_2Assembly.structure("Style", name: "Style", parent: "Style_context"),
            ]
        )
    }

    private static func interface(of machOFile: MachOFile, marksCommentStructure: Bool) async throws -> FrozenSemanticString {
        var printConfiguration = SwiftDeclarationPrintConfiguration()
        printConfiguration.marksCommentStructure = marksCommentStructure
        let builder = try SwiftInterfaceBuilder(configuration: SwiftInterfaceBuilderConfiguration(printConfiguration: printConfiguration), eventHandlers: [], in: machOFile)
        try await builder.prepare()
        return try await builder.printRoot().frozen()
    }

    private static func checkContract(of fixture: LegacyMetadataFixture, comment: String) async throws {
        let machOFile = try fixture.upgradedMachOFile()
        let marked = try await interface(of: machOFile, marksCommentStructure: true)
        let plain = try await interface(of: machOFile, marksCommentStructure: false)
        let text = plain.string
        #expect(text.contains(comment), "\(text)")
        let violation = CommentStructureContract.violation(marked: marked, unmarked: plain)
        #expect(violation == nil, "\(violation ?? "")")
    }

    @Test("Marking comments keeps the text of a field whose type is not recorded")
    func untypedFields() async throws {
        try await Self.checkContract(of: Self.libraryWithUntypedFields, comment: "/* type not recorded */")
    }

    @Test("Marking comments keeps the text above a type nothing places")
    func unplacedType() async throws {
        try await Self.checkContract(of: Self.libraryWithUnplacedType, comment: "whose enclosing declaration the binary does not record")
    }
}

#endif
