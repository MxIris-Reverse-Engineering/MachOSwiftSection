import Demangling
import Foundation
@testable import LegacySwiftMetadata
import MachOBase
import MachOKit
import MachOSwiftSection
import Semantic
@_spi(Internals) import SwiftInspection
import SwiftInterface
import SwiftSectionFixtureSupport
@_spi(Internals) import SwiftSymbols
import Testing

private typealias Assembly = Swift3Assembly

/// The names of conformances and of what is in constrained extensions, which
/// Swift 3.0 to 4.0 wrote with more generic constraints than Swift 4.2 does.
///
/// The names are without the underscore a file has in front of every symbol.
/// Where it does not say otherwise, the old ones are of macOS 10.12.6 (`_T`) or
/// 10.13.6 (`_T0`), and the expected ones what 10.14.3 has for the same thing.
@Suite
struct Swift3ConformanceNameTests {
    struct WitnessTable: Sendable {
        let mangledName: String
        let isExported: Bool

        static func exported(_ mangledName: String) -> Self { Self(mangledName: mangledName, isExported: true) }
        static func hidden(_ mangledName: String) -> Self { Self(mangledName: mangledName, isExported: false) }
    }

    /// Of an image with the witness tables. It exports something else besides
    /// them, unless that is left out.
    private static func mangling(knowing witnessTables: [WitnessTable], hasOtherExports: Bool = true) -> Swift3Mangling {
        var swiftSymbols = witnessTables.map { SymbolTableRewriter.Symbol(name: "_" + $0.mangledName, address: 0, isExported: $0.isExported) }
        swiftSymbols.append(SymbolTableRewriter.Symbol(name: "__T07Drawing5PointVMn", address: 0, isExported: hasOtherExports))
        // The name tells its grammar, whichever the image has.
        let mangling = Swift3Mangling(grammar: .swift4)
        return mangling.knowing(Swift3KnownConformances(swiftSymbols: swiftSymbols, mangling: mangling))
    }

    private static func currentName(of mangledName: String, knowing witnessTables: [WitnessTable] = [], hasOtherExports: Bool = true) -> String? {
        OldManglingNormalizer(mangling: mangling(knowing: witnessTables, hasOtherExports: hasOtherExports))
            .currentName(ofSymbol: "_" + mangledName)
            .map { String($0.dropFirst()) }
    }

    // MARK: - Conformances of generic types

    @Test("A conformance of a generic type goes without the type's own signature, wherever it is named", arguments: [
        // Witnesses.
        (
            "_T010Foundation27_JSONKeyedDecodingContainer33_12768CA107A31EF2DCE034FD75B541C9LLVyxGs05KeyedcD8ProtocolAAs9CodingKeyRzlsAFP8containsSb0O0QzFTW",
            "$s10Foundation27_JSONKeyedDecodingContainer33_12768CA107A31EF2DCE034FD75B541C9LLVyxGs05KeyedcD8ProtocolAAsAFP8containsySb3KeyQzFTW"
        ),
        (
            "_T010Foundation28_PlistKeyedDecodingContainer33_5692656F4C05BA2A580AE9322E9FB0A6LLVyxGs0cdE8ProtocolAAs9CodingKeyRzlsAFP7allKeysSay0P0QzGfgTW",
            "$s10Foundation28_PlistKeyedDecodingContainer33_5692656F4C05BA2A580AE9322E9FB0A6LLVyxGs0cdE8ProtocolAAsAFP7allKeysSay3KeyQzGvgTW"
        ),
        ("_TTWurGSRx_s10CollectionsFS_g7isEmptySb", "$sSRyxGSlsSl7isEmptySbvgTW"),
        ("_TTWuRxs8HashablerGVs3Setx_S_sFS_g9hashValueSi", "$sShyxGSHsSH9hashValueSivgTW"),
        // Witness tables, patterns of them, accessors and what fills one in.
        ("_T0SPyxGs7CVarArgslWP", "$sSPyxGs7CVarArgsWP"),
        ("_T0SRyxGs8SequenceslWG", "$sSRyxGSTsWG"),
        ("_T0SayxGs8SequenceslWa", "$sSayxGSTsWa"),
        ("_T0s10DictionaryVyxq_Gs10Collectionss8HashableRzr0_lWI", "$sSDyxq_GSlsWI"),
        ("_TWPurGSPx_s8Hashables", "$sSPyxGSHsWP"),
        ("_TWau0_Rxs8HashablerGVs10Dictionaryxq__s21_ObjectiveCBridgeable10Foundation", "$sSDyxq_Gs21_ObjectiveCBridgeable10FoundationWa"),
        // Accessors of associated types.
        ("_T0s10DictionaryVyxq_Gs8Sequencess8HashableRzr0_l7ElementWt", "$sSDyxq_GSTs7ElementWt"),
        ("_T0s3SetVyxGs8Sequencess8HashableRzl03SubB0Wt", "$sShyxGSTs11SubSequenceWt"),
        // The cached table of one instantiation.
        ("_T0Says5UInt8VGSayxGs8SequenceslWL", "$sSays5UInt8VGSayxGSTsWL"),
        ("_TWLGSaSi_urGSax_s8Sequences", "$sSaySiGSayxGSTsWL"),
    ] as [(String, String)])
    func genericTypes(mangledName: String, expectedName: String) {
        #expect(Self.currentName(of: mangledName) == expectedName)
    }

