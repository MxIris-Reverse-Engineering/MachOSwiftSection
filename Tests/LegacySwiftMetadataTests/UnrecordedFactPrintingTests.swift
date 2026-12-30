import Foundation
@testable import LegacySwiftMetadata
import MachOBase
import MachOKit
import Semantic
import SwiftInterface
import SwiftSectionFixtureSupport
import Testing

/// What the interface and the dump print where a compiler from before Swift 5.0
/// did not write a fact down: neither may look as if the source had nothing
/// there.
@Suite
struct UnrecordedFactPrintingTests {
    private static let unrecordedType = "/* type not recorded */"
    private static let unrecordedRequirements = "// The binary does not record the requirements of this protocol"
    private static let unplacedType = "// Private or local type whose enclosing declaration the binary does not record"

    private static func interface(of machOFile: MachOFile) async throws -> String {
        let builder = try SwiftInterfaceBuilder(in: machOFile)
        try await builder.prepare()
        return try await builder.printRoot().string
    }

    /// The lines of `text`, without what is in front of them.
    private static func lines(of text: String) -> [String] {
        text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
    }

    // MARK: - Fields and cases

    /// The module `Drawing` of Swift 3:
    ///
    ///     struct Point { let x: Int; var y: ? }
    ///     enum Shape { case circle(?), empty }
    ///     class Canvas { var origin: ? }
    private static var swift3Library: LegacyMetadataFixture {
        LegacyMetadataFixture(
            swift3Library: "UnrecordedFieldTypes",
            release: .swift3,
            types: ["Point", "Shape", "Canvas"].map { Swift3Assembly.typeRecord(.descriptor($0)) },
            records: [
                Swift3Assembly.type("Point", kind: .structure, mangledName: "V7Drawing5Point", layout: (2, 2), fieldNames: ["x", "y"]),
                Swift3Assembly.type("Shape", kind: .enumeration, mangledName: "O7Drawing5Shape", layout: (1, 1), fieldNames: ["circle", "empty"]),
                Swift3Assembly.type("Canvas", kind: .class, mangledName: "C7Drawing6Canvas", layout: (1, 10), fieldNames: ["origin"]),
                Swift3Assembly.symbols("_TFV7Drawing5Pointg1xSi"),
            ]
        )
    }

    private static let swift3Declarations = [
        "let x: Swift.Int",
        "var y: \(unrecordedType)",
        "case circle(\(unrecordedType))",
        "case empty",
        "var origin: \(unrecordedType)",
    ]

    @Test("The interface says of which fields and payloads the type is not recorded")
    func fieldTypesInInterface() async throws {
        let interface = try await Self.interface(of: Self.swift3Library.upgradedMachOFile())
        let lines = Self.lines(of: interface)
        for declaration in Self.swift3Declarations {
            #expect(lines.contains(declaration), "no \(declaration) in:\n\(interface)")
        }
    }

    @Test("The dump says of which fields and payloads the type is not recorded")
    func fieldTypesInDump() async throws {
        let dumps = try await DumpedDeclarations.types(of: Self.swift3Library.upgradedMachOFile())
        #expect(dumps.count == 3)
        let lines = Self.lines(of: dumps.joined(separator: "\n"))
        for declaration in Self.swift3Declarations {
            #expect(lines.contains(declaration), "no \(declaration) in:\n\(dumps.joined(separator: "\n"))")
        }
    }

    /// Swift 4.2 records every type, and one that names a context of no known
    /// kind is left out of the rewritten file.
    @Test("A type that could not be read is not recorded in what is left")
    func unreadableFieldType() async throws {
        let machOFile = try LegacyMetadataFixture(
            swift4_2Library: "UnreadableFieldType",
            types: ["Point"],
            records: [
                Swift4_2Assembly.module("Module", name: "Drawing"),
                Swift4_2Assembly.structure("Point", name: "Point", parent: "Module", fieldCount: 2),
                "\"_Unknown_kind\":\n.long 5\n.long 0",
            ],
            names: [
                Swift4_2Assembly.symbolicName("Point_type", context: "Point"),
                Swift4_2Assembly.symbolicName("Unknown_type", context: "Unknown_kind"),
                Swift4_2Assembly.string("Int_type", "Si"),
                Swift4_2Assembly.fieldNames("x", "broken"),
            ],
            fields: [
                Swift4_2Assembly.fieldDescriptor("Point_fields", typeName: "Point_type", fields: [
                    .init(name: "x", typeName: "Int_type"),
                    .init(name: "broken", typeName: "Unknown_type"),
                ]),
            ]
        ).upgradedMachOFile()
        let interface = try await Self.interface(of: machOFile)
        #expect(Self.lines(of: interface).contains("let broken: \(Self.unrecordedType)"), "\(interface)")
        let dumps = try await DumpedDeclarations.types(of: machOFile)
        try #require(dumps.count == 1)
        #expect(Self.lines(of: dumps[0]).contains("let broken: \(Self.unrecordedType)"), "\(dumps[0])")
        #expect(Self.lines(of: dumps[0]).contains("let x: Swift.Int"), "\(dumps[0])")
    }

