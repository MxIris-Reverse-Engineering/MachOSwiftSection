@testable import LegacySwiftMetadata
import MachOBase
import MachOKit
import SwiftSectionFixtureSupport
import Testing

private typealias Assembly = Swift3Assembly

/// How a symbol gets the name Swift 5 has for the same thing. The names here
/// are without the underscore a file has in front of every symbol.
@Suite
struct OldManglingNormalizerTests {
    private static func currentName(of mangledName: String) -> String? {
        // The name tells its grammar, whichever the image has.
        OldManglingNormalizer(mangling: Swift3Mangling(grammar: .swift4)).currentName(ofSymbol: "_" + mangledName).map { String($0.dropFirst()) }
    }

    @Test("A name of Swift 3 becomes the one of Swift 5", arguments: [
        // Functions: with labels, without parameters, without labels, and with
        // a variadic parameter.
        ("_TFV7Drawing5Point4movefT2bySi6scaledSb_T_", "$s7Drawing5PointV4move2by6scaledySi_SbtF"),
        ("_TFV7Drawing5Point4sizefT_Si", "$s7Drawing5PointV4sizeSiyF"),
        ("_TFV7Drawing5Point4movefSiT_", "$s7Drawing5PointV4moveyySiF"),
        ("_TFV7Drawing5Point3addftGSaSi__T_", "$s7Drawing5PointV3addyySid_tF"),
        ("_TFV7Drawing5PointCfT1xSi1ySi_S0_", "$s7Drawing5PointV1x1yACSi_SitcfC"),
        ("_TFV7Drawing5Pointg9subscriptFTSi2atSS_Sb", "$s7Drawing5PointV_2atSbSi_SStcig"),
        ("_TFV7Drawing5Points9subscriptFTSi2atSS_Sb", "$s7Drawing5PointV_2atSbSi_SStcis"),
        ("_TZFV7Drawing5Pointg4zeroS0_", "$s7Drawing5PointV4zeroACvgZ"),
        // A property that can be written.
        ("_TFV7Drawing5Pointg1xSi", "$s7Drawing5PointV1xSivg"),
        ("_TFV7Drawing5Points1xSi", "$s7Drawing5PointV1xSivs"),
        ("_TFV7Drawing5Pointm1xSi", "$s7Drawing5PointV1xSivm"),
        ("_TTWV7Drawing5Points9EquatableS_ZFS1_oi2eefTxx_Sb", "$s7Drawing5PointVSQAASQ2eeoiySbx_xtFZTW"),
        ("_TFV7Drawing5Point6mappedurfT2byFS0_x_x", "$s7Drawing5PointV6mapped2byxxACc_tlF"),
        ("_TFFV7Drawing5Point4movefT2bySi_T_U_FSiSi", "$s7Drawing5PointV4move2byySi_tFS2icfU_"),
        // Of macOS 10.12.6: an only parameter with a default value and no label
        // is in a tuple, which it is not in 10.13.6 and later.
        ("_TFCs17_stdlib_AtomicIntCfTSi_S_", "$ss17_stdlib_AtomicIntCyABSicfC"),
        ("_TFCs17_stdlib_AtomicIntcfTSi_S_", "$ss17_stdlib_AtomicIntCyABSicfc"),
        ("_TIFCs17_stdlib_AtomicIntcFTSi_S_A_", "$ss17_stdlib_AtomicIntCyABSicfcfA_"),
        ("_TFs12_unreachableFTSb_T_", "$ss12_unreachableyySbF"),
        ("_TIFs12_unreachableFTSb_T_A_", "$ss12_unreachableyySbFfA_"),
        // It still is with a label, when it is a tuple itself, and in the type
        // of a closure.
        ("_TFV7Drawing5Point4movefT2bySi_T_", "$s7Drawing5PointV4move2byySi_tF"),
        ("_TF7Drawing4drawFTTSiSi__T_", "$s7Drawing4drawyySi_Sit_tF"),
        ("_TF7Drawing4drawFFTSi_T_T_", "$s7Drawing4drawyyySi_tcF"),
        // A property that is a function has a list of labels too.
        ("_TFV7Drawing5Pointg7handlerFSiT_", "$s7Drawing5PointV7handleryySicvg"),
        // `AnyObject` was a protocol.
        ("_TFV7Drawing5Pointg6targetPs9AnyObject_", "$s7Drawing5PointV6targetyXlvg"),
        ("_TF7Drawing4drawuRxs9AnyObjectrFxT_", "$s7Drawing4drawyyxRlzClF"),
        // It was in the order of the protocols' modules, and comes first now.
        ("_TF7Drawing4drawuRxS_5Inkerxs9AnyObjectrFxT_", "$s7Drawing4drawyyxRlzCAA5InkerRzlF"),
        // Constraints: on a parameter, on two, on an associated type, and to a
        // class and to one type there.
        ("_TFs3maxuRxs10ComparablerFTxx_x", "$ss3maxyxx_xtSLRzlF"),
        ("_TFs10_setUpCastu0_Rxs8Hashable_S_rFGVs3Setx_GS0_q__", "$ss10_setUpCastyShyq_GShyxGSHRzSHR_r0_lF"),
        ("_TF7Drawing4drawuRxs8Sequencewx8Iterators8HashablerFxT_", "$s7Drawing4drawyyxSTRzSH8IteratorRpzlF"),
        ("_TF7Drawing5shadeuRxs8Sequencewx8Iterators9AnyObjectrFxT_", "$s7Drawing5shadeyyxSTRz8IteratorRmzClF"),
        ("_TF7Drawing5traceuRxs8Sequencewx8IteratorzGVs16IndexingIteratorGSaSi__rFxT_", "$s7Drawing5traceyyxSTRzs16IndexingIteratorVySaySiGG0D0RtzlF"),
        ("_TWvdvV7Drawing5Point1xSi", "$s7Drawing5PointV1xSivpWvd"),
        ("_TMnV7Drawing5Point", "$s7Drawing5PointVMn"),
    ] as [(String, String)])
    func namesOfSwift3(mangledName: String, expectedName: String) {
        #expect(Self.currentName(of: mangledName) == expectedName)
    }