    /// Each of them is one of a type inside all those before.
    @Test("A name with 20,000 constrained extensions inside one another is read in reasonable time", .timeLimit(.minutes(1)))
    func deeplyNestedExtensions() {
        let extensions = String(repeating: "AAs8HashableRzlE1BV", count: 20000)
        let name = Self.currentName(of: "_T07Drawing3BoxV\(extensions)Mn", knowing: [.exported("_T07Drawing3BoxVyxGs8Sequence7DrawinglWP")])
        #expect(name?.hasPrefix("$s7Drawing3BoxV") == true)
    }

    // MARK: - Conformances the importer made

    private static let localeKeyTables: [WitnessTable] = [
        .hidden("_T0So8NSLocaleC3KeyVs16RawRepresentable10FoundationWP"),
        .hidden("_T0So8NSLocaleC3KeyVs21_ObjectiveCBridgeable10FoundationWP"),
    ]

    @Test("A conformance of a type from C whose witness table is not exported is the importer's", arguments: [
        (
            "_T0So8NSLocaleC3KeyVs16RawRepresentable10FoundationsAEP8rawValue0cG0QzfgTW",
            Swift3ConformanceNameTests.localeKeyTables,
            "$sSo11NSLocaleKeyaSYSCSY8rawValue03RawD0QzvgTW"
        ),
        (
            "_T0So8NSLocaleC3KeyVs21_ObjectiveCBridgeable10FoundationsAEP09_bridgeToC1C01_C5CTypeQzyFTW",
            Swift3ConformanceNameTests.localeKeyTables,
            "$sSo11NSLocaleKeyas21_ObjectiveCBridgeableSCsACP09_bridgeToC1C01_C5CTypeQzyFTW"
        ),
        (
            "_T0SC11qos_class_tVs9Equatable6DarwinsACP2eeoiSbx_xtFZTW",
            [.hidden("_T0SC11qos_class_tVs9Equatable6DarwinWP")],
            "$sSo11qos_class_taSQSCSQ2eeoiySbx_xtFZTW"
        ),
        (
            "_T0SC11CMTimeFlagsVs10SetAlgebra9CoreMediasACP8containsSb7ElementQzFTW",
            [.hidden("_T0SC11CMTimeFlagsVs10SetAlgebra9CoreMediaWP")],
            "$sSo11CMTimeFlagsVs10SetAlgebraSCsACP8containsySb7ElementQzFTW"
        ),
        ("_T0SC11CMTimeFlagsVs9Equatable9CoreMediaWP", [.hidden("_T0SC11CMTimeFlagsVs9Equatable9CoreMediaWP")], "$sSo11CMTimeFlagsVSQSCWP"),
        (
            "_TTWVSC11CMTimeFlagss10SetAlgebra9CoreMediaFS0_g7isEmptySb",
            [.hidden("_TWPVSC11CMTimeFlagss10SetAlgebra9CoreMedia")],
            "$sSo11CMTimeFlagsVs10SetAlgebraSCsACP7isEmptySbvgTW"
        ),
        (
            "_TTWVSC11CMTimeFlagss16RawRepresentable9CoreMediaFS0_g8rawValuewx8RawValue",
            [.hidden("_TWPVSC11CMTimeFlagss16RawRepresentable9CoreMedia")],
            "$sSo11CMTimeFlagsVSYSCSY8rawValue03RawD0QzvgTW"
        ),
    ] as [(String, [Swift3ConformanceNameTests.WitnessTable], String)])
    func importersConformances(mangledName: String, witnessTables: [WitnessTable], expectedName: String) {
        #expect(Self.currentName(of: mangledName, knowing: witnessTables) == expectedName)
    }

