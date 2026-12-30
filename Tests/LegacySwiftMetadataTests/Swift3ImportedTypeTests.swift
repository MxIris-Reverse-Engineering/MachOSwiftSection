import Demangling
import Foundation
@testable import LegacySwiftMetadata
import MachOBase
import MachOKit
import MachOSwiftSection
import SwiftDeclaration
@_spi(Internals) import SwiftInspection
import SwiftSectionFixtureSupport
@_spi(Internals) import SwiftSymbols
import Testing

private typealias Assembly = Swift3Assembly

/// The names of types imported from C, which Swift 4.0 mangled as they are in
/// Swift, and Swift 5 as they are in C.
@Suite
struct Swift3ImportedTypeTests {
    private static func currentName(of mangledName: String) -> String? {
        OldManglingNormalizer(mangling: Swift3Mangling(grammar: .swift4)).currentName(ofSymbol: "_" + mangledName).map { String($0.dropFirst()) }
    }

    private static func currentType(for mangledType: String, objectiveCClassNames: Set<String> = []) throws -> String {
        let importedTypeNames = Swift3ImportedTypeNames(objectiveCClassNames: objectiveCClassNames)
        return try Swift3Mangling(grammar: .swift4, importedTypeNames: importedTypeNames).currentMangledType(for: mangledType)
    }

    // MARK: - Symbols

    /// Of macOS 10.13.6 and 10.14.4, each the one of the same declaration.
    @Test("A symbol names a type from C as the system after Swift 4.2 does", arguments: [
        // Another name: classes, protocols, typedefs of pointers and strings,
        // an enum, and types that are members of a class in Swift.
        ("_T0So13DispatchGroupC0A0E4waityyF", "$sSo17OS_dispatch_groupC8DispatchE4waityyF"),
        ("_T0So22DispatchSourceProtocolP0A0E4dataSufg", "$sSo18OS_dispatch_sourceP8DispatchE4dataSuvg"),
        ("_T0So30DispatchSourceFileSystemObjectP0A0E6handles5Int32Vfg", "$sSo24OS_dispatch_source_vnodeP8DispatchE6handles5Int32Vvg"),
        ("_T0So9NSCopying_So14NSSecureCodingSo16NSObjectProtocolpML", "$sSo9NSCopying_So14NSSecureCodingSo8NSObjectpML"),
        ("_T0So4UnitCML", "$sSo6NSUnitCML"),
        ("_T0So7CGColorCN", "$sSo10CGColorRefaN"),
        ("_T012CoreGraphics13CGContextClipySo0C0CSgF", "$s12CoreGraphics13CGContextClipyySo0C3RefaSgF"),
        ("_T012CoreGraphics13kCGColorBlackSo8CFStringCfg", "$s12CoreGraphics13kCGColorBlackSo11CFStringRefavg"),
        ("_T02os16OS_LOG_TYPE_INFOSC9OSLogTypeVfg", "$s2os16OS_LOG_TYPE_INFOSo0A11_log_type_tavg"),
        ("_T0SC7DecimalVN", "$sSo9NSDecimalaN"),
        ("_T0SC14URLResourceKeyVN", "$sSo16NSURLResourceKeyaN"),
        ("_T010Foundation4DateV7compareSC16ComparisonResultOACF", "$s10Foundation4DateV7compareySo18NSComparisonResultVACF"),
        ("_T0So10NSCalendarC4UnitVN", "$sSo14NSCalendarUnitVN"),
        ("_T0So14NSNotificationC4NameVN", "$sSo18NSNotificationNameaN"),
        ("_T0So12NSURLRequestC18NetworkServiceTypeON", "$sSo30NSURLRequestNetworkServiceTypeVN"),
        ("_T0So25PropertyListSerializationC0aB6FormatON", "$sSo20NSPropertyListFormatVN"),
        // Another kind.
        ("_T0SC6CMTimeVN", "$sSo6CMTimeaN"),
        ("_T0SC13simd_float4x4VN", "$sSo13simd_float4x4aN"),
        ("_T08Dispatch0A3QoSV0B6SClassO8rawValueSC11qos_class_tVfg", "$s8Dispatch0A3QoSV0B6SClassO8rawValueSo11qos_class_tavg"),
        ("_T0SC22NSFastEnumerationStateVN", "$sSo22NSFastEnumerationStateaN"),
        // The struct made for an error enum, and the enum.
        ("_T0SC7CKErrorVN", "$sSC11CKErrorCodeLeVN"),
        ("_T0SC7CKErrorV4CodeON", "$sSo11CKErrorCodeVN"),
        ("_T0SC7AVErrorVN", "$sSC7AVErrorLeVN"),
        ("_T0SC7AVErrorV4CodeON", "$sSo7AVErrorVN"),
        // The same.
        ("_T0SC11CMTimeFlagsVN", "$sSo11CMTimeFlagsVN"),
        ("_T0So12NSURLRequestCML", "$sSo12NSURLRequestCML"),
    ] as [(String, String)])
    func symbolsOfSwift4(mangledName: String, expectedName: String) {
        #expect(Self.currentName(of: mangledName) == expectedName)
    }

