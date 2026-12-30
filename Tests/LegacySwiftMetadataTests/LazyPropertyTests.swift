import Foundation
import LegacySwiftMetadata
import MachOBase
import MachOKit
import OrderedCollections
import Semantic
import SwiftDeclaration
@_spi(Support) import SwiftIndexing
import SwiftInspection
import SwiftInterface
import SwiftSectionFixtureSupport
import Testing

/// A `lazy var` in a file from before Swift 5.1, whose compilers called its
/// storage `count.storage`. What is printed of one is the property, once, as
/// of a file with the name the storage has today.
@Suite
struct LazyPropertyTests {
    @Test("The name of the storage has the property's in it, whichever compiler wrote it", arguments: [
        ("$__lazy_storage_$_count", "count"),
        ("count.storage", "count"),
        ("storage.storage", "storage"),
        ("count", nil),
        ("storage", nil),
        ("_storage", nil),
        // Of nothing.
        (".storage", nil),
        ("$__lazy_storage_$_", nil),
        ("", nil),
    ] as [(String, String?)])
    func storageName(name: String, expectedPropertyName: String?) {
        #expect(LazyStorageName.propertyName(ofStorageNamed: name) == expectedPropertyName)
    }

    private static func interface(of machOFile: MachOFile) async throws -> String {
        let builder = try SwiftInterfaceBuilder(in: machOFile)
        try await builder.prepare()
        return try await builder.printRoot().string
    }

    /// The lines of `text` that declare a variable, without what is in front of
    /// them.
    private static func variableLines(of text: String) -> [String] {
        text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.contains("var ") }
    }

    /// `class Canvas { lazy var count: Int; final lazy var title: String; var width: Int }`
    /// of the module `Drawing`.
    @Test("A lazy property of Swift 4.2 is printed by its name, with the type and the keywords its accessors tell")
    func swift4_2Class() async throws {
        let machOFile = try LegacyMetadataFixture(
            swift4_2Library: "LazyPropertiesOfClass",
            types: ["Canvas"],
            records: [
                Swift4_2Assembly.module("Module", name: "Drawing"),
                Swift4_2Assembly.class("Canvas", name: "Canvas", parent: "Module", fieldCount: 3, methods: [
                    .init(flags: 0x12, implementation: "$S7Drawing6CanvasC5countSivg"),
                    .init(flags: 0x13, implementation: "$S7Drawing6CanvasC5countSivs"),
                    .init(flags: 0x12, implementation: "$S7Drawing6CanvasC5widthSivg"),
                ]),
            ],
            names: [
                Swift4_2Assembly.symbolicName("Canvas_type", context: "Canvas"),
                Swift4_2Assembly.string("Int_type", "Si"),
                Swift4_2Assembly.string("Count_type", "SiSg"),
                Swift4_2Assembly.string("Title_type", "SSSg"),
                Swift4_2Assembly.fieldNames("count.storage", "title.storage", "width"),
            ],
            fields: [
                Swift4_2Assembly.fieldDescriptor("Canvas_fields", typeName: "Canvas_type", kind: 1, fields: [
                    .init(name: "count.storage", typeName: "Count_type", isVariable: true),
                    .init(name: "title.storage", typeName: "Title_type", isVariable: true),
                    .init(name: "width", typeName: "Int_type", isVariable: true),
                ]),
            ]
        ).addingFunctions(
            "$S7Drawing6CanvasC5countSivg",
            "$S7Drawing6CanvasC5countSivs",
            "$S7Drawing6CanvasC5titleSSvg",
            "$S7Drawing6CanvasC5widthSivg"
        ).upgradedMachOFile()

        // Every variable there is: no accessor makes another one.
        let interface = try await Self.interface(of: machOFile)
        #expect(Self.variableLines(of: interface) == ["lazy var count: Swift.Int", "final lazy var title: Swift.String", "var width: Swift.Int"], "\(interface)")
        // The dump has the type of the storage.
        let dump = try await DumpedDeclarations.types(of: machOFile).joined(separator: "\n")
        #expect(Self.variableLines(of: dump) == ["lazy var count: Swift.Optional<Swift.Int>", "final lazy var title: Swift.Optional<Swift.String>", "var width: Swift.Int"], "\(dump)")
    }

    @Test("A lazy property recorded by Swift 4.0 is printed by its name")
    func swift4_0Struct() async throws {
        let machOFile = try LegacyMetadataFixture(
            swift3Library: "RecordedLazyProperty",
            release: .swift4,
            types: [Swift3Assembly.typeRecord(.descriptor("Point"))],
            records: [
                Swift3Assembly.type("Point", kind: .structure, mangledName: "7Drawing5PointV", layout: (1, 2), fieldNames: ["count.storage"]),
                Swift3Assembly.symbols("_T07Drawing5PointV5countSifg", "_T07Drawing5PointV5countSifs"),
            ],
            names: [
                Swift4_2Assembly.string("Point_type", "7Drawing5PointV"),
                Swift4_2Assembly.string("Count_type", "SiSg"),
                Swift4_2Assembly.fieldNames("count.storage"),
            ],
            fields: [Swift3Assembly.fieldDescriptor("Point_fields", typeName: "Point_type", fields: [.init("count.storage", typeName: "Count_type")])]
        ).upgradedMachOFile()
        let interface = try await Self.interface(of: machOFile)
        #expect(Self.variableLines(of: interface) == ["lazy var count: Swift.Int"], "\(interface)")
        let dump = try await DumpedDeclarations.types(of: machOFile).joined(separator: "\n")
        #expect(Self.variableLines(of: dump) == ["lazy var count: Swift.Optional<Swift.Int>"], "\(dump)")
    }

    /// The storage of a struct's property is in no symbol, and its getter is.
    @Test("A lazy property without a field descriptor has the type of its getter", arguments: LegacyMetadataFixture.Swift3Release.allCases)
    func propertyFromSymbols(release: LegacyMetadataFixture.Swift3Release) async throws {
        let isSwift3 = release == .swift3
        let machOFile = try LegacyMetadataFixture(
            swift3Library: "LazyPropertyFromSymbols",
            release: release,
            types: [Swift3Assembly.typeRecord(.descriptor("Point"))],
            records: [
                Swift3Assembly.type("Point", kind: .structure, mangledName: isSwift3 ? "V7Drawing5Point" : "7Drawing5PointV", layout: (1, 2), fieldNames: ["count.storage"]),
                Swift3Assembly.symbols(isSwift3 ? "_TFV7Drawing5Pointg5countSi" : "_T07Drawing5PointV5countSifg"),
            ]
        ).upgradedMachOFile()
        let interface = try await Self.interface(of: machOFile)
        #expect(Self.variableLines(of: interface) == ["lazy var count: Swift.Int"], "\(interface)")
        // The storage is an `Optional`, and what of is not recorded.
        let dump = try await DumpedDeclarations.types(of: machOFile).joined(separator: "\n")
        #expect(Self.variableLines(of: dump) == ["lazy var count: /* type not recorded */"], "\(dump)")
    }
}