    @Test("A conformance keeps its module when it is of the source, or nothing says whose it is", arguments: [
        // Exported, so written in the overlay. The witness itself never is.
        (
            "_T0SC6CMTimeVs9Equatable9CoreMediasACP2eeoiSbx_xtFZTW",
            [.exported("_T0SC6CMTimeVs9Equatable9CoreMediaWP")],
            "$sSo6CMTimeaSQ9CoreMediaSQ2eeoiySbx_xtFZTW"
        ),
        (
            "_TTWVSC6CMTimes9Equatable9CoreMediaZFS0_oi2eefTxx_Sb",
            [.exported("_TWPVSC6CMTimes9Equatable9CoreMedia")],
            "$sSo6CMTimeaSQ9CoreMediaSQ2eeoiySbx_xtFZTW"
        ),
        // Another protocol than the one with a table.
        (
            "_T0SC6CMTimeVs10Comparable9CoreMediasACP1loiSbx_xtFZTW",
            [.hidden("_T0SC6CMTimeVs9Equatable9CoreMediaWP")],
            "$sSo6CMTimeaSL9CoreMediaSL1loiySbx_xtFZTW"
        ),
        // No table at all, as in a stripped image.
        ("_T0SC6CMTimeVs9Equatable9CoreMediasACP2eeoiSbx_xtFZTW", [], "$sSo6CMTimeaSQ9CoreMediaSQ2eeoiySbx_xtFZTW"),
        // Not a type from C: a private conformance.
        (
            "_T07Drawing5PointVs9EquatableAAsADP2eeoiSbx_xtFZTW",
            [.hidden("_T07Drawing5PointVs9EquatableAAWP")],
            "$s7Drawing5PointVSQAASQ2eeoiySbx_xtFZTW"
        ),
        // In 10.12.6 the importer's conformances of the enums for errors are
        // exported as well: 10.14.3 has `SC` here.
        (
            "_TTWOSC11CKErrorCodes9Equatable8CloudKitZFS0_oi2eefTxx_Sb",
            [.exported("_TWPOSC11CKErrorCodes9Equatable8CloudKit")],
            "$sSo11CKErrorCodeVSQ8CloudKitSQ2eeoiySbx_xtFZTW"
        ),
    ] as [(String, [Swift3ConformanceNameTests.WitnessTable], String)])
    func conformancesOfSource(mangledName: String, witnessTables: [WitnessTable], expectedName: String) {
        #expect(Self.currentName(of: mangledName, knowing: witnessTables) == expectedName)
    }