    @Test("A name of Swift 4.0 becomes the one of Swift 5", arguments: [
        ("_T07Drawing5PointV4moveySi2by_Sb6scaledtF", "$s7Drawing5PointV4move2by6scaledySi_SbtF"),
        ("_T07Drawing5PointV4sizeSiyF", "$s7Drawing5PointV4sizeSiyF"),
        ("_T07Drawing5PointV3addySaySiGd_tF", "$s7Drawing5PointV3addyySid_tF"),
        ("_T07Drawing5PointVACSi1x_Si1ytcfC", "$s7Drawing5PointV1x1yACSi_SitcfC"),
        ("_T07Drawing5PointV9subscriptSbSi_SS2attcfg", "$s7Drawing5PointV_2atSbSi_SStcig"),
        ("_T07Drawing5PointV9subscriptSbSi_SS2attcfs", "$s7Drawing5PointV_2atSbSi_SStcis"),
        ("_T07Drawing6CanvasC9subscript33_0123456789ABCDEF0123456789ABCDEFLLSbSicfg", "$s7Drawing6CanvasCySbSic33_0123456789ABCDEF0123456789ABCDEFLlig"),
        ("_T07Drawing5PointV4zeroACfgZ", "$s7Drawing5PointV4zeroACvgZ"),
        ("_T07Drawing5PointV1xSifg", "$s7Drawing5PointV1xSivg"),
        ("_T07Drawing5PointV1xSifs", "$s7Drawing5PointV1xSivs"),
        ("_T07Drawing5PointVs9EquatableAAsADP2eeoiSbx_xtFZTW", "$s7Drawing5PointVSQAASQ2eeoiySbx_xtFZTW"),
        ("_T07Drawing5PointV6mappedxxACc2by_tlF", "$s7Drawing5PointV6mapped2byxxACc_tlF"),
        ("_T07Drawing5PointV4moveySi2by_tFS2icfU_", "$s7Drawing5PointV4move2byySi_tFS2icfU_"),
        ("_T07Drawing5PointV7handlerySicfg", "$s7Drawing5PointV7handleryySicvg"),
        ("_T07Drawing5PointV6targetyXlfg", "$s7Drawing5PointV6targetyXlvg"),
        ("_T07Drawing5PointV1xSifau", "$s7Drawing5PointV1xSivau"),
        ("_T07Drawing5PointVMn", "$s7Drawing5PointVMn"),
        // The importer's second module is gone.
        ("_T0SC10DispatchIOV8DispatchE1xSifg", "$sSo10DispatchIOV0A0E1xSivg"),
    ] as [(String, String)])
    func namesOfSwift4(mangledName: String, expectedName: String) {
        #expect(Self.currentName(of: mangledName) == expectedName)
    }