    // MARK: - Protocols

    /// A file of Swift 4.2 that says no more of its protocols than one of
    /// Swift 4.0 does: `protocol Container {}`.
    private static func libraryWithProtocol(recordsRequirements: Bool) throws -> MachOFile {
        let machOFile = try LegacyMetadataFixture(
            swift4_2Library: "UnrecordedRequirements",
            types: ["Point"],
            protocols: ["Container"],
            records: [
                Swift4_2Assembly.module("Module", name: "Drawing"),
                Swift4_2Assembly.structure("Point", name: "Point", parent: "Module"),
            ],
            data: [Swift4_2Assembly.protocol("Container", mangledName: "$S7Drawing9ContainerP")]
        ).upgradedMachOFile()
        if !recordsRequirements {
            let source = try #require(machOFile.upgradedSwiftMetadataSource)
            UpgradedSwiftMetadataSourceStore.setSource(
                UpgradedSwiftMetadataSource(
                    url: source.url,
                    layoutVersion: .v3_0,
                    unrecordedFacts: source.unrecordedFacts.union(.protocolRequirements),
                    skippedRecords: source.skippedRecords,
                    uuid: source.uuid
                ),
                of: machOFile
            )
        }
        return machOFile
    }

    @Test("A protocol whose requirements are not recorded does not look like one without any")
    func protocolRequirements() async throws {
        let machOFile = try Self.libraryWithProtocol(recordsRequirements: false)
        let interface = try await Self.interface(of: machOFile)
        #expect(interface.contains("protocol Container {\n    \(Self.unrecordedRequirements)\n}"), "\(interface)")
        let dumps = try await DumpedDeclarations.protocols(of: machOFile)
        #expect(dumps == ["protocol Drawing.Container {\n    \(Self.unrecordedRequirements)\n}"])
    }

    @Test("A protocol that has none is printed as one without any")
    func protocolWithoutRequirements() async throws {
        let machOFile = try Self.libraryWithProtocol(recordsRequirements: true)
        let interface = try await Self.interface(of: machOFile)
        #expect(interface.contains("protocol Container {}"), "\(interface)")
        #expect(try await DumpedDeclarations.protocols(of: machOFile) == ["protocol Drawing.Container {}"])
    }

    // MARK: - Private types

    /// The interface has the same line, see `Swift4_2PrivateTypeTests`.
    @Test("The dump says of a private type named by its position that nothing records where it is declared")
    func unplacedType() async throws {
        let dumps = try await DumpedDeclarations.types(of: LegacyMetadataFixture(
            swift4_2Library: "UnplacedTypeInDump",
            types: ["Point", "Style", "Failure"],
            records: [
                Swift4_2Assembly.module("Module", name: "Drawing"),
                Swift4_2Assembly.structure("Point", name: "Point", parent: "Module"),
                Swift4_2Assembly.anonymousContext("Style_context", parent: "Module"),
                Swift4_2Assembly.structure("Style", name: "Style", parent: "Style_context"),
                Swift4_2Assembly.anonymousContext("Failure_context", parent: "Module"),
                Swift4_2Assembly.enumeration("Failure", name: "Failure", parent: "Failure_context", payloadCaseCount: 0, emptyCaseCount: 1),
            ]
        ).upgradedMachOFile())
        try #require(dumps.count == 3)
        #expect(!dumps[0].contains(Self.unplacedType), "\(dumps[0])")
        #expect(dumps[1].hasPrefix("\(Self.unplacedType)\nstruct Drawing.(Style in $"), "\(dumps[1])")
        #expect(dumps[2].hasPrefix("\(Self.unplacedType)\nenum Drawing.(Failure in $"), "\(dumps[2])")
    }

    /// The Objective-C name of `Token` says that it is declared in a method, so
    /// the file places every type.
    @Test("The dump says nothing of a type known to be local")
    func localType() async throws {
        let dumps = try await DumpedDeclarations.types(of: LegacyMetadataFixture(
            swift4_2Library: "KnownLocalTypeInDump",
            types: ["Canvas", "Token"],
            records: [
                Swift4_2Assembly.module("Module", name: "Drawing"),
                Swift4_2Assembly.class("Canvas", name: "Canvas", parent: "Module"),
                Swift4_2Assembly.anonymousContext("Token_context", parent: "Module"),
                Swift4_2Assembly.class("Token", name: "Token", parent: "Token_context"),
            ],
            data: [
                Swift4_2Assembly.classMetadata("Token_metadata", descriptor: "Token", runtimeName: "_TtCFC7Drawing6Canvas4drawFT_T_L_5Token"),
            ]
        ).adding(Self.classList("Token_metadata")).upgradedMachOFile())
        #expect(dumps.count == 2)
        #expect(!dumps.contains { $0.contains(Self.unplacedType) }, "\(dumps.joined(separator: "\n"))")
    }

    private static func classList(_ symbols: String...) -> LegacyMetadataFixture.Section {
        LegacyMetadataFixture.Section("__LEGACY,__objc_classlist", symbols.map { Swift4_2Assembly.slot("\($0)_slot", target: $0) }.joined(separator: "\n"))
    }
}