    /// Of macOS 10.12.6, whose compiler wrote most names as they are in C, and
    /// had an enum where there is a struct for errors now.
    @Test("A symbol of Swift 3 has the kind C has of the type", arguments: [
        ("_TMVSC6CMTime", "$sSo6CMTimeaN"),
        ("_TMVSC22NSFastEnumerationState", "$sSo22NSFastEnumerationStateaN"),
        ("_TMCSo7CFError", "$sSo10CFErrorRefaN"),
        ("_TMOSC7AVError", "$sSo7AVErrorVN"),
        ("_TMOSC11CKErrorCode", "$sSo11CKErrorCodeVN"),
        ("_TMVSC6CGRect", "$sSo6CGRectVN"),
    ] as [(String, String)])
    func symbolsOfSwift3(mangledName: String, expectedName: String) {
        #expect(Self.currentName(of: mangledName) == expectedName)
    }

    // MARK: - Names nobody looked up

    @Test("A type that is not known keeps its name, and so does what it is a member of", arguments: [
        ("So8CKRecordC", "So8CKRecordC"),
        ("SC10PlainThingV", "So10PlainThingV"),
        ("SC10PlainStateO", "So10PlainStateV"),
        ("So7NSImageC7VersionV", "So7NSImageC7VersionV"),
        // The name of an enum among errors, which is no struct's.
        ("SC7CKErrorO", "So7CKErrorV"),
        // Not from C at all.
        ("7Drawing4UnitC", "7Drawing4UnitC"),
        ("7Drawing7DecimalV", "7Drawing7DecimalV"),
        ("So6NSViewC7DrawingE7DecimalV", "So6NSViewC7DrawingE7DecimalV"),
    ] as [(String, String)])
    func unknownNames(mangledType: String, expectedType: String) throws {
        #expect(try Self.currentType(for: mangledType) == expectedType)
    }

    @Test("A class has the prefix when the image has only the class with it", arguments: [
        ([], "So6GadgetC"),
        (["NSGadget"], "So8NSGadgetC"),
        (["Gadget"], "So6GadgetC"),
        (["Gadget", "NSGadget"], "So6GadgetC"),
    ] as [(Set<String>, String)])
    func prefixedClasses(objectiveCClassNames: Set<String>, expectedType: String) throws {
        #expect(try Self.currentType(for: "So6GadgetC", objectiveCClassNames: objectiveCClassNames) == expectedType)
    }