    /// Those of `Drawing` are made up, and the others in macOS 10.12.6 or
    /// 10.13.6. The first has the expected name in 10.14.3.
    @Test("A type that is unwrapped implicitly is optional, and the enum it was keeps its name with its members and conformances", arguments: [
        ("_T010Foundation12_NSSwiftDataC6_rangeSQys5RangeVySiGGvWvd", "$s10Foundation12_NSSwiftDataC6_rangeSnySiGSgvpWvd"),
        ("_T0SQys5RangeVySiGGML", "$sSnySiGSgML"),
        // A failable initializer, and types within another type.
        ("_TFV7Drawing5PointCfT1xSi_GSQS0__", "$s7Drawing5PointV1xACSgSi_tcfC"),
        ("_TFV7Drawing5Point4movefT2byGSQSi__GSaGSQSS__", "$s7Drawing5PointV4move2bySaySSSgGSiSg_tF"),
        // An `inout` parameter, which has no `Type` around it in a tree.
        ("_TF7Drawing4moveFRGSQSi_T_", "$s7Drawing4moveyySiSgzF"),
        ("_T07Drawing4moveySQySiGzF", "$s7Drawing4moveyySiSgzF"),
        // Members. What such a one returns is a type like any other.
        ("_TFSQg11descriptionSS", "$ss27ImplicitlyUnwrappedOptionalO11descriptionSSvg"),
        ("_T0SQ11descriptionSSfg", "$ss27ImplicitlyUnwrappedOptionalO11descriptionSSvg"),
        ("_T0SQMa", "$ss27ImplicitlyUnwrappedOptionalOMa"),
        ("_TFSQ3mapurfzFzxqd__GSQqd___", "$ss27ImplicitlyUnwrappedOptionalO3mapyqd__Sgqd__xKcKlF"),
        // Conformances.
        ("_TWPurGSQx_s23CustomStringConvertibles", "$ss27ImplicitlyUnwrappedOptionalOyxGs23CustomStringConvertiblesWP"),
        ("_T0SQyxGs23CustomStringConvertibleslWP", "$ss27ImplicitlyUnwrappedOptionalOyxGs23CustomStringConvertiblesWP"),
        ("_TTWurGSQx_s23CustomStringConvertiblesFS_g11descriptionSS", "$ss27ImplicitlyUnwrappedOptionalOyxGs23CustomStringConvertiblessADP11descriptionSSvgTW"),
        ("_T0SQyxGs23CustomStringConvertibleslsABP11descriptionSSfgTW", "$ss27ImplicitlyUnwrappedOptionalOyxGs23CustomStringConvertiblessADP11descriptionSSvgTW"),
    ] as [(String, String)])
    func implicitlyUnwrappedOptionals(mangledName: String, expectedName: String) {
        #expect(Self.currentName(of: mangledName) == expectedName)
    }

    /// `fm` is a macro today, `vW` a `didSet`, and a `v` alone nothing.
    @Test("An operator that is another today is not taken for that", arguments: [
        ("_T07Drawing5PointV1xSifm", "$s7Drawing5PointV1xSivm"),
        ("_T07Drawing5PointV9subscriptSbSi_SS2attcfm", "$s7Drawing5PointV_2atSbSi_SStcim"),
        ("_T07Drawing5PointVs11CustomPointAAsADP1xSifmTW", "$s7Drawing5PointVs06CustomB0AAsADP1xSivmTW"),
        ("_T07Drawing5PointV1xSifmytfU_", "$s7Drawing5PointV1xSivmytfU_"),
        ("_T07Drawing5PointV1xSivWvd", "$s7Drawing5PointV1xSivpWvd"),
        ("_T07Drawing5PointV5countSiv", "$s7Drawing5PointV5countSivp"),
        ("_T07Drawing5PointV5countSivZ", "$s7Drawing5PointV5countSivpZ"),
        ("_T07Drawing5PointV5countSivZfiSiycfU_", "$s7Drawing5PointV5countSivpZfiSiycfU_"),
        // Within an identifier it is none.
        ("_T07Drawing5PointV8configfgSifg", "$s7Drawing5PointV8configfgSivg"),
        ("_T07Drawing6halfmoV1xSifm", "$s7Drawing6halfmoV1xSivm"),
    ] as [(String, String)])
    func accessors(mangledName: String, expectedName: String) {
        #expect(Self.currentName(of: mangledName) == expectedName)
    }

    @Test("What has no spelling in Swift 5, or is no old name, is left alone", arguments: [
        "_T07Draw", "_TFV7Drawing5Point4move", "_T0", "_T",
        // A generic parameter in a way no demangler reads.
        "_TFFs15_arrayForceCastu0_rFGSax_GSaq__U_FGSrQ0__T_",
        // The offset of a requirement in a witness table, which is gone.
        "_TWoFC10Foundation15NSSimpleCStringCfT_S0_",
        // Part of the name is not read, which `$s` would read as something.
        "_TFVs8_Process12_unsafeArgcfT_Vs5Int32",
        // The Objective-C runtime's name, the same to this day.
        "_TtC7Drawing6Canvas",
        "$s7Drawing5PointVMn", "main", "",
        "_T07Drawing5PointV1x\u{1}Sifg", "_T07Drawing5Po\u{E9}ntVMn",
    ])
    func unchangedNames(mangledName: String) {
        #expect(Self.currentName(of: mangledName) == nil)
    }

