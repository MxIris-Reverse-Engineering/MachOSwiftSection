import Foundation
import LegacySwiftMetadata
import MachOBase
import MachOKit
import Semantic
import SwiftDiffing
import SwiftInterface
import SwiftSectionFixtureSupport
import Testing

private typealias Assembly = Swift4_2Assembly

/// A private type one version does not say the surroundings of, in the
/// interface of an evolution. Which types may be one is
/// `ABIUnrecordedFactsTests`' business.
@Suite
struct UnplacedTypeEvolutionTests {
    /// The module `Drawing` with a private `Secret: Container`, declared in
    /// `Canvas` as far as the file says so: that takes the symbol of a mangled
    /// name.
    private static func file(named name: String, compilerSymbol: String?) throws -> MachOFile {
        try LegacyMetadataFixture(
            swift4_2Library: name,
            types: ["Canvas", "Secret"],
            protocols: ["Container"],
            conformances: ["Secret_container"],
            records: [
                Assembly.module("Module", name: "Drawing"),
                Assembly.structure("Canvas", name: "Canvas", parent: "Module"),
                Assembly.anonymousContext("Secret_context", parent: "Module"),
                Assembly.structure("Secret", name: "Secret", parent: "Secret_context"),
                Assembly.conformance("Secret_container", of: .descriptor("Secret"), to: Assembly.reference(to: "Container"), witnessTable: .table("Secret_table")),
            ],
            names: [Assembly.symbolicName("Secret_type", context: "Secret", compilerSymbol: compilerSymbol)],
            fields: [Assembly.fieldDescriptor("Secret_fields", typeName: "Secret_type")],
            data: [
                Assembly.protocol("Container", mangledName: "$S7Drawing9ContainerP"),
                Assembly.witnessTable("Secret_table", conformance: "Secret_container"),
            ]
        ).machOFile().upgradingSwiftMetadata()
    }

    @Test("An extension of a type a version cannot show says so in the interface, as the type does")
    func extensionsOfUnplacedTypes() async throws {
        let unplaced = try Self.file(named: "UnplacedSecret", compilerSymbol: nil)
        let placed = try Self.file(
            named: "PlacedSecret",
            compilerSymbol: Assembly.compilerSymbol(referents: "7Drawing6CanvasV6Secret33_0123456789ABCDEF0123456789ABCDEFLLV")
        )
        try #require(unplaced.upgradedSwiftMetadataSource?.unrecordedFacts.contains(.enclosingTypes) == true)
        try #require(placed.upgradedSwiftMetadataSource?.unrecordedFacts.contains(.enclosingTypes) == false)

        let builder = try AnySwiftEvolutionInterfaceBuilder(versions: [unplaced, placed], labels: ["1.0", "2.0"])
        try await builder.prepare()
        // The report leaves the telling to the type.
        #expect(builder.evolution?.conformanceExtensions.isEmpty == true)

        let text = try await builder.printAnnotatedInterface().string
        let lines = text.split(separator: "\n").map(String.init)
        for keyword in ["struct ", "extension "] {
            let declarationLines = lines.filter { line in
                line.contains(keyword) && line.contains("Secret") && !line.trimmingCharacters(in: .whitespaces).hasPrefix("//")
            }
            #expect(declarationLines.count == 2, "\(keyword)in:\n\(text)")
            for annotation in ["// [●◌] not observable in 2.0", "// [◌●] not observable in 1.0"] {
                let annotatedLines = declarationLines.filter { $0.contains(annotation) }
                #expect(annotatedLines.count == 1, "\(keyword)\(annotation) in:\n\(text)")
            }
        }
    }
}