    @Test("An image that exports nothing does not say who made a conformance")
    func imageWithoutExports() {
        let mangledName = "_T0SC11qos_class_tVs9Equatable6DarwinsACP2eeoiSbx_xtFZTW"
        let witnessTables: [WitnessTable] = [.hidden("_T0SC11qos_class_tVs9Equatable6DarwinWP")]
        #expect(Self.currentName(of: mangledName, knowing: witnessTables, hasOtherExports: false) == "$sSo11qos_class_taSQ6DarwinSQ2eeoiySbx_xtFZTW")
    }

    // MARK: - Constrained extensions

    @Test("The signature of a protocol's extension goes without the conformance to the protocol", arguments: [
        ("_T0s8SequencePssAARzs10Comparable7ElementRpzlE3maxAESgyF", "$sSTsSL7ElementRpzrlE3maxABSgyF"),
        ("_T0s10CollectionPssAARz11SubSequenceQzRszlE11removeFirstySiF", "$sSls11SubSequenceQzRszrlE11removeFirstyySiF"),
        ("_T0s7CVarArgP10FoundationsAARzs21_ObjectiveCBridgeableRzlE05_cVarB8EncodingSaySiGfg", "$ss7CVarArgP10Foundations21_ObjectiveCBridgeableRzrlE05_cVarB8EncodingSaySiGvg"),
        ("_T0s5ErrorP10FoundationAC13CustomNSErrorRzlE7_domainSSfg", "$ss5ErrorP10FoundationAC13CustomNSErrorRzrlE7_domainSSvg"),
        ("_T0s8SequenceP6AppKitsAARzSC6CGRectV7ElementRtzlE4clipyyF", "$sST6AppKitSo6CGRectV7ElementRtzrlE4clipyyF"),
        // `Self` is a type, so it does not conform to the protocol.
        ("_T0s14_AppendKeyPathPss03AnybC0CRszlE9appendingADSgAD4path_tF", "$ss14_AppendKeyPathPss03AnybC0CRszrlE9appending4pathADSgAD_tF"),
        ("_TFesRxs9OptionSetxzwx7ElementrS_8containsfxSb", "$ss9OptionSetPs7ElementQzRszrlE8containsySbxF"),
        ("_TFesRxs20LazySequenceProtocolxzwx8ElementsrS_g8elementsx", "$ss20LazySequenceProtocolPs8ElementsQzRszrlE8elementsxvg"),
        ("_TFesRxs8SequencexzwxPS_8IteratorrS_12makeIteratorfT_x", "$sSTs8IteratorSTQzRszrlE04makeA0xyF"),
    ] as [(String, String)])
    func protocolExtensions(mangledName: String, expectedName: String) {
        #expect(Self.currentName(of: mangledName) == expectedName)
    }

    private static let dictionaryTable = WitnessTable.exported("_T0s10DictionaryVyxq_Gs8Sequencess8HashableRzr0_lWP")
    private static let walkerTable = WitnessTable.exported("_T07Drawing6WalkerVyxGs8HashableAAs8SequenceRzs9Equatable7ElementRpzlWP")