    /// All of `libswiftCore`, `libswiftFoundation` and their like, in macOS
    /// 10.12.6, 10.13.6 and 10.14.4. The last name is the compiler's own.
    @Test("What one function is called in three systems becomes one name", arguments: [
        ("_TFSSCfVSS17UnicodeScalarViewSS", "_T0S3S17UnicodeScalarViewVcfC", "$sSSyS2S17UnicodeScalarViewVcfC"),
        ("_TFVs10_ArrayBodyCfT_S_", "_T0s10_ArrayBodyVABycfC", "$ss10_ArrayBodyVABycfC"),
        ("_TFVs21_ClosureBasedIteratorCfFT_GSqx_GS_x_", "_T0s21_ClosureBasedIteratorVAByxGxSgyccfC", "$ss21_ClosureBasedIteratorVyAByxGxSgyccfC"),
        ("_TFVs21_ClosureBasedSequenceCfFT_xGS_x_", "_T0s21_ClosureBasedSequenceVAByxGxyccfC", "$ss21_ClosureBasedSequenceVyAByxGxyccfC"),
        ("_TFVs15ContiguousArrayCfT19_uninitializedCountSi_GS_x_", "_T0s15ContiguousArrayVAByxGSi19_uninitializedCount_tcfC", "$ss15ContiguousArrayV19_uninitializedCountAByxGSi_tcfC"),
        ("_TFVs15ContiguousArrayCft12arrayLiteralGSax__GS_x_", "_T0s15ContiguousArrayVAByxGSayxG12arrayLiterald_tcfC", "$ss15ContiguousArrayV12arrayLiteralAByxGxd_tcfC"),
        ("_TFE9CoreAudioVSC11AudioBufferCurfTGSrx_16numberOfChannelsSi_S0_", "_T0SC11AudioBufferV04CoreA0EABSryxG_Si16numberOfChannelstclufC", "$sSo11AudioBufferV04CoreA0E_16numberOfChannelsABSryxG_SitclufC"),
        ("_TFSSCurfT10reflectingx_SS", "_T0S2Sx10reflecting_tclufC", "$sSS10reflectingSSx_tclufC"),
        ("_TFCs12_IteratorBoxcfxGS_x_", "_T0s12_IteratorBoxCAByxGxcfc", "$ss12_IteratorBoxCyAByxGxcfc"),
        ("_TIFVs10_ArrayBodycFT5countSi8capacitySi28elementTypeIsBridgedVerbatimSb_S_A1_", "_T0s10_ArrayBodyVABSi5count_Si8capacitySb28elementTypeIsBridgedVerbatimtcfcfA1_", "$ss10_ArrayBodyV5count8capacity28elementTypeIsBridgedVerbatimABSi_SiSbtcfcfA1_"),
        ("_TIFs15_uint64ToStringFTVs6UInt645radixVs5Int649uppercaseSb_SSA0_", "_T0s15_uint64ToStringSSs6UInt64V_s5Int64V5radixSb9uppercasetFfA0_", "$ss15_uint64ToString_5radix9uppercaseSSs6UInt64V_s5Int64VSbtFfA0_"),
        ("_TIFs15_uint64ToStringFTVs6UInt645radixVs5Int649uppercaseSb_SSA1_", "_T0s15_uint64ToStringSSs6UInt64V_s5Int64V5radixSb9uppercasetFfA1_", "$ss15_uint64ToString_5radix9uppercaseSSs6UInt64V_s5Int64VSbtFfA1_"),
        ("_TIFs4dumpurFTx4nameGSqSS_6indentSi8maxDepthSi8maxItemsSi_xA1_", "_T0s4dumpxx_SSSg4nameSi6indentSi8maxDepthSi0D5ItemstlFfA1_", "$ss4dump_4name6indent8maxDepth0D5Itemsxx_SSSgS3itlFfA1_"),
        ("_TIFs4dumpurFTx4nameGSqSS_6indentSi8maxDepthSi8maxItemsSi_xA3_", "_T0s4dumpxx_SSSg4nameSi6indentSi8maxDepthSi0D5ItemstlFfA3_", "$ss4dump_4name6indent8maxDepth0D5Itemsxx_SSSgS3itlFfA3_"),
        ("_TF6Darwin8sem_openFTGSPVs4Int8_Vs5Int32Vs6UInt16Vs6UInt32_GSqGSpS1___", "_T06Darwin8sem_openSpys5Int32VGSgSPys4Int8VG_ADs6UInt16Vs6UInt32VtF", "$s6Darwin8sem_openySpys5Int32VGSgSPys4Int8VG_ADs6UInt16Vs6UInt32VtF"),
        ("_TFVs14_BridgeStorage26isUniquelyReferencedNativefT_Sb", "_T0s14_BridgeStorageV26isUniquelyReferencedNativeSbyF", "$ss14_BridgeStorageV26isUniquelyReferencedNativeSbyF"),
        ("_TFs27_allocateUninitializedArrayurFBwTGSax_Bp_", "_T0s27_allocateUninitializedArraySayxG_BptBwlF", "$ss27_allocateUninitializedArrayySayxG_BptBwlF"),
        ("_TFs26_forceBridgeFromObjectiveCurFTPs9AnyObject_Mx_x", "_T0s26_forceBridgeFromObjectiveCxyXl_xmtlF", "$ss26_forceBridgeFromObjectiveCyxyXl_xmtlF"),
        ("_TFEsPs26RangeReplaceableCollection9removeAllfT15keepingCapacitySb_T_", "_T0s26RangeReplaceableCollectionPsE9removeAllySb15keepingCapacity_tF", "$sSmsE9removeAll15keepingCapacityySb_tF"),
        ("_TFVs10Dictionary9removeAllfT15keepingCapacitySb_T_", "_T0s10DictionaryV9removeAllySb15keepingCapacity_tF", "$sSD9removeAll15keepingCapacityySb_tF"),
        ("_TFE10FoundationCSo7NSCoder19decodeObjectOfClassuRxCSo8NSObjectxSo8NSCodingrfTMx6forKeySS_GSqx_", "_T0So7NSCoderC10FoundationE19decodeObjectOfClassxSgxm_SS6forKeytSo8NSObjectCRbzSo8NSCodingRzlF", "$sSo7NSCoderC10FoundationE19decodeObjectOfClass_6forKeyxSgxm_SStSo8NSObjectCRbzSo8NSCodingRzlF"),
        ("_TFVs12_ArrayBuffer4casturfT10toBufferOfMqd___GS_qd___", "_T0s12_ArrayBufferV4castAByqd__Gqd__m02toB2Of_tlF", "$ss12_ArrayBufferV4cast02toB2OfAByqd__Gqd__m_tlF"),
        ("_TFVs5Sliceg9subscriptFGVs5Rangewx5Index_GS_x_", "_T0s5SliceV9subscriptAByxGs5RangeVy5IndexQzGcfg", "$ss5SliceVyAByxGSny5IndexQzGcig"),
        ("_TFVs12_ArrayBufferg9subscriptFGVs5RangeSi_GVs12_SliceBufferx_", "_T0s12_ArrayBufferV9subscripts06_SliceB0VyxGs5RangeVySiGcfg", "$ss12_ArrayBufferVys06_SliceB0VyxGSnySiGcig"),
        ("_TF12CoreGraphicsg11CGFLOAT_MAXVS_7CGFloat", "_T012CoreGraphics11CGFLOAT_MAXAA7CGFloatVfg", "$s12CoreGraphics11CGFLOAT_MAXAA7CGFloatVvg"),
        ("_TFVs4Int8g12customMirrorVs6Mirror", "_T0s4Int8V12customMirrors0C0Vfg", "$ss4Int8V12customMirrors0C0Vvg"),
        ("_TTWSds13FloatingPointsFS_CfSix", "_T0Sds13FloatingPointssAAPxSicfCTW", "$sSdSFsSFyxSicfCTW"),
        ("_TTWVSS17UnicodeScalarViews26RangeReplaceableCollectionsFS0_CfT_x", "_T0SS17UnicodeScalarViewVs26RangeReplaceableCollectionssACPxycfCTW", "$sSS17UnicodeScalarViewVSmsSmxycfCTW"),
        ("_TTWSus21_ObjectiveCBridgeable10FoundationFS_19_bridgeToObjectiveCfT_wx15_ObjectiveCType", "_T0Sus21_ObjectiveCBridgeable10FoundationsAAP09_bridgeToA1C01_A5CTypeQzyFTW", "$sSus21_ObjectiveCBridgeable10FoundationsAAP09_bridgeToA1C01_A5CTypeQzyFTW"),
        ("_TTWVs18_CocoaArrayWrappers8SequencesFS0_12makeIteratorfT_wx8Iterator", "_T0s18_CocoaArrayWrapperVs8SequencessACP12makeIterator0F0QzyFTW", "$ss18_CocoaArrayWrapperVSTsST12makeIterator0E0QzyFTW"),
        ("_TTWVs4Int8s10StrideablesFS0_8advancedfT2bywx6Stride_x", "_T0s4Int8Vs10StrideablessACP8advancedx6StrideQz2by_tFTW", "$ss4Int8VSxsSx8advanced2byx6StrideQz_tFTW"),
        ("_TTWSus10StrideablesFS_8advancedfT2bywx6Stride_x", "_T0Sus10StrideablessAAP8advancedx6StrideQz2by_tFTW", "$sSuSxsSx8advanced2byx6StrideQz_tFTW"),
        ("_TTWVs18_CocoaArrayWrappers10CollectionsFS0_g9subscriptFGVs5Rangewx5Index_wx11SubSequence", "_T0s18_CocoaArrayWrapperVs10CollectionssACP9subscript11SubSequenceQzs5RangeVy5IndexQzGcfgTW", "$ss18_CocoaArrayWrapperVSlsSly11SubSequenceQzSny5IndexQzGcigTW"),
        ("_TTWVSS9UTF16Views10CollectionsFS0_g9subscriptFGVs5Rangewx5Index_wx11SubSequence", "_T0SS9UTF16ViewVs10CollectionssACP9subscript11SubSequenceQzs5RangeVy5IndexQzGcfgTW", "$sSS9UTF16ViewVSlsSly11SubSequenceQzSny5IndexQzGcigTW"),
        ("_TTWVs5Int64s17CustomReflectablesFS0_g12customMirrorVs6Mirror", "_T0s5Int64Vs17CustomReflectablessACP12customMirrors0E0VfgTW", "$ss5Int64Vs17CustomReflectablessACP12customMirrors0E0VvgTW"),
        ("_TTWVSS9UTF16Views17CustomReflectablesFS0_g12customMirrorVs6Mirror", "_T0SS9UTF16ViewVs17CustomReflectablessACP12customMirrors0F0VfgTW", "$sSS9UTF16ViewVs17CustomReflectablessACP12customMirrors0F0VvgTW"),
        ("_TTWSds10ComparablesZFS_oi2lefTxx_Sb", "_T0Sds10ComparablessAAP2leoiSbx_xtFZTW", "$sSdSLsSL2leoiySbx_xtFZTW"),
        ("_TTWVs4Int8s10ComparablesZFS0_oi2gefTxx_Sb", "_T0s4Int8Vs10ComparablessACP2geoiSbx_xtFZTW", "$ss4Int8VSLsSL2geoiySbx_xtFZTW"),
        ("_TTWV12CoreGraphics7CGFloats13FloatingPointS_ZFS1_g8infinityx", "_T012CoreGraphics7CGFloatVs13FloatingPointAAsADP8infinityxfgZTW", "$s12CoreGraphics7CGFloatVSFAASF8infinityxvgZTW"),
        ("_TTWSds13FloatingPointsZFS_g3nanx", "_T0Sds13FloatingPointssAAP3nanxfgZTW", "$sSdSFsSF3nanxvgZTW"),
        ("_TFVs10ArraySlices9subscriptFGVs5RangeSi_GS_x_", "_T0s10ArraySliceV9subscriptAByxGs5RangeVySiGcfs", "$ss10ArraySliceVyAByxGSnySiGcis"),
        ("_TFVs12_ArrayBuffers9subscriptFGVs5RangeSi_GVs12_SliceBufferx_", "_T0s12_ArrayBufferV9subscripts06_SliceB0VyxGs5RangeVySiGcfs", "$ss12_ArrayBufferVys06_SliceB0VyxGSnySiGcis"),
        ("_TFVs10_ArrayBodys5countSi", "_T0s10_ArrayBodyV5countSifs", "$ss10_ArrayBodyV5countSivs"),
        ("_TZFE10FoundationSu36_unconditionallyBridgeFromObjectiveCfGSqCSo8NSNumber_Su", "_T0Su10FoundationE36_unconditionallyBridgeFromObjectiveCSuSo8NSNumberCSgFZ", "$sSu10FoundationE36_unconditionallyBridgeFromObjectiveCySuSo8NSNumberCSgFZ"),
        ("_TZFVs6Mirror19_superclassIteratorurfTxOS_22AncestorRepresentation_FT_GSqS__", "_T0s6MirrorV19_superclassIteratorABSgycx_AB22AncestorRepresentationOtlFZ", "$ss6MirrorV19_superclassIteratoryABSgycx_AB22AncestorRepresentationOtlFZ"),
        ("_TZFE10FoundationVs3Set26_forceBridgeFromObjectiveCfTCSo5NSSet6resultRGSqGS0_x___T_", "_T0s3SetV10FoundationE26_forceBridgeFromObjectiveCySo5NSSetC_AByxGSgz6resulttFZ", "$sSh10FoundationE26_forceBridgeFromObjectiveC_6resultySo5NSSetC_ShyxGSgztFZ"),
        ("_TZFSdg3nanSd", "_T0Sd3nanSdfgZ", "$sSd3nanSdvgZ"),
        ("_TZvV6AppKit21_NSViewQuickLookState5viewsGVs3SetCSo6NSView_", "_T06AppKit21_NSViewQuickLookStateV5viewss3SetVySo0C0CGvZ", "$s6AppKit21_NSViewQuickLookStateV5viewsShySo0C0CGvpZ"),
        ("_TFsau20_playgroundPrintHookGSqFSST__", "_T0s20_playgroundPrintHookySScSgfau", "$ss20_playgroundPrintHookySScSgvau"),
        ("_Tvs38_fastEnumerationStorageMutationsTargetSu", "_T0s38_fastEnumerationStorageMutationsTargetSuv", "$ss38_fastEnumerationStorageMutationsTargetSuvp"),
    ] as [(String, String, String)])
    func functionsOfThreeSystems(swift3Name: String, swift4Name: String, swift5Name: String) {
        #expect(Self.currentName(of: swift3Name) == swift5Name)
        #expect(Self.currentName(of: swift4Name) == swift5Name)
    }
}

