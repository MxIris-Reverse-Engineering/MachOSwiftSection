import Foundation
@testable import LegacySwiftMetadata
import MachOSwiftSection
import SwiftSectionFixtureSupport
import Testing

private typealias Assembly = Swift4_2Assembly

/// Swift 4.2 spells the conformance of a generic argument that neither the
/// type's module nor the protocol's declares in a way Swift 5 does not read.
@Suite
struct Swift4_2RetroactiveConformanceTests {
    @Test("A conformance is left out of a name, or respelled where something behind it counts on it", arguments: [
        ("Shy7Drawing4NameVSo8NSObjectCSH10ObjectiveCg_G", "Shy7Drawing4NameVG"),
        // Of StocksUI in macOS 10.14.3: the name of the type is a substitution.
        ("5TeaUI16SegmentedControlCy10StocksCore10ChartRangeOAfA0cD11SegmentType0eB0g_G", "5TeaUI16SegmentedControlCy10StocksCore10ChartRangeOG"),
        ("SayShy7Drawing4NameVSo8NSObjectCSH10ObjectiveCg_GG", "SayShy7Drawing4NameVGG"),
        // Two of them, the second spelled with the parts of the first.
        ("Shy7Drawing4NameVSo8NSObjectCSH10ObjectiveCg_G_ShyAA5OtherVAESHAFg_Gt", "Shy7Drawing4NameVG_ShyAA5OtherVGt"),
        // `AG` is the seventh thing named so far, the set itself.
        ("Shy7Drawing4NameVSo8NSObjectCSH10ObjectiveCg_G_AGt", "Shy7Drawing4NameVSo8NSObjectCSH10ObjectiveCyHCg_G_AGt"),
        // Nothing to change.
        ("So19FCHeadlineProviding_p", "So19FCHeadlineProviding_p"),
        ("SDySSSiG", "SDySSSiG"),
    ])
    func spelling(oldText: String, text: String) throws {
        let name = try Swift4_2MangledName(address: 0, text: oldText, references: []).respellingRetroactiveConformances()
        #expect(name.text == text)
        #expect(name.isRespelled == (oldText != text))
    }

    @Test("Every record with the name gets the new one, and references in it lead where they did")
    func sharedNames() throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift4_2Library: "RetroactiveConformances",
            types: ["Name", "Store", "Index"],
            records: [
                Assembly.module("Module", name: "Drawing"),
                Assembly.structure("Name", name: "Name", parent: "Module"),
                Assembly.structure("Store", name: "Store", parent: "Module", fieldCount: 2),
                Assembly.structure("Index", name: "Index", parent: "Module", fieldCount: 1),
            ],
            names: [
                Assembly.symbolicName("Store_type", context: "Store"),
                Assembly.symbolicName("Index_type", context: "Index"),
                Assembly.symbolicName("Name_set", prefix: "Shy", context: "Name", suffix: "So8NSObjectCSH10ObjectiveCg_G"),
                // A reference counts among the things named, as the first.
                Assembly.symbolicName("Name_sets", prefix: "Shy", context: "Name", suffix: "So8NSObjectCSH10ObjectiveCg_G_AEt"),
                Assembly.fieldNames("names", "otherNames", "pair"),
            ],
            fields: [
                Assembly.fieldDescriptor("Store_fields", typeName: "Store_type", fields: [
                    .init(name: "names", typeName: "Name_set"),
                    .init(name: "pair", typeName: "Name_sets"),
                ]),
                Assembly.fieldDescriptor("Index_fields", typeName: "Index_type", fields: [.init(name: "otherNames", typeName: "Name_set")]),
            ]
        ))
        #expect(library.source.skippedRecords.isEmpty)
        #expect(try library.fields(of: library.types[1]) == [
            "let names: Swift.Set<Drawing.Name>",
            "let pair: (Swift.Set<Drawing.Name>, Swift.Set<Drawing.Name>)",
        ])
        #expect(try library.fields(of: library.types[2]) == ["let otherNames: Swift.Set<Drawing.Name>"])
        #expect(try library.fieldTypeSpellings(of: library.types[1]) == ["Shy\u{1}G", "Shy\u{1}So8NSObjectCSH10ObjectiveCyHCg_G_AEt"])
        #expect(try library.fieldTypeSpellings(of: library.types[2]) == ["Shy\u{1}G"])
    }

    @Test("A conformance that is not understood costs the property, not the type")
    func unreadableConformance() throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift4_2Library: "UnreadableConformance",
            types: ["Store"],
            records: [
                Assembly.module("Module", name: "Drawing"),
                Assembly.structure("Store", name: "Store", parent: "Module", fieldCount: 2),
            ],
            names: [
                Assembly.symbolicName("Store_type", context: "Store"),
                // No protocol in front of the module.
                Assembly.string("Broken_type", "SaySi10ObjectiveCg_G"),
                Assembly.string("Int_type", "Si"),
                Assembly.fieldNames("broken", "count"),
            ],
            fields: [
                Assembly.fieldDescriptor("Store_fields", typeName: "Store_type", fields: [
                    .init(name: "broken", typeName: "Broken_type"),
                    .init(name: "count", typeName: "Int_type"),
                ]),
            ]
        ))
        #expect(try library.fields(of: library.types[0]) == ["let broken", "let count: Swift.Int"])
        #expect(library.skippedAddresses(of: "__swift4_fieldmd").count == 1)
    }
}