@Suite(.enabled(if: ArchivedSystem.isArchiveAvailable, "needs the archived macOS 10.12 to 10.15 files"))
struct ArchivedLazyPropertyTests {
    /// Compiled with Swift 4.0, 4.2, 5.0 and 5.1, of which the last has another
    /// name for the storage, and for the class.
    @Test("The lazy properties of CoreKnowledge have the same names in four systems", arguments: [
        ("10.13.6", "CKSQLStatement"),
        ("10.14.3", "CKSQLStatement"),
        ("10.14.4", "CKSQLStatement"),
        ("10.15.7", "Statement"),
    ])
    func coreKnowledge(version: String, statementName: String) async throws {
        let installPath = "/System/Library/PrivateFrameworks/CoreKnowledge.framework/Versions/A/CoreKnowledge"
        let machOFile = try ArchivedSystem(version: version).machOFile(installedAt: installPath).upgradingSwiftMetadata()
        let indexer = SwiftDeclarationIndexer(in: machOFile)
        try await indexer.prepare()

        for (typeName, propertyNames, lazyPropertyNames) in [
            (statementName, ["handle", "connection", "columnCount", "columnNames", "row"], ["columnCount", "columnNames", "row"]),
            ("Matcher", ["comparison", "value", "sql"], ["sql"]),
            ("CKGenericCondition", ["type", "negated", "sql"], ["sql"]),
        ] as [(String, [String], [String])] {
            let typeDefinition = try #require(indexer.allTypeDefinitions.values.first { $0.typeName.name == "CoreKnowledge.\(typeName)" }, "\(version) has no \(typeName)")
            try typeDefinition.index(in: machOFile)
            #expect(typeDefinition.fields.map(\.name) == propertyNames, "\(typeName)")
            let lazyFields = typeDefinition.fields.filter { $0.flags.contains(.isLazy) }
            #expect(lazyFields.map(\.name) == lazyPropertyNames, "\(typeName)")
            // Their accessors are theirs, and no property beside them.
            #expect(lazyFields.allSatisfy { $0.accessorTypeNode != nil }, "\(typeName)")
            #expect(Set(typeDefinition.variables.map(\.name)).isDisjoint(with: lazyPropertyNames), "\(typeName)")
        }
    }
}