/// The names in a whole file.
@Suite
struct RenamedSymbolTests {
    private static let getter = "_T07Drawing5PointV1xSifg"
    private static let currentGetter = "_$s7Drawing5PointV1xSivg"

    private static func fixture(_ name: String, functions: [String]) -> LegacyMetadataFixture {
        LegacyMetadataFixture(
            swift3Library: name,
            release: .swift4,
            types: [Assembly.typeRecord(.descriptor("_T07Drawing5PointVMn"))],
            records: [Assembly.type("_T07Drawing5PointVMn", kind: .structure, mangledName: "7Drawing5PointV")] + functions
        )
    }

    @Test("Symbols and exports get the same names, at the addresses and indexes they had, and imports keep theirs")
    func symbolsAndExports() throws {
        let library = try UpgradedLibrary(Self.fixture("RenamedSymbols", functions: [
            Assembly.function(Self.getter, isExported: true),
            Assembly.function("_T07Drawing5PointV1xSifs"),
            Assembly.function("_T07Draw", isExported: true),
        ]))
        let newNames = [
            "_\(Self.getter)": Self.currentGetter,
            "__T07Drawing5PointV1xSifs": "_$s7Drawing5PointV1xSivs",
            "__T07Drawing5PointVMn": "_$s7Drawing5PointVMn",
        ]
        let originalSymbols = Array(library.originalFile.symbols)
        let symbols = Array(library.machOFile.symbols)
        #expect(symbols.map(\.name) == originalSymbols.map { newNames[$0.name] ?? $0.name })
        // `Hashable`, which is another library's.
        #expect(symbols.contains { $0.name == "__T0s8HashableMp" && $0.nlist.flags?.type == .undf })
        #expect(symbols.contains { $0.name == "__T07Draw" })
        #expect(try library.machOFile.symbolAddress(Self.currentGetter) == library.originalFile.symbolAddress("_" + Self.getter))

        let exportedNames = Set(library.machOFile.exportedSymbols.map(\.name))
        #expect(exportedNames == Set(library.originalFile.exportedSymbols.map { newNames[$0.name] ?? $0.name }))
        #expect(exportedNames.isSuperset(of: [Self.currentGetter, "__T07Draw"]))
        #expect(!exportedNames.contains("_$s7Drawing5PointV1xSivs"))
        #expect(library.source.skippedRecords.isEmpty)
    }