    @Test("The signature of a generic type's extension goes without what a conformance of the type says it asks for", arguments: [
        ("_T0s10DictionaryVss8HashableRzs9EquatableR_r0_lE2eeoiSbAByxq_G_AFtFZ", Swift3ConformanceNameTests.dictionaryTable, "$sSDsSQR_rlE2eeoiySbSDyxq_G_ABtFZ"),
        (
            "_T010Foundation11MeasurementVAASo9DimensionCRbzlE7convertyx2to_tF",
            .exported("_T010Foundation11MeasurementVyxGs8HashableAASo4UnitCRbzlWP"),
            "$s10Foundation11MeasurementVAASo11NSDimensionCRbzrlE7convert2toyx_tF"
        ),
        (
            "_T0s3SetVss11AnyHashableVRszlE6removeqd__Sgqd__s0C0Rd__lF",
            .exported("_T0s3SetVyxGs8Sequencess8HashableRzlWP"),
            "$sShss11AnyHashableVRszrlE6removeyqd__Sgqd__SHRd__lF"
        ),
        // Two parameters, and nothing asked of them.
        (
            "_T0s20ManagedBufferPointerVss05_HeapB7Header_Rzr0_lE7storageyXlSgfg",
            .exported("_T0s20ManagedBufferPointerVyxq_Gs9Equatablesr0_lWP"),
            "$ss20ManagedBufferPointerVss05_HeapB7Header_RzrlE7storageyXlSgvg"
        ),
        // Of 10.12.6 alone, where `Range` was another type.
        ("_TFesRxs10Comparablexs12ForwardIndexrVs5Range8containsfxSb", .exported("_TWPuRxs12ForwardIndexrGVs5Rangex_s8Sequences"), "$sSnsSLRzrlE8containsySbxF"),
        // Of no system. With two protocols that could have it, the extension
        // says whose associated type `Element` is, and the type does not.
        ("_T07Drawing6WalkerVAAs8SequenceRzs10ComparableRzs9Equatable7ElementsADPRpzlE5countSiyF", Swift3ConformanceNameTests.walkerTable, "$s7Drawing6WalkerVAASLRzrlE5countSiyF"),
        // A type in such an extension is named with it.
        ("_T0s10DictionaryV7Drawings8HashableRzs9EquatableR_r0_lE3RunVMn", Swift3ConformanceNameTests.dictionaryTable, "$sSD7DrawingSQR_rlE3RunVMn"),
    ] as [(String, Swift3ConformanceNameTests.WitnessTable, String)])
    func genericTypeExtensions(mangledName: String, witnessTable: WitnessTable, expectedName: String) {
        #expect(Self.currentName(of: mangledName, knowing: [witnessTable]) == expectedName)
    }

    /// `extension Dictionary where Value: Equatable { struct Run }`, and an
    /// extension of that: what it asks for is known by the name it has once the
    /// extension around it is known.
    @Test("What a type in a constrained extension asks for is known whichever witness table comes first")
    func typeInExtension() {
        let runTable = WitnessTable.exported("_T0s10DictionaryV7Drawings8HashableRzs9EquatableR_r0_lE3RunVyxq__Gs8SequenceACsADRzsAER_r0_lWP")
        let mangledName = "_T0s10DictionaryV7Drawings8HashableRzs9EquatableR_r0_lE3RunVACsADRzs10ComparableRzsAER_r0_lE4walkyyF"
        for witnessTables in [[runTable, Self.dictionaryTable], [Self.dictionaryTable, runTable]] {
            #expect(Self.currentName(of: mangledName, knowing: witnessTables) == "$sSD7DrawingSQR_rlE3RunVAASLRzrlE4walkyyF")
        }
    }

    /// To this day the name has all of the signature.
    @Test("The signature of an extension stays when the type has one parameter and asks for nothing")
    func extensionOfUnconstrainedType() throws {
        let witnessTables: [WitnessTable] = [.exported("_T0SayxGs8SequenceslWP")]
        let mangledName = "_T0Sa7DrawingSiRszlE5totalSifg"
        #expect(Self.currentName(of: mangledName, knowing: witnessTables) == "$sSa7DrawingSiRszlE5totalSivg")
        // It is known to be right.
        #expect(try !Self.mangling(knowing: witnessTables).currentDeclaration(mangledAs: mangledName).hasWholeExtensionSignature)
    }

