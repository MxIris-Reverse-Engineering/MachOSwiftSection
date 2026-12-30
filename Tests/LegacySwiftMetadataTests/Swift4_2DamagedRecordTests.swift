import Foundation
@testable import LegacySwiftMetadata
import MachOBase
import MachOKit
import MachOSwiftSection
import SwiftSectionFixtureSupport
import Testing

private typealias Assembly = Swift4_2Assembly

@Suite
struct Swift4_2DamagedRecordTests {
    @Test("A damaged record costs that record and is reported; its neighbors stay")
    func damagedRecords() throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift4_2Library: "DamagedRecords",
            types: ["Point", ".long 0x40000000", "Unknown_kind", "Orphan", "Nameless", "Last"],
            records: [
                Assembly.module("Module", name: "Drawing"),
                Assembly.structure("Point", name: "Point", parent: "Module", fieldCount: 2),
                // 5 is no kind of context.
                "\"_Unknown_kind\":\n.long 5\n.long 0",
                Assembly.structure("Orphan", name: "Orphan", parent: "Unknown_kind"),
                "\"_Nameless\":\n.long 0x51\n\(Assembly.reference(to: "Module"))\n.long 0x40000000\n.long 0\n.long 0\n.long 0",
                Assembly.structure("Last", name: "Last", parent: "Module", fieldCount: 1),
            ],
            names: [
                Assembly.symbolicName("Point_type", context: "Point"),
                Assembly.symbolicName("Last_type", context: "Last"),
                Assembly.symbolicName("Unknown_type", context: "Unknown_kind"),
                Assembly.string("Int_type", "Si"),
                Assembly.fieldNames("x", "broken"),
            ],
            fields: [
                Assembly.fieldDescriptor("Point_fields", typeName: "Point_type", fields: [
                    .init(name: "x", typeName: "Int_type"),
                    .init(name: "broken", typeName: "Unknown_type"),
                ]),
                Assembly.fieldDescriptor("Damaged_fields", typeName: "Int_type", claimedFieldCount: 0x1000_0000, fields: [.init(name: "x", typeName: "Int_type")]),
                Assembly.fieldDescriptor("Last_fields", typeName: "Last_type", fields: [.init(name: "x", typeName: "Int_type")]),
            ]
        ))

        #expect(try library.typeNames == ["Drawing.Point", "Drawing.Last"])
        #expect(try library.fields(of: library.types[0]) == ["let x: Swift.Int", "let broken"])
        #expect(try library.fields(of: library.types[1]) == ["let x: Swift.Int"])

        let listAddress = try library.originalFile.symbolAddress("_legacy_fixture_section_0")
        let unreadableTypes = try [listAddress + 4] + ["_Unknown_kind", "_Orphan", "_Nameless"].map { try library.originalFile.symbolAddress($0) }
        #expect(Set(library.skippedAddresses(of: "__swift4_types")) == Set(unreadableTypes))
        #expect(try library.skippedAddresses(of: "__swift4_fieldmd").contains(library.originalFile.symbolAddress("_Damaged_fields")))

        // The section can be walked from end to end again.
        let fieldDescriptors = try library.machOFile.swift.fieldDescriptors
        #expect(fieldDescriptors.filter { $0.kind == .struct }.count == 2)
    }

    @Test("Contexts that lead back to one another are left out")
    func loopingContexts() throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift4_2Library: "LoopingContexts",
            types: ["First", "Second", "Itself", "Extending", "Point"],
            records: [
                Assembly.module("Module", name: "Drawing"),
                Assembly.structure("First", name: "First", parent: "Second"),
                Assembly.structure("Second", name: "Second", parent: "First"),
                Assembly.structure("Itself", name: "Itself", parent: "Itself"),
                // Declared in an extension of itself: not a loop of parents, but
                // one for whoever writes the type's name.
                Assembly.extensionContext("Extension", module: "Module", extendedTypeName: "Extending_type"),
                Assembly.structure("Extending", name: "Extending", parent: "Extension"),
                Assembly.structure("Point", name: "Point", parent: "Module"),
            ],
            names: [Assembly.symbolicName("Extending_type", context: "Extending")]
        ))
        #expect(try library.typeNames == ["Drawing.Point"])
        let loopingTypes = try ["_First", "_Second", "_Itself", "_Extending"].map { try library.originalFile.symbolAddress($0) }
        #expect(Set(library.skippedAddresses(of: "__swift4_types")).isSuperset(of: loopingTypes))
    }

    @Test("A chain of parents deeper than readers follow is left out, whatever its length", arguments: [100, 1000])
    func deeplyNestedContexts(depth: Int) throws {
        let contexts = (1 ... depth).map { Assembly.anonymousContext("Context_\($0)", parent: $0 == 1 ? "Module" : "Context_\($0 - 1)") }
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift4_2Library: "DeeplyNestedContexts\(depth)",
            types: ["Buried", "Point"],
            records: [Assembly.module("Module", name: "Drawing")] + contexts + [
                Assembly.structure("Buried", name: "Buried", parent: "Context_\(depth)"),
                Assembly.structure("Point", name: "Point", parent: "Module"),
            ]
        ))
        let isReadable = depth < 256
        #expect(library.types.count == (isReadable ? 2 : 1))
        #expect(library.source.skippedRecords.isEmpty == isReadable)
    }

    @Test("A superclass that cannot be read costs the superclass")
    func unreadableSuperclass() throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift4_2Library: "UnreadableSuperclass",
            types: ["Canvas"],
            records: [
                Assembly.module("Module", name: "Drawing"),
                "\"_Unknown_kind\":\n.long 5\n.long 0",
                Assembly.class("Canvas", name: "Canvas", parent: "Module", superclass: .init(kind: 0, symbol: "Unknown_kind")),
            ]
        ))
        #expect(try library.superclassName(of: library.class(named: "Drawing.Canvas")) == nil)
        #expect(try library.skippedAddresses(of: "__swift4_types").contains(library.originalFile.symbolAddress("_Canvas")))
    }

    @Test("A list that does not lie in the file fails the whole rewrite", arguments: ["__swift4_types", "__swift4_protos", "__swift4_proto", "__swift4_fieldmd"])
    func listOutsideTheFile(sectionName: String) throws {
        let fixture = LegacyMetadataFixture(
            swift4_2Library: "ListOutsideTheFile",
            types: ["Point"],
            protocols: ["Container"],
            conformances: ["Point_container"],
            records: [
                Assembly.module("Module", name: "Drawing"),
                Assembly.structure("Point", name: "Point", parent: "Module"),
                Assembly.conformance("Point_container", of: .descriptor("Point"), to: Assembly.reference(to: "Container"), witnessTable: .table("Point_table")),
            ],
            names: [Assembly.symbolicName("Point_type", context: "Point")],
            fields: [Assembly.fieldDescriptor("Point_fields", typeName: "Point_type")],
            data: [
                Assembly.protocol("Container", mangledName: "$S7Drawing9ContainerP"),
                Assembly.witnessTable("Point_table", conformance: "Point_container"),
            ]
        )
        var listAddress: UInt64 = 0
        let damagedLibrary = try CompiledFixtureCopies.patchedCopy(of: fixture.libraryURL()) { contents, machOFile in
            let section = try #require(try LegacyImage(machOFile).section(named: sectionName))
            listAddress = section.address
            let sizeOffset = section.headerFileOffset + 40
            let size: UInt64 = 0x1000_0000
            contents.replaceSubrange(sizeOffset ..< sizeOffset + 8, with: withUnsafeBytes(of: size.littleEndian) { Array($0) })
        }
        let machOFile = try MachOFile(url: damagedLibrary)
        #expect(throws: SwiftMetadataUpgradeError.malformedRecord(section: sectionName, address: listAddress)) {
            try machOFile.upgradingSwiftMetadata()
        }
    }
}