    @Test("Two names that become one stay two symbols, and one of them is exported")
    func twoSymbolsOfOneName() throws {
        // The demangler reads both ways of writing a getter.
        let otherGetter = "_T07Drawing5PointV1xSivg"
        let library = try UpgradedLibrary(Self.fixture("RenamedSymbolsOfOneName", functions: [
            Assembly.function(Self.getter, isExported: true),
            Assembly.function(otherGetter, isExported: true),
        ]))
        let addresses = try [Self.getter, otherGetter].map { try library.originalFile.symbolAddress("_" + $0) }
        #expect(library.machOFile.symbols.filter { $0.name == Self.currentGetter }.map(\.rawValue).sorted() == addresses.sorted())
        let exports = library.machOFile.exportedSymbols.filter { $0.name == Self.currentGetter }
        #expect(exports.count == 1)
        // This library is linked at zero, where an offset from the header is an
        // address.
        #expect(exports.allSatisfy { export in addresses.contains { Int($0) == export.offset } })
    }

    @Test("An entry for a debugger keeps its name")
    func debuggingEntry() throws {
        let machOFile = try Self.fixture("RenamedDebuggingEntry", functions: [
            Assembly.function(Self.getter),
            Assembly.function("_T07Drawing5PointV1xSifs"),
        ]).machOFile()
        let image = try LegacyImage(machOFile)
        let command = try #require(image.loadCommands.first { $0.command == LegacyImage.LoadCommand.symbolTable })
        let entriesOffset: UInt32 = try image.integer(atFileOffset: command.fileOffset + 8)
        let index = try #require(machOFile.symbols.map(\.name).firstIndex(of: "_" + Self.getter))
        // `N_FUN`.
        try image.setBytes([0x24], atFileOffset: Int(entriesOffset) + index * MemoryLayout<SymbolList.Entry>.stride + 4)

        var symbolTable = SymbolTableRewriter(image: image, skippedRecords: SkippedRecordList(imagePath: machOFile.imagePath))
        OldManglingNormalizer(mangling: Swift3Mangling(grammar: .swift4)).renameSymbols(in: &symbolTable)
        try symbolTable.write()
        let names = try image.makeMachOFile().symbols.map(\.name)
        #expect(names[index] == "_" + Self.getter)
        #expect(names.contains("_$s7Drawing5PointV1xSivs"))
    }