    @Test("What four types of the standard library ask for is known in every image", arguments: [
        ("_T0s5RangeV10FoundationSiRszlEABySiGSgSC8_NSRangeVcfC", "$sSn10FoundationSiRszrlEySnySiGSgSo8_NSRangeVcfC"),
        ("_T0s5RangeV10Foundations13BinaryIntegerRzlEAByxGSgSC8_NSRangeVcfC", "$sSn10FoundationSzRzrlEySnyxGSgSo8_NSRangeVcfC"),
        // Of no system.
        ("_T0s10DictionaryV7Drawings8HashableRzs9EquatableR_r0_lE5totalSifg", "$sSD7DrawingSQR_rlE5totalSivg"),
        ("_T0s3SetV7Drawings8HashableRzs10ComparableRzlE5totalSifg", "$sSh7DrawingSLRzrlE5totalSivg"),
        ("_T0s11ClosedRangeV7DrawingSiRszlE5totalSifg", "$sSN7DrawingSiRszrlE5totalSivg"),
        // Another module's.
        ("_T07Drawing3SetVAAs8HashableRzlE5totalSifg", "$s7Drawing3SetVAASHRzlE5totalSivg"),
    ] as [(String, String)])
    func standardLibraryTypes(mangledName: String, expectedName: String) {
        #expect(Self.currentName(of: mangledName) == expectedName)
    }

    /// With more than one parameter, it has no number of them whatever the type
    /// asks for.
    @Test("The constraints of an extension stay when nothing says what the type asks for, and are counted", arguments: [
        ("_T0s23_NativeDictionaryBufferVss8HashableRzr0_lE12assertingGetq_xF", "$ss23_NativeDictionaryBufferVsSHRzrlE12assertingGetyq_xF"),
        ("_T0Sa7DrawingSiRszlE5totalSifg", "$sSa7DrawingSiRszlE5totalSivg"),
    ] as [(String, String)])
    func extensionOfUnknownType(mangledName: String, expectedName: String) throws {
        #expect(Self.currentName(of: mangledName, knowing: [Self.walkerTable]) == expectedName)
        #expect(try Self.mangling(knowing: [Self.walkerTable]).currentDeclaration(mangledAs: mangledName).hasWholeExtensionSignature)
    }

    @Test("A damaged name of a witness table costs what it would have told")
    func damagedWitnessTables() {
        let witnessTables: [WitnessTable] = [
            .exported("_T0WP"), .exported("_TWP"), .exported("_T0s10DictionaryVyxq_Gs8Sequencess8HashableRzr0_WP"),
            .exported("_T0s10Dictionary\u{1}WP"), .hidden("_T07Drawing5PointVWP"), Self.dictionaryTable,
        ]
        #expect(Self.currentName(of: "_T0s10DictionaryVss8HashableRzs9EquatableR_r0_lE2eeoiSbAByxq_G_AFtFZ", knowing: witnessTables) == "$sSDsSQR_rlE2eeoiySbSDyxq_G_ABtFZ")
    }
}

// MARK: - A whole file

extension Swift3Release {
    /// The one of two spellings this compiler has.
    fileprivate func spelling(_ swift3Spelling: String, _ swift4Spelling: String) -> String {
        switch self {
        case .swift3: swift3Spelling
        case .swift4: swift4Spelling
        }
    }
}