    @Test("An image that has a class of a known name means its own, and what is a member of that", arguments: [
        ("So4UnitC", ["Unit"], "So4UnitC"),
        ("So4UnitC", ["Unit", "NSUnit"], "So4UnitC"),
        ("So4UnitC", ["NSUnit"], "So6NSUnitC"),
        ("So4UnitC", [], "So6NSUnitC"),
        ("So6CGPathC", ["CGPath"], "So6CGPathC"),
        ("So11FileManagerC22ItemReplacementOptionsV", ["FileManager"], "So11FileManagerC22ItemReplacementOptionsV"),
    ] as [(String, Set<String>, String)])
    func classesOfTheImage(mangledType: String, objectiveCClassNames: Set<String>, expectedType: String) throws {
        #expect(try Self.currentType(for: mangledType, objectiveCClassNames: objectiveCClassNames) == expectedType)
    }

    // MARK: - Files

    @Test("Which classes an image has is read from what it binds, defines and lists")
    func classesOfFile() throws {
        let typeNames = ["Gadget", "Widget", "Unit", "Timer", "Bundle"]
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift3Library: "Swift3ImportedClassNames",
            release: .swift4,
            types: [Assembly.typeRecord(.descriptor("Point"))],
            records: [
                Assembly.type("Point", kind: .structure, mangledName: "7Drawing5PointV", layout: (typeNames.count, 2), fieldNames: typeNames),
                Assembly.type("Panel", kind: .class, mangledName: "7Drawing5PanelC"),
            ],
            names: [Swift4_2Assembly.string("Point_type", "7Drawing5PointV")]
                + typeNames.map { Swift4_2Assembly.string("\($0)_type", "So\($0.utf8.count)\($0)C") }
                + [Swift4_2Assembly.fieldNames("gadget", "widget", "unit", "timer", "bundle")],
            fields: [Assembly.fieldDescriptor("Point_fields", typeName: "Point_type", fields: typeNames.map { .init($0.lowercased(), typeName: "\($0)_type") })],
            data: [
                // Refers to `NSGadget`, and not to anything like `Widget`.
                Swift4_2Assembly.slot("Gadget_slot", target: "OBJC_CLASS_$_NSGadget"),
                Assembly.classObject("OBJC_CLASS_$_Unit", descriptor: nil, runtimeName: "Unit"),
                // Without a symbol to tell it by.
                Assembly.classObject("Timer_object", descriptor: nil, runtimeName: "Timer"),
                // A Swift class, which is called that at run time alone.
                Assembly.classObject("OBJC_CLASS_$_Bundle", descriptor: "Panel", superclass: "OBJC_CLASS_$_SwiftObject", runtimeName: "Bundle"),
            ],
            undefinedSymbols: ["OBJC_CLASS_$_NSGadget", "OBJC_CLASS_$_SwiftObject"]
        ).adding(Assembly.classList("Timer_object", "OBJC_CLASS_$_Bundle")))
        #expect(try library.fieldTypeSpellings(of: library.type(named: "Drawing.Point")) == ["So8NSGadgetC", "So6WidgetC", "So4UnitC", "So5TimerC", "So8NSBundleC"])
    }

    /// The module `Drawing` of Swift 4.0, with `CoreMedia` folded in:
    ///
    ///     struct Point { var manager: FileManager, context: CGContext, time: CMTime }
    ///     extension CMTime: Hashable { var seconds: Double { get } }
    @Test("A type from C has one name in fields, conformances and symbols, and its descriptor has that too")
    func importedTypesOfFile() throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift3Library: "Swift3ImportedTypesEverywhere",
            release: .swift4,
            types: [Assembly.typeRecord(.descriptor("Point"))],
            conformances: [Assembly.conformance(of: .nonuniqueMetadata("Time_metadata"))],
            records: [
                Assembly.type("Point", kind: .structure, mangledName: "7Drawing5PointV", layout: (3, 2), fieldNames: ["manager", "context", "time"]),
                Assembly.type("_T0SC6CMTimeVMn", kind: .structure, mangledName: "SC6CMTimeV"),
                Assembly.function("_T0SC6CMTimeV9CoreMediaE7secondsSdfg"),
            ],
            names: [
                Swift4_2Assembly.string("Point_type", "7Drawing5PointV"),
                Swift4_2Assembly.string("Manager_type", "So11FileManagerC"),
                Swift4_2Assembly.string("Context_type", "So9CGContextC"),
                Swift4_2Assembly.string("Time_type", "SC6CMTimeV"),
                Swift4_2Assembly.fieldNames("manager", "context", "time"),
            ],
            fields: [Assembly.fieldDescriptor("Point_fields", typeName: "Point_type", fields: [
                .init("manager", typeName: "Manager_type"),
                .init("context", typeName: "Context_type"),
                .init("time", typeName: "Time_type"),
            ])],
            data: [Assembly.valueMetadata("Time_metadata", kind: 1, descriptor: "_T0SC6CMTimeVMn")]
        ))
        #expect(library.source.skippedRecords.isEmpty)

        let point = try library.type(named: "Drawing.Point")
        #expect(try library.fields(of: point) == ["var manager: __C.NSFileManager", "var context: __C.CGContextRef", "var time: __C.CMTime"])
        #expect(try library.fieldTypeSpellings(of: point) == ["So13NSFileManagerC", "So12CGContextRefa", "So6CMTimea"])

        let time = try library.type(named: "__C.CMTime")
        #expect(library.symbolNames(at: time.contextDescriptorWrapper.contextDescriptor.offset) == ["_$sSo6CMTimeaMn"])
        let importInfo = try time.typeContextDescriptorWrapper.typeContextDescriptor.typeImportInfo(in: library.context)
        #expect(importInfo?.isCTypedef == true)
        #expect(importInfo?.abiName == nil)

        #expect(try library.conformances.map { try $0.typeName(in: library.context)?.name } == ["__C.CMTime"])

        // As the interface looks up the members of a type: by the node of its
        // descriptor.
        let timeNode = try SymbolicDemangler.demangleContext(for: time.contextDescriptorWrapper, in: library.context)
        #expect(timeNode.children.first?.kind == .typeAlias)
        let members = try SwiftSymbolIndexStore.shared.memberSymbols(
            of: .variable(inExtension: true, isStatic: false, isStorage: false),
            for: library.name(of: time, options: .interfaceTypeBuilderOnly),
            node: timeNode,
            in: library.machOFile
        )
        #expect(members.contains { $0.name.hasSuffix("$sSo6CMTimea9CoreMediaE7secondsSdvg") }, "\(members.map(\.name))")
    }

    /// Swift 5 has such a type in the module `__C` itself, whatever it is a
    /// member of in Swift, and says there what C calls it.
    @Test("The descriptor of a type from C has its name in Swift, and beside it what it is in C", arguments: [
        ("SC6CGSizeV", false, "CGSize", nil, false, nil, "So6CGSizeV"),
        ("SC7DecimalV", false, "Decimal", "NSDecimal", true, nil, "So9NSDecimala"),
        ("SC6CMTimeV", false, "CMTime", nil, true, nil, "So6CMTimea"),
        ("SC16ComparisonResultO", true, "ComparisonResult", "NSComparisonResult", false, nil, "So18NSComparisonResultV"),
        ("So10NSCalendarC10IdentifierV", false, "Identifier", "NSCalendarIdentifier", true, nil, "So20NSCalendarIdentifiera"),
        ("So8NSWindowC5DepthO", true, "Depth", "NSWindowDepth", false, nil, "So13NSWindowDepthV"),
        ("SC7CKErrorV", false, "CKError", "CKErrorCode", false, "e", "SC11CKErrorCodeLeV"),
        ("SC7CKErrorV4CodeO", true, "Code", "CKErrorCode", false, nil, "So11CKErrorCodeV"),
        ("SC7AVErrorV", false, "AVError", nil, false, "e", "SC7AVErrorLeV"),
        ("SC7AVErrorV4CodeO", true, "Code", "AVError", false, nil, "So7AVErrorV"),
    ] as [(String, Bool, String, String?, Bool, String?, String)])
    func descriptors(mangledType: String, isEnum: Bool, swiftName: String, abiName: String?, isCTypedef: Bool, relatedEntityName: String?, expectedType: String) throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift3Library: "Swift3ImportedDescriptor_\(mangledType)",
            release: .swift4,
            types: [Assembly.typeRecord(.descriptor("Imported"))],
            records: [Assembly.type("Imported", kind: isEnum ? .enumeration : .structure, mangledName: mangledType)]
        ))
        #expect(library.source.skippedRecords.isEmpty)
        try #require(library.types.count == 1)
        let type = library.types[0]
        #expect(try type.typeContextDescriptorWrapper.namedContextDescriptor.name(in: library.context) == swiftName)
        let descriptor = type.typeContextDescriptorWrapper.typeContextDescriptor
        let importInfo = try descriptor.typeImportInfo(in: library.context)
        #expect(importInfo?.abiName == abiName)
        #expect((importInfo?.isCTypedef ?? false) == isCTypedef)
        #expect(importInfo?.relatedEntityName == relatedEntityName)
        #expect(!type.contextDescriptorWrapper.contextDescriptor.layout.flags.isUnique)
        #expect(try library.parent(of: type).contextDescriptor.layout.flags.kind == .module)
        #expect(try mangleAsString(SymbolicDemangler.demangleContext(for: type.contextDescriptorWrapper, in: library.context)) == expectedType)
    }

    /// Swift 5 has a descriptor of the class where Swift 4.0 had none.
    @Test("A Core Foundation class that conforms to something has one descriptor, which is listed", arguments: Swift3Release.allCases)
    func coreFoundationClasses(release: Swift3Release) throws {
        let isSwift3 = release == .swift3
        let sequenceSymbol = isSwift3 ? "_TMps8Sequence" : "_T0s8SequenceMp"
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift3Library: "Swift3CoreFoundationClasses",
            release: release,
            conformances: [
                Assembly.conformance(of: .nonuniqueMetadata("Error_metadata")),
                Assembly.conformance(of: .nonuniqueMetadata("Error_metadata"), to: Swift4_2Assembly.reference(to: "Sequence_slot", flags: 1)),
                // Another library's, whose name in C is not known.
                Assembly.conformance(of: .nonuniqueMetadata("Gadget_metadata")),
            ],
            records: [".long 0"],
            data: [
                Assembly.foreignClassMetadata("Error_metadata", mangledName: isSwift3 ? "CSo7CFError" : "So7CFErrorC"),
                Assembly.foreignClassMetadata("Gadget_metadata", mangledName: isSwift3 ? "CSo6Gadget" : "So6GadgetC"),
                Swift4_2Assembly.slot("Sequence_slot", target: sequenceSymbol),
            ],
            undefinedSymbols: [sequenceSymbol]
        ))
        #expect(library.source.skippedRecords.isEmpty)
        #expect(try library.typeNames == ["__C.CFErrorRef", "__C.Gadget"])
        #expect(try library.conformanceDescriptions.map { $0.prefix { $0 != ":" } } == ["__C.CFErrorRef", "__C.CFErrorRef", "__C.Gadget"])

        guard case .class(let errorClass)? = library.types.first else {
            Issue.record("the first type is no class")
            return
        }
        #expect(errorClass.descriptor.numFields == 0)
        #expect(try library.superclassName(of: errorClass) == nil)
        let importInfo = try errorClass.descriptor.typeImportInfo(in: library.context)
        #expect(importInfo?.abiName == "CFErrorRef")
        #expect(importInfo?.isCTypedef == true)
        #expect(!library.source.unrecordedFacts.contains(.superclasses))
    }
}