    /// All of them would come to 12 GB.
    @Test("Of names that lie within one another, no more are read than the strings are long", .timeLimit(.minutes(1)))
    func overlappingNames() {
        let prefix = Array("__T".utf8)
        let repetitionCount = 1 << 20
        let strings = [UInt8](repeatElement(prefix, count: repetitionCount).joined()) + [0]
        var entryBytes: [UInt8] = []
        for index in 0 ..< 4000 {
            withUnsafeBytes(of: UInt32(index * prefix.count).littleEndian) { entryBytes.append(contentsOf: $0) }
            // `N_SECT`, in the first section, at zero.
            entryBytes += [0x0E, 1, 0, 0] + [UInt8](repeating: 0, count: 8)
        }
        let symbolList = SymbolList(entryBytes: entryBytes, strings: strings)
        #expect(symbolList.entries.count == 4000)
        #expect(symbolList.definitionNames(withPrefix: prefix).count == 1)
    }

    /// The name of such a type has the whole function in it, and that of a
    /// getter in Swift 4.0 is one of those nobody reads any more.
    @Test("A type local to a function with labels, or to a getter, is named after it", arguments: Swift3Release.allCases)
    func localTypes(release: Swift3Release) throws {
        let isSwift3 = release == .swift3
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift3Library: "Swift3LocalTypes",
            release: release,
            types: ["Point", "Token", "Part"].map { Assembly.typeRecord(.descriptor($0)) },
            records: [
                Assembly.type("Point", kind: .structure, mangledName: isSwift3 ? "V7Drawing5Point" : "7Drawing5PointV"),
                Assembly.type("Token", kind: .structure, mangledName: isSwift3 ? "VFV7Drawing5Point4drawfT2atSi_T_L_5Token" : "7Drawing5PointV4drawySi2at_tF5TokenL_V"),
                Assembly.type("Part", kind: .structure, mangledName: isSwift3 ? "VFV7Drawing5Pointg5countSiL_4Part" : "7Drawing5PointV5countSifg4PartL_V"),
            ]
        ))
        #expect(library.source.skippedRecords.isEmpty)
        #expect(library.source.unrecordedFacts == .everySwift3File)
        #expect(try library.typeNames == [
            "Drawing.Point",
            "Token #1 in Drawing.Point.draw(at: Swift.Int) -> ()",
            "Part #1 in Drawing.Point.count.getter : Swift.Int",
        ])
    }

    @Test("What a record's type spells in another way today is written as Swift 5 does", arguments: [
        (.swift3, "Ps9AnyObject_", "yXl"),
        (.swift3, "GSaPs9AnyObject__", "SayyXlG"),
        (.swift3, "FtGSaSi__T_", "ySid_tc"),
        (.swift4, "ySaySiGd_tc", "ySid_tc"),
    ] as [(Swift3Mangling.Grammar, String, String)])
    func types(grammar: Swift3Mangling.Grammar, mangledType: String, expectedType: String) throws {
        #expect(try Swift3Mangling(grammar: grammar).currentMangledType(for: mangledType) == expectedType)
    }
}