/// The module `Drawing`, with a part of `CoreMedia` in it:
///
///     struct Box<Content: Equatable> {}
///     extension Box: Hashable { func first() }
///     extension Box where Content: Comparable {
///         var largest: Int { get }
///         func sorted()
///         struct Row { func count() -> Int }
///     }
///     extension CMTime: Hashable { func first() }
///
/// and a conformance `CMTime: Sequence` the importer made, with a witness
/// `second()`. The requirements are of no such protocols, which nobody checks.
@Suite
struct Swift3ConformancesOfFileTests {
    private static func library(release: Swift3Release) throws -> UpgradedLibrary {
        let sequenceSymbol = release.spelling("_TMps8Sequence", "_T0s8SequenceMp")
        let boxTable = release.spelling("_TWPuRxs9EquatablerGV7Drawing3Boxx_s8HashableS0_", "_T07Drawing3BoxVyxGs8HashableAAs9EquatableRzlWP")
        let timeTable = release.spelling("_TWPVSC6CMTimes8Hashable9CoreMedia", "_T0SC6CMTimeVs8Hashable9CoreMediaWP")
        let importersTable = release.spelling("_TWPVSC6CMTimes8Sequence9CoreMedia", "_T0SC6CMTimeVs8Sequence9CoreMediaWP")
        return try UpgradedLibrary(LegacyMetadataFixture(
            swift3Library: "Swift3ConformancesOfFile",
            release: release,
            types: [Assembly.typeRecord(.descriptor("Box")), Assembly.typeRecord(.descriptor("Row"))],
            conformances: [
                Assembly.conformance(of: .descriptor("Box"), witnessTable: boxTable),
                Assembly.conformance(of: .nonuniqueMetadata("Time_metadata"), witnessTable: timeTable),
                Assembly.conformance(of: .nonuniqueMetadata("Time_metadata"), to: Swift4_2Assembly.reference(to: "Sequence_slot", flags: 1), witnessTable: importersTable),
            ],
            records: [
                Assembly.type("Box", kind: .structure, mangledName: release.spelling("V7Drawing3Box", "7Drawing3BoxV"), genericParameters: .init(parameterCount: 1, argumentCount: 2)),
                Assembly.type(
                    "Row",
                    kind: .structure,
                    mangledName: release.spelling("Ve7DrawingRxs9Equatablexs10ComparablerVS_3Box3Row", "7Drawing3BoxVAAs9EquatableRzs10ComparableRzlE3RowV"),
                    genericParameters: .init(isInsideType: true, isInsideGenericType: true)
                ),
                Assembly.type("Time", kind: .structure, mangledName: release.spelling("VSC6CMTime", "SC6CMTimeV")),
            ],
            data: [
                Assembly.valueMetadata("Time_metadata", kind: 1, descriptor: "Time"),
                Swift4_2Assembly.slot("Sequence_slot", target: sequenceSymbol),
                Assembly.witnessTable(boxTable, [boxWitness(in: release)], isExported: true),
                Assembly.witnessTable(timeTable, [timeWitness(in: release)], isExported: true),
                Assembly.witnessTable(importersTable, [importersWitness(in: release)]),
            ],
            undefinedSymbols: [sequenceSymbol]
        ).addingFunctions(
            boxWitness(in: release),
            timeWitness(in: release),
            importersWitness(in: release),
            extensionGetter(in: release),
            extensionMethod(in: release),
            rowMethod(in: release)
        ))
    }

    private static func boxWitness(in release: Swift3Release) -> String {
        release.spelling("_TTWuRxs9EquatablerGV7Drawing3Boxx_s8HashableS0_FS2_5firstfT_T_", "_T07Drawing3BoxVyxGs8HashableAAs9EquatableRzlsAEP5firstyyFTW")
    }

    private static func timeWitness(in release: Swift3Release) -> String {
        release.spelling("_TTWVSC6CMTimes8Hashable9CoreMediaFS0_5firstfT_T_", "_T0SC6CMTimeVs8Hashable9CoreMediasACP5firstyyFTW")
    }

    private static func importersWitness(in release: Swift3Release) -> String {
        release.spelling("_TTWVSC6CMTimes8Sequence9CoreMediaFS0_6secondfT_T_", "_T0SC6CMTimeVs8Sequence9CoreMediasACP6secondyyFTW")
    }

    private static func extensionGetter(in release: Swift3Release) -> String {
        release.spelling("_TFe7DrawingRxs9Equatablexs10ComparablerVS_3Boxg7largestSi", "_T07Drawing3BoxVAAs9EquatableRzs10ComparableRzlE7largestSifg")
    }

    private static func extensionMethod(in release: Swift3Release) -> String {
        release.spelling("_TFe7DrawingRxs9Equatablexs10ComparablerVS_3Box6sortedfT_T_", "_T07Drawing3BoxVAAs9EquatableRzs10ComparableRzlE6sortedyyF")
    }

