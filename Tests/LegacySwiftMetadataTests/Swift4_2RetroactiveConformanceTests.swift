import Demangling
import Foundation
@testable import LegacySwiftMetadata
import MachOBase
import MachOKit
import MachOSwiftSection
import SwiftDiffing
import SwiftInterface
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

    /// Six tries find the beginning of no conformance here.
    @Test("What may be spent on leaving conformances out is for all names of an image together")
    func shorteningBudget() throws {
        let oldText = "Shy7Drawing4NameVSo8NSObjectCSH10ObjectiveCg_G"
        let budget = Swift4_2ShorteningBudget(tryCount: 6)
        for _ in 0 ..< 2 {
            let name = try Swift4_2MangledName(address: 0, text: oldText, references: []).respellingRetroactiveConformances(within: budget)
            #expect(name.text == "Shy7Drawing4NameVSo8NSObjectCSH10ObjectiveCyHCg_G")
        }
        #expect(!budget.spendTry())
    }

    // MARK: - Symbols

    /// Real names of macOS 10.14.3, with those macOS 10.14.4 has for the same;
    /// the prefix stays that of Swift 4.2.
    @Test("A symbol with a conformance in it gets a name that can be read", arguments: [
        (
            "_$S5TeaUI14TwoLabelButtonC12touchesBegan_4withyShySo7UITouchCSo8NSObjectCSH10ObjectiveCg_G_So7UIEventCSgtF",
            "_$S5TeaUI14TwoLabelButtonC12touchesBegan_4withyShySo7UITouchCG_So7UIEventCSgtF"
        ),
        // Of a private property.
        (
            "_$S5TeaUI18KeyCommandRegistryC11keyCommands33_A61A4F59227765CB75CD800BFFA62F70LLSDySo05UIKeyD0CyycSo8NSObjectCSH10ObjectiveCg_Gvg",
            "_$S5TeaUI18KeyCommandRegistryC11keyCommands33_A61A4F59227765CB75CD800BFFA62F70LLSDySo05UIKeyD0CyycGvg"
        ),
        (
            "_$S8FMClient24VoiceAssistantSyncResultC7devices6anchorACShyAA0bC10DeviceNameCSo8NSObjectCSH10ObjectiveCg_G_SStcfC",
            "_$S8FMClient24VoiceAssistantSyncResultC7devices6anchorACShyAA0bC10DeviceNameCG_SStcfC"
        ),
        // Something of the compiler's behind the name.
        (
            "_$S10Foundation21NSKeyValueObservationC019_swizzle_me_observeC010forKeyPath2of6change7contextySSSg_ypSgSDySo8NSStringCypSo8NSObjectCs8Hashable10ObjectiveCg_GSgSvSgtFTf4dnndn_n",
            "_$S10Foundation21NSKeyValueObservationC019_swizzle_me_observeC010forKeyPath2of6change7contextySSSg_ypSgSDySo8NSStringCypGSgSvSgtFTf4dnndn_n"
        ),
        // `AK` is the set, by its place among what was named so far.
        (
            "_$S7Drawing6CanvasV4mark_2atyShyAA4NameVSo8NSObjectCSH10ObjectiveCg_G_AKtF",
            "_$S7Drawing6CanvasV4mark_2atyShyAA4NameVSo8NSObjectCSH10ObjectiveCyHCg_G_AKtF"
        ),
    ])
    func symbolNames(oldName: String, name: String) throws {
        #expect(throws: DemanglingError.self) { try demangleAsNodeTransient(oldName) }
        #expect(try Swift4_2SymbolRespeller.currentName(ofSymbol: oldName) == name)
        #expect(throws: Never.self) { try demangleAsNodeTransient(name) }
    }

    @Test("A symbol that can be read keeps its name, and so does one that cannot for another reason", arguments: [
        "_$S7Drawing6CanvasV4fillyyF",
        // It has the letters, of an optional.
        "_$S7Drawing6CanvasV4mark_2atySiSg_SitF",
        "_$S7Drawing6CanvasV5namesShyAA4NameVSo8NSObjectCSH10ObjectiveCyHCg_Gvg",
        "_$S7Drawg_",
        "_$S7Drawing\u{1}g_",
    ])
    func symbolNamesToKeep(name: String) throws {
        #expect(try Swift4_2SymbolRespeller.currentName(ofSymbol: name) == nil)
    }

    @Test("A symbol whose conformance is not understood has no new name")
    func unreadableSymbolName() {
        // No protocol in front of the module.
        #expect(throws: UnreadableRecordError.self) {
            try Swift4_2SymbolRespeller.currentName(ofSymbol: "_$S7Drawing6CanvasV4fillyySaySi10ObjectiveCg_GF")
        }
    }

    @Test("A member whose symbol nobody could read is there, exported or not and where it was")
    func members() async throws {
        let oldMethod = "$S7Drawing6CanvasV4mark_2atyShyAA4NameVSo8NSObjectCSH10ObjectiveCg_G_SitF"
        let oldGetter = "$S7Drawing6CanvasV5namesShyAA4NameVSo8NSObjectCSH10ObjectiveCg_Gvg"
        let unreadableName = "$S7Drawing6CanvasV4fillyySaySi10ObjectiveCg_GF"
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift4_2Library: "RespelledSymbols",
            types: ["Name", "Canvas"],
            records: [
                Assembly.module("Module", name: "Drawing"),
                Assembly.structure("Name", name: "Name", parent: "Module"),
                Assembly.structure("Canvas", name: "Canvas", parent: "Module"),
                Swift3Assembly.function(oldMethod, isExported: true),
                Swift3Assembly.function(oldGetter),
                Swift3Assembly.function(unreadableName, isExported: true),
            ]
        ))
        #expect(library.source.skippedRecords.isEmpty)
        let newNames = [
            "_\(oldMethod)": "_$S7Drawing6CanvasV4mark_2atyShyAA4NameVG_SitF",
            "_\(oldGetter)": "_$S7Drawing6CanvasV5namesShyAA4NameVGvg",
        ]
        let originalSymbols = Array(library.originalFile.symbols)
        let symbols = Array(library.machOFile.symbols)
        #expect(symbols.map(\.name) == originalSymbols.map { newNames[$0.name] ?? $0.name })
        for (oldName, newName) in newNames {
            #expect(try library.machOFile.symbolAddress(newName) == library.originalFile.symbolAddress(oldName))
        }
        let exportedNames = Set(library.machOFile.exportedSymbols.map(\.name))
        #expect(exportedNames == Set(library.originalFile.exportedSymbols.map { newNames[$0.name] ?? $0.name }))
        #expect(exportedNames.isSuperset(of: ["_$S7Drawing6CanvasV4mark_2atyShyAA4NameVG_SitF", "_\(unreadableName)"]))
        #expect(!exportedNames.contains("_$S7Drawing6CanvasV5namesShyAA4NameVGvg"))

        let builder = SwiftDiffableInterfaceBuilder(in: library.machOFile)
        try await builder.prepare()
        let canvas = try #require(builder.snapshot().types.first { $0.name == "Drawing.Canvas" })
        #expect(canvas.members.count == 2)
        let method = try #require(canvas.members.first { $0.kind == .function })
        #expect(method.signature.contains("mark(_: Swift.Set<Drawing.Name>, at: Swift.Int)"))
        #expect(method.isExported == true)
        let property = try #require(canvas.members.first { $0.kind == .variable })
        #expect(property.signature.contains("names"))
        #expect(property.isExported == false)
    }

    // MARK: - Records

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
        // Or it would be compared as a property without a type.
        #expect(library.source.unrecordedFacts == [.everySwift4_2File, .fieldTypes])
    }
}