    private static func rowMethod(in release: Swift3Release) -> String {
        release.spelling("_TFVe7DrawingRxs9Equatablexs10ComparablerVS_3Box3Row5countfT_Si", "_T07Drawing3BoxVAAs9EquatableRzs10ComparableRzlE3RowV5countSiyF")
    }

    @Test("The symbols of a file have what its witness tables say of its conformances", arguments: Swift3Release.allCases)
    func symbols(release: Swift3Release) throws {
        let library = try Self.library(release: release)
        #expect(library.source.skippedRecords.isEmpty)
        for (oldName, expectedName) in [
            (Self.boxWitness(in: release), "_$s7Drawing3BoxVyxGSHAASH5firstyyFTW"),
            (Self.timeWitness(in: release), "_$sSo6CMTimeaSH9CoreMediaSH5firstyyFTW"),
            (Self.importersWitness(in: release), "_$sSo6CMTimeaSTSCST6secondyyFTW"),
            (Self.extensionGetter(in: release), "_$s7Drawing3BoxVAASLRzrlE7largestSivg"),
            (Self.extensionMethod(in: release), "_$s7Drawing3BoxVAASLRzrlE6sortedyyF"),
            (Self.rowMethod(in: release), "_$s7Drawing3BoxVAASLRzrlE3RowV5countSiyF"),
        ] {
            #expect(try library.symbolNames(at: library.offset(ofSymbol: "_" + oldName)) == [expectedName])
        }
    }

    /// As the interface looks them up: by the node of the descriptor.
    @Test("A type in a constrained extension has its members", arguments: Swift3Release.allCases)
    func membersOfTypeInExtension(release: Swift3Release) throws {
        let library = try Self.library(release: release)
        try #require(library.types.count == 3)
        let row = library.types[1]
        let rowName = try library.name(of: row, options: .interfaceTypeBuilderOnly)
        #expect(rowName == "Drawing.Box.Row")
        let members = try SwiftSymbolIndexStore.shared.memberSymbols(
            of: .function(inExtension: false, isStatic: false), .function(inExtension: true, isStatic: false),
            for: rowName,
            node: SymbolicDemangler.demangleContext(for: row.contextDescriptorWrapper, in: library.context),
            in: library.machOFile
        )
        #expect(members.contains { $0.name.hasSuffix("$s7Drawing3BoxVAASLRzrlE3RowV5countSiyF") }, "\(members.map(\.name))")
    }

    /// The lines from the first one that begins with `header` to the brace that
    /// closes it.
    private static func declaration(beginningWith header: String, in interface: String) throws -> [String] {
        let lines = interface.split(separator: "\n").map(String.init)
        let headerIndex = try #require(lines.firstIndex { $0.hasPrefix(header) }, "no \(header) in:\n\(interface)")
        return Array(lines[headerIndex...].prefix { $0 != "}" })
    }

    @Test("The interface has the witnesses of a generic type and of a type from C, and what a constrained extension declares", arguments: Swift3Release.allCases)
    func interface(release: Swift3Release) async throws {
        let builder = try SwiftInterfaceBuilder(in: Self.library(release: release).machOFile)
        try await builder.prepare()
        let interface = try await builder.printRoot().string
        for (header, member) in [
            ("extension Drawing.Box: Swift.Hashable {", "func first("),
            ("extension CMTime: Swift.Hashable {", "func first("),
            ("extension CMTime: Swift.Sequence {", "func second("),
            // Not `where A: Swift.Equatable, A: Swift.Comparable`. A function
            // has its constraints itself, wherever the source has them.
            ("extension Drawing.Box where A: Swift.Comparable {", "var largest:"),
        ] {
            let declaration = try Self.declaration(beginningWith: header, in: interface)
            #expect(declaration.contains { $0.contains(member) }, "no \(member) in:\n\(declaration.joined(separator: "\n"))")
        }
    }
}
