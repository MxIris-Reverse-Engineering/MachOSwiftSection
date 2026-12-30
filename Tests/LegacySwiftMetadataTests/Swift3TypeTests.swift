import Demangling
import Foundation
@testable import LegacySwiftMetadata
import MachOBase
import MachOKit
import MachOSwiftSection
@_spi(Internals) import SwiftInspection
import SwiftSectionFixtureSupport
import Testing

private typealias Assembly = Swift3Assembly
typealias Swift3Release = LegacyMetadataFixture.Swift3Release

extension UnrecordedSwiftFacts {
    /// What no file of Swift 3.0 to 4.0 says, whatever is in it: which methods
    /// override one, the method tables, what protocols ask for besides the
    /// protocols they refine, which conformances Swift 5 counts as retroactive,
    /// and which closures may escape. By their bits, as ``everySwift4_2File``.
    static let everySwift3File = Self(rawValue: 1 << 0 | 1 << 4 | 1 << 5 | 1 << 7 | 1 << 9 | 1 << 11)
}

extension Swift3Release {
    /// The one of two spellings this compiler has.
    fileprivate func spelling(_ swift3Spelling: String, _ swift4Spelling: String) -> String {
        switch self {
        case .swift3: swift3Spelling
        case .swift4: swift4Spelling
        }
    }
}

@Suite
struct Swift3TypeTests {
    private static let discriminator = "_0123456789ABCDEF0123456789ABCDEF"

    // MARK: - Names and parents

    @Test("Structs, enums and classes have their names, the types around them and their numbers of fields", arguments: Swift3Release.allCases)
    func types(release: Swift3Release) throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift3Library: "Swift3Types",
            release: release,
            // The inner type comes before the outer one.
            types: ["Axis", "Point", "Shape", "Canvas"].map { Assembly.typeRecord(.descriptor($0)) },
            records: [
                Assembly.type("Axis", kind: .structure, mangledName: release.spelling("VV7Drawing5Point4Axis", "7Drawing5PointV4AxisV"), genericParameters: .init(isInsideType: true)),
                Assembly.type("Point", kind: .structure, mangledName: release.spelling("V7Drawing5Point", "7Drawing5PointV"), layout: (2, 3), fieldNames: ["x", "y"]),
                Assembly.type("Shape", kind: .enumeration, mangledName: release.spelling("O7Drawing5Shape", "7Drawing5ShapeO"), layout: (1, 2), fieldNames: ["circle", "point", "none"]),
                Assembly.type("Canvas", kind: .class, mangledName: release.spelling("C7Drawing6Canvas", "7Drawing6CanvasC"), layout: (1, 12), fieldNames: ["origin"], genericParameters: .init(argumentOffset: 10)),
            ],
            data: [Assembly.classObject("Canvas_object", descriptor: "Canvas", superclass: "OBJC_CLASS_$_SwiftObject", runtimeName: "_TtC7Drawing6Canvas")],
            undefinedSymbols: ["OBJC_CLASS_$_SwiftObject"]
        ).adding(Assembly.classList("Canvas_object")))

        // In the order of the file.
        #expect(try library.typeNames == ["Drawing.Point.Axis", "Drawing.Point", "Drawing.Shape", "Drawing.Canvas"])
        #expect(library.source.skippedRecords.isEmpty)
        #expect(library.source.unrecordedFacts == [.everySwift3File, .fieldTypes])

        guard case .struct(let axis) = library.types[0], case .struct(let point) = library.types[1], case .enum(let shape) = library.types[2], case .class(let canvas) = library.types[3] else {
            Issue.record("not the kinds they were")
            return
        }
        #expect(try library.parent(of: library.types[0]).contextDescriptor.offset == point.descriptor.offset)
        #expect(axis.descriptor.numFields == 0)
        #expect(point.descriptor.numFields == 2)
        #expect(point.descriptor.fieldOffsetVector == 3)
        #expect(point.descriptor.layout.flags.isUnique)
        #expect(shape.descriptor.numberOfPayloadCases == 1)
        #expect(shape.descriptor.numberOfEmptyCases == 2)
        #expect(canvas.descriptor.numFields == 1)
        #expect(canvas.descriptor.fieldOffsetVectorOffset == 12)
        #expect(canvas.vTableDescriptorHeader == nil)
        #expect(try library.superclassName(of: canvas) == nil)
        // From the class object: 14 words, two of them in front.
        #expect(canvas.descriptor.metadataNegativeSizeInWordsOrResilientMetadataBounds == 2)
        #expect(canvas.descriptor.metadataPositiveSizeInWordsOrExtraClassFlags == 12)
        #expect(canvas.descriptor.numImmediateMembers == 2)

        let sectionNames = library.machOFile.sections64.map(\.sectionName)
        #expect(sectionNames.contains("__swift5_types"))
        #expect(!sectionNames.contains("__swift2_types"))
    }

    @Test("A type in an extension, a private one and a local one keep what they are declared in", arguments: Swift3Release.allCases)
    func typesInOtherContexts(release: Swift3Release) throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift3Library: "Swift3TypesInOtherContexts",
            release: release,
            types: ["Point", "Token", "Style", "Secret", "Part", "Local"].map { Assembly.typeRecord(.descriptor($0)) },
            records: [
                Assembly.type("Point", kind: .structure, mangledName: release.spelling("V7Drawing5Point", "7Drawing5PointV")),
                Assembly.type("Token", kind: .structure, mangledName: release.spelling("VE7DrawingSS5Token", "SS7DrawingE5TokenV")),
                Assembly.type("Style", kind: .enumeration, mangledName: release.spelling("OE7DrawingCSo6NSView5Style", "So6NSViewC7DrawingE5StyleO")),
                Assembly.type("Secret", kind: .structure, mangledName: release.spelling("VV7Drawing5PointP33\(Self.discriminator)6Secret", "7Drawing5PointV6Secret33\(Self.discriminator)LLV")),
                Assembly.type("Part", kind: .structure, mangledName: release.spelling("VVV7Drawing5PointP33\(Self.discriminator)6Secret4Part", "7Drawing5PointV6Secret33\(Self.discriminator)LLV4PartV")),
                Assembly.type("Local", kind: .structure, mangledName: release.spelling("VFV7Drawing5Point4drawFT_T_L_5Token", "7Drawing5PointV4drawyyF5TokenL_V")),
            ]
        ))
        #expect(library.source.skippedRecords.isEmpty)
        #expect(library.source.unrecordedFacts == .everySwift3File)
        #expect(try library.typeNames == [
            "Drawing.Point",
            "(extension in Drawing):Swift.String.Token",
            "(extension in Drawing):__C.NSView.Style",
            "Drawing.Point.(Secret in \(Self.discriminator))",
            "Drawing.Point.(Secret in \(Self.discriminator)).Part",
            "Token #1 in Drawing.Point.draw() -> ()",
        ])
        // Not one the importer made: only what it extends is.
        #expect(library.types[2].contextDescriptorWrapper.contextDescriptor.layout.flags.isUnique)

        let pointOffset = library.types[0].contextDescriptorWrapper.contextDescriptor.offset
        let privateContext = try #require(try library.parent(of: library.types[3]).anonymousContextDescriptor)
        #expect(try privateContext.parent(in: library.context)?.resolved?.contextDescriptor.offset == pointOffset)
        let localContext = try #require(try library.parent(of: library.types[5]).anonymousContextDescriptor)
        let functionContext = try #require(try localContext.parent(in: library.context)?.resolved?.anonymousContextDescriptor)
        #expect(try functionContext.parent(in: library.context)?.resolved?.contextDescriptor.offset == pointOffset)
    }

    @Test("A type imported from C is what it is in C, one inside an Objective-C class too")
    func importedTypes() throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift3Library: "Swift3ImportedTypes",
            release: .swift4,
            types: ["Size", "Failure", "Code", "Status", "Name", "Version"].map { Assembly.typeRecord(.descriptor($0)) },
            records: [
                Assembly.type("Size", kind: .structure, mangledName: "SC6CGSizeV"),
                Assembly.type("Failure", kind: .structure, mangledName: "SC7CKErrorV"),
                Assembly.type("Code", kind: .enumeration, mangledName: "SC7CKErrorV4CodeO", genericParameters: .init(isInsideType: true)),
                Assembly.type("Status", kind: .enumeration, mangledName: "SC16ComparisonResultO"),
                Assembly.type("Name", kind: .structure, mangledName: "So7NSImageC4NameV", genericParameters: .init(isInsideType: true)),
                // What this is in C is not known.
                Assembly.type("Version", kind: .structure, mangledName: "So7NSImageC7VersionV", genericParameters: .init(isInsideType: true)),
            ]
        ))
        #expect(library.source.skippedRecords.isEmpty)
        #expect(try library.typeNames == [
            "__C.CGSize", "__C_Synthesized.related decl 'e' for CKErrorCode", "__C.CKErrorCode", "__C.NSComparisonResult", "__C.NSImageName",
            "(extension in __C):__C.NSImage.Version",
        ])
        for type in library.types {
            let descriptor = type.typeContextDescriptorWrapper.typeContextDescriptor
            #expect(try descriptor.isCImportedContextDescriptor(in: library.context))
            #expect(!type.contextDescriptorWrapper.contextDescriptor.layout.flags.isUnique)
        }
        // An enum of C is mangled as a struct, as Swift 5 does.
        let manglings = try library.types.map { try mangleAsString(SymbolicDemangler.demangleContext(for: $0.contextDescriptorWrapper, in: library.context)) }
        #expect(manglings.prefix(5) == ["So6CGSizeV", "SC11CKErrorCodeLeV", "So11CKErrorCodeV", "So18NSComparisonResultV", "So11NSImageNamea"])
    }

    @Test("The Objective-C enums of Swift 3 are imported from C as well")
    func importedTypesOfSwift3() throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift3Library: "Swift3ImportedEnum",
            release: .swift3,
            types: [Assembly.typeRecord(.descriptor("Status"))],
            records: [Assembly.type("Status", kind: .enumeration, mangledName: "OSC16ComparisonResult")]
        ))
        #expect(try library.typeNames == ["__C.NSComparisonResult"])
        #expect(!library.types[0].contextDescriptorWrapper.contextDescriptor.layout.flags.isUnique)
    }

    /// The letter became `Equatable`'s in Swift 4.2.
    @Test("The implicitly unwrapped optional is not taken for a protocol", arguments: Swift3Release.allCases)
    func implicitlyUnwrappedOptional(release: Swift3Release) throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift3Library: "Swift3ImplicitlyUnwrappedOptional",
            release: release,
            types: ["Implicit", "Plain"].map { Assembly.typeRecord(.descriptor($0)) },
            records: [
                Assembly.type("Implicit", kind: .enumeration, mangledName: "SQ", layout: (1, 1), genericParameters: .init(parameterCount: 1)),
                Assembly.type("Plain", kind: .optional, mangledName: "Sq", layout: (1, 1), genericParameters: .init(parameterCount: 1)),
            ]
        ))
        #expect(library.source.skippedRecords.isEmpty)
        #expect(try library.typeNames == ["Swift.ImplicitlyUnwrappedOptional", "Swift.Optional"])
    }

    // MARK: - Generic types

    @Test("A type in a generic one counts the parameters of that as well", arguments: Swift3Release.allCases)
    func genericTypes(release: Swift3Release) throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift3Library: "Swift3GenericTypes",
            release: release,
            types: ["Box", "Keys", "Slice"].map { Assembly.typeRecord(.descriptor($0)) },
            records: [
                Assembly.type("Box", kind: .structure, mangledName: release.spelling("V7Drawing3Box", "7Drawing3BoxV"), genericParameters: .init(parameterCount: 2, argumentCount: 3, argumentOffset: 2, pattern: "Box_pattern")),
                // Declares none of its own.
                Assembly.type("Keys", kind: .enumeration, mangledName: release.spelling("OV7Drawing3Box4Keys", "7Drawing3BoxV4KeysO"), genericParameters: .init(isInsideType: true, isInsideGenericType: true)),
                Assembly.type("Slice", kind: .structure, mangledName: release.spelling("VOV7Drawing3Box4Keys5Slice", "7Drawing3BoxV4KeysO5SliceV"), genericParameters: .init(parameterCount: 1, isInsideType: true, isInsideGenericType: true)),
            ],
            data: [Assembly.genericPattern("Box_pattern", addressPoint: 8, metadata: Assembly.valueMetadata("Box_metadata", kind: 1, descriptor: "Box"))]
        ))
        #expect(library.source.skippedRecords.isEmpty)
        #expect(library.source.unrecordedFacts == [.everySwift3File, .genericRequirements])

        let genericContexts = try library.types.map { try library.genericContext(of: $0) }
        #expect(genericContexts.map(\.parameters.count) == [2, 2, 3])
        #expect(genericContexts.map(\.header.numKeyArguments) == [3, 3, 4])
        #expect(genericContexts.allSatisfy { $0.requirements.isEmpty })
        #expect(try library.types.map { try GenericParameterDepthLayout.make(for: $0.contextDescriptorWrapper, in: library.context)?.parameterCountsByDepth } == [[2], [2], [2, 1]])
        // The pattern's metadata leads to the new record too.
        #expect(try library.descriptorOffset(inValueMetadata: "_Box_metadata") == library.types[0].contextDescriptorWrapper.contextDescriptor.offset)
    }

    @Test("A type in an extension of a generic one has the parameters of each at their depths", arguments: Swift3Release.allCases)
    func extensionOfGenericType(release: Swift3Release) throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift3Library: "Swift3ExtensionOfGenericType",
            release: release,
            types: ["Box", "Slot", "Cursor"].map { Assembly.typeRecord(.descriptor($0)) },
            records: [
                Assembly.type("Box", kind: .structure, mangledName: release.spelling("V7Drawing3Box", "7Drawing3BoxV"), genericParameters: .init(parameterCount: 2, argumentCount: 3)),
                Assembly.type("Slot", kind: .structure, mangledName: release.spelling("VV7Drawing3Box4Slot", "7Drawing3BoxV4SlotV"), genericParameters: .init(parameterCount: 1, isInsideType: true, isInsideGenericType: true)),
                Assembly.type("Cursor", kind: .structure, mangledName: release.spelling("VE5OtherVV7Drawing3Box4Slot6Cursor", "7Drawing3BoxV4SlotV5OtherE6CursorV"), genericParameters: .init(parameterCount: 1, isInsideType: true, isInsideGenericType: true)),
            ]
        ))
        #expect(library.source.skippedRecords.isEmpty)
        let cursor = library.types[2]
        #expect(try library.name(of: cursor, options: .interfaceTypeBuilderOnly) == "Drawing.Box.Slot.Cursor")
        let genericContext = try library.genericContext(of: cursor)
        #expect(genericContext.parameters.count == 4)
        #expect(genericContext.header.numKeyArguments == 5)
        #expect(try GenericParameterDepthLayout.make(for: cursor.contextDescriptorWrapper, in: library.context)?.parameterCountsByDepth == [2, 1, 1])
    }

    @Test("A type in an extension of another image's generic type is left out: its parameters cannot be counted")
    func extensionOfForeignGenericType() throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift3Library: "Swift3ExtensionOfForeignGenericType",
            release: .swift4,
            types: ["Cursor", "Point"].map { Assembly.typeRecord(.descriptor($0)) },
            records: [
                Assembly.type("Cursor", kind: .structure, mangledName: "Sa7DrawingE6CursorV", genericParameters: .init(isInsideType: true, isInsideGenericType: true)),
                Assembly.type("Point", kind: .structure, mangledName: "7Drawing5PointV"),
            ]
        ))
        #expect(try library.typeNames == ["Drawing.Point"])
        #expect(try library.skippedAddresses(of: "__swift2_types") == [library.originalFile.symbolAddress("_Cursor")])
    }

    /// An extension is the one thing that can be in more types than anything
    /// follows: what it extends is no context of what it has in it.
    @Test("A type in an extension of one inside 5,000 others costs itself alone", .timeLimit(.minutes(1)))
    func extensionOfDeeplyNestedType() throws {
        let extendedType = "7Drawing" + String(repeating: "1AV", count: 5000)
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift3Library: "Swift3ExtensionOfDeeplyNestedType",
            release: .swift4,
            types: ["Token", "Point"].map { Assembly.typeRecord(.descriptor($0)) },
            records: [
                Assembly.type("Token", kind: .structure, mangledName: "\(extendedType)5OtherE5TokenV"),
                Assembly.type("Point", kind: .structure, mangledName: "7Drawing5PointV"),
            ]
        ))
        #expect(try library.typeNames == ["Drawing.Point"])
        #expect(try library.skippedAddresses(of: "__swift2_types") == [library.originalFile.symbolAddress("_Token")])
        #expect(library.source.skippedRecords.first?.reason.contains("more types than a reader follows") == true)
    }

    // MARK: - Finding the types

    /// None of the descriptors has a symbol naming it as one.
    @Test("Types are found through conformances and class objects as well", arguments: Swift3Release.allCases)
    func findingTypes(release: Swift3Release) throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift3Library: "Swift3FindingTypes",
            release: release,
            types: [Assembly.typeRecord(.metadata("Listed_metadata"))],
            conformances: [
                Assembly.conformance(of: .descriptor("Generic")),
                Assembly.conformance(of: .metadata("Plain_metadata")),
                Assembly.conformance(of: .metadata(inSlot: "Slot_metadata_slot")),
                Assembly.conformance(of: .nonuniqueMetadata("Imported_metadata")),
                Assembly.conformance(of: .classObject("Class_object")),
            ],
            records: [
                Assembly.type("Listed", kind: .enumeration, mangledName: release.spelling("O7Drawing6Listed", "7Drawing6ListedO")),
                Assembly.type("Generic", kind: .structure, mangledName: release.spelling("V7Drawing7Generic", "7Drawing7GenericV"), genericParameters: .init(parameterCount: 1)),
                Assembly.type("Plain", kind: .structure, mangledName: release.spelling("V7Drawing5Plain", "7Drawing5PlainV")),
                Assembly.type("Slot", kind: .structure, mangledName: release.spelling("V7Drawing4Slot", "7Drawing4SlotV")),
                Assembly.type("Imported", kind: .structure, mangledName: release.spelling("VSC6CGSize", "SC6CGSizeV")),
                Assembly.type("Class", kind: .class, mangledName: release.spelling("C7Drawing5Class", "7Drawing5ClassC")),
                Assembly.type("Unlisted", kind: .class, mangledName: release.spelling("C7Drawing8Unlisted", "7Drawing8UnlistedC")),
            ],
            data: [
                Assembly.valueMetadata("Listed_metadata", kind: 2, descriptor: "Listed"),
                Assembly.valueMetadata("Plain_metadata", kind: 1, descriptor: "Plain"),
                Assembly.valueMetadata("Slot_metadata", kind: 1, descriptor: "Slot"),
                Swift4_2Assembly.slot("Slot_metadata_slot", target: "Slot_metadata"),
                Assembly.valueMetadata("Imported_metadata", kind: 1, descriptor: "Imported"),
                Assembly.classObject("Class_object", descriptor: "Class", superclass: "OBJC_CLASS_$_SwiftObject", runtimeName: "_TtC7Drawing5Class"),
                Assembly.classObject("Unlisted_object", descriptor: "Unlisted", superclass: "OBJC_CLASS_$_SwiftObject", runtimeName: "_TtC7Drawing8Unlisted"),
            ],
            undefinedSymbols: ["OBJC_CLASS_$_SwiftObject"]
        ).adding(Assembly.classList("Unlisted_object")))
        #expect(library.source.skippedRecords.isEmpty)
        #expect(try library.typeNames == [
            "Drawing.Listed", "Drawing.Generic", "Drawing.Plain", "Drawing.Slot", "__C.CGSize", "Drawing.Class", "Drawing.Unlisted",
        ])
        #expect(!library.source.unrecordedFacts.contains(.superclasses))

        // Metadata has the address of the new descriptor where it had the
        // distance to the old one.
        #expect(try library.descriptorOffset(inValueMetadata: "_Plain_metadata") == library.types[2].contextDescriptorWrapper.contextDescriptor.offset)
        let classObject: ClassMetadataObjCInterop = try library.machOFile.readWrapperElement(offset: library.offset(ofSymbol: "_Class_object"))
        #expect(try classObject.descriptor.resolve(in: library.context)?.offset == library.class(named: "Drawing.Class").descriptor.offset)
    }

    @Test("A type nothing else leads to is found by its symbol, which goes to the new record, and an image without a type list gets one", arguments: Swift3Release.allCases)
    func symbols(release: Swift3Release) throws {
        let symbolName = release.spelling("_TMnV7Drawing5Point", "_T07Drawing5PointVMn")
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift3Library: "Swift3Symbols",
            release: release,
            records: [Assembly.type(symbolName, kind: .structure, mangledName: release.spelling("V7Drawing5Point", "7Drawing5PointV"))]
        ))
        #expect(try library.typeNames == ["Drawing.Point"])
        #expect(library.source.skippedRecords.isEmpty)
        #expect(library.symbolNames(at: library.types[0].contextDescriptorWrapper.contextDescriptor.offset) == ["_$s7Drawing5PointVMn"])
    }

    @Test("A type found in every way is listed once")
    func typeFoundInEveryWay() throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift3Library: "Swift3TypeFoundInEveryWay",
            release: .swift4,
            types: [Assembly.typeRecord(.descriptor("_T07Drawing6CanvasCMn")), Assembly.typeRecord(.classObject("Canvas_object"))],
            conformances: [Assembly.conformance(of: .classObject("Canvas_object")), Assembly.conformance(of: .descriptor("_T07Drawing6CanvasCMn"))],
            records: [Assembly.type("_T07Drawing6CanvasCMn", kind: .class, mangledName: "7Drawing6CanvasC")],
            data: [Assembly.classObject("Canvas_object", descriptor: "_T07Drawing6CanvasCMn", superclass: "OBJC_CLASS_$_SwiftObject", runtimeName: "_TtC7Drawing6Canvas")],
            undefinedSymbols: ["OBJC_CLASS_$_SwiftObject"]
        ).adding(Assembly.classList("Canvas_object")))
        #expect(try library.typeNames == ["Drawing.Canvas"])
        #expect(library.source.skippedRecords.isEmpty)
    }

    @Test("What a conformance refers to that is no type of the image is passed over, but for a Core Foundation class")
    func conformancesOfOtherTypes() throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift3Library: "Swift3ConformancesOfOtherTypes",
            release: .swift4,
            conformances: [
                // A Core Foundation class: its metadata has no descriptor, and
                // every image has one of it in Swift 5.
                Assembly.conformance(of: .nonuniqueMetadata("Color_metadata")),
                Assembly.conformance(of: .classObject("View_object")),
                Assembly.conformance(of: .classObject(inSlot: "NSObject_slot")),
                Assembly.conformance(of: .metadata(inSlot: "Int_slot")),
                Assembly.conformance(of: .descriptor(inSlot: "Array_slot")),
                Assembly.conformance(of: .descriptor("Point")),
            ],
            records: [Assembly.type("Point", kind: .structure, mangledName: "7Drawing5PointV")],
            data: [
                Assembly.foreignClassMetadata("Color_metadata", mangledName: "So7CGColorC"),
                Assembly.classObject("View_object", descriptor: nil, runtimeName: "NSView"),
                Swift4_2Assembly.slot("NSObject_slot", target: "OBJC_CLASS_$_NSObject"),
                Swift4_2Assembly.slot("Int_slot", target: "_T0SiN"),
                Swift4_2Assembly.slot("Array_slot", target: "_T0SaMn"),
            ],
            undefinedSymbols: ["_T0SiN", "_T0SaMn"],
            linkerArguments: ["-lobjc"]
        ).adding(Assembly.classList("View_object")))
        #expect(try library.typeNames == ["Drawing.Point", "__C.CGColorRef"])
        #expect(library.source.skippedRecords.isEmpty)
    }

    // MARK: - Superclasses

    private static func superclassFixture(release: Swift3Release) -> LegacyMetadataFixture {
        let classNames = ["Base", "Derived", "Foreign", "Native", "Document", "Hidden", "Unknown", "Adopted", "Store"]
        return LegacyMetadataFixture(
            swift3Library: "Swift3Superclasses",
            release: release,
            types: classNames.map { Assembly.typeRecord(.descriptor($0)) },
            records: classNames.map { className in
                Assembly.type(className, kind: .class, mangledName: release.spelling("C7Drawing\(className.count)\(className)", "7Drawing\(className.count)\(className)C"))
            },
            names: release == .swift3 ? [] : [
                Swift4_2Assembly.string("Adopted_type", "7Drawing7AdoptedC"),
                Swift4_2Assembly.string("Adopted_superclass", "5Other3KitC"),
                Swift4_2Assembly.string("Document_type", "7Drawing8DocumentC"),
                Swift4_2Assembly.string("Document_superclass", "So11FileManagerC"),
                Swift4_2Assembly.string("Store_type", "7Drawing5StoreC"),
                Swift4_2Assembly.string("Store_superclass", "7Drawing4BaseCySiG"),
            ],
            // As in the system's libraries, the one of Swift 3 has nothing for
            // reflection. For one that has, see `Swift3ReflectionTests`.
            fields: release == .swift3 ? [] : [
                Swift4_2Assembly.fieldDescriptor("Adopted_fields", typeName: "Adopted_type", superclassName: "Adopted_superclass", kind: 1),
                Swift4_2Assembly.fieldDescriptor("Document_fields", typeName: "Document_type", superclassName: "Document_superclass", kind: 7),
                Swift4_2Assembly.fieldDescriptor("Store_fields", typeName: "Store_type", superclassName: "Store_superclass", kind: 1),
            ],
            data: [
                Assembly.classObject("Base_object", descriptor: "Base", superclass: "OBJC_CLASS_$_SwiftObject", runtimeName: "_TtC7Drawing4Base"),
                Assembly.classObject("Derived_object", descriptor: "Derived", superclass: "Base_object", runtimeName: "_TtC7Drawing7Derived"),
                Assembly.classObject("Foreign_object", descriptor: "Foreign", superclass: release.spelling("_TMC5Other4Base", "_T05Other4BaseCN"), runtimeName: "_TtC7Drawing7Foreign"),
                Assembly.classObject("Native_object", descriptor: "Native", superclass: "OBJC_CLASS_$__TtC5Other4Base", runtimeName: "_TtC7Drawing6Native"),
                Assembly.classObject("Document_object", descriptor: "Document", superclass: "OBJC_CLASS_$_NSFileManager", runtimeName: "_TtC7Drawing8Document"),
                Assembly.classObject("Hidden_object", descriptor: "Hidden", superclass: "Plain_object", runtimeName: "_TtC7Drawing6Hidden"),
                Assembly.classObject("Plain_object", descriptor: nil, runtimeName: "CKStore"),
                // The runtime is to fill it in.
                Assembly.classObject("Unknown_object", descriptor: "Unknown", runtimeName: "_TtC7Drawing7Unknown"),
                Assembly.classObject("Adopted_object", descriptor: "Adopted", superclass: "OBJC_CLASS_$_OtherKit", runtimeName: "_TtC7Drawing7Adopted"),
            ],
            undefinedSymbols: [
                "OBJC_CLASS_$_SwiftObject", release.spelling("_TMC5Other4Base", "_T05Other4BaseCN"), "OBJC_CLASS_$__TtC5Other4Base",
                "OBJC_CLASS_$_NSFileManager", "OBJC_CLASS_$_OtherKit",
            ]
        ).adding(Assembly.classList(
            "Base_object", "Derived_object", "Foreign_object", "Native_object", "Document_object", "Hidden_object", "Plain_object", "Unknown_object", "Adopted_object"
        ))
    }

    @Test("A class has the superclass of its class object or its field descriptor", arguments: [
        ("Base", nil),
        ("Derived", "Drawing.Base"),
        ("Foreign", "Other.Base"),
        ("Native", "Other.Base"),
        // The class object has the name Swift 5 goes by.
        ("Document", "__C.NSFileManager"),
        ("Hidden", "__C.CKStore"),
        ("Unknown", nil),
        // A Swift class with an Objective-C name of its own.
        ("Adopted", "Other.Kit"),
        // There is no class object, and the generic argument is only here.
        ("Store", "Drawing.Base<Swift.Int>"),
    ] as [(String, String?)])
    func superclasses(className: String, superclassName: String?) throws {
        let library = try UpgradedLibrary(Self.superclassFixture(release: .swift4))
        #expect(library.source.skippedRecords.isEmpty)
        #expect(try library.superclassName(of: library.class(named: "Drawing.\(className)")) == superclassName)
        // `Unknown` is not known to have none.
        #expect(library.source.unrecordedFacts.contains(.superclasses))
    }

    @Test("A superclass whose name repeats itself and has no class in it costs the class its superclass", .timeLimit(.minutes(1)))
    func selfRepeatingSuperclass() throws {
        let superclassSymbol = "_T0\(SelfRepeatingTypeName.text(keyAndValue: "S2i"))N"
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift3Library: "Swift3SelfRepeatingSuperclass",
            release: .swift4,
            types: [Assembly.typeRecord(.descriptor("Canvas"))],
            records: [Assembly.type("Canvas", kind: .class, mangledName: "7Drawing6CanvasC")],
            data: [Assembly.classObject("Canvas_object", descriptor: "Canvas", superclass: superclassSymbol, runtimeName: "_TtC7Drawing6Canvas")],
            undefinedSymbols: [superclassSymbol]
        ).adding(Assembly.classList("Canvas_object")))
        #expect(try library.superclassName(of: library.class(named: "Drawing.Canvas")) == nil)
        #expect(library.source.unrecordedFacts.contains(.superclasses))
        #expect(try library.skippedAddresses(of: "__swift2_types") == [library.originalFile.symbolAddress("_Canvas")])
    }

    @Test("The superclasses of Swift 3 classes are in their class objects", arguments: [
        ("Derived", "Drawing.Base"),
        ("Foreign", "Other.Base"),
        ("Native", "Other.Base"),
        ("Document", "__C.NSFileManager"),
        ("Store", nil),
    ] as [(String, String?)])
    func superclassesOfSwift3(className: String, superclassName: String?) throws {
        let library = try UpgradedLibrary(Self.superclassFixture(release: .swift3))
        #expect(library.source.skippedRecords.isEmpty)
        #expect(try library.superclassName(of: library.class(named: "Drawing.\(className)")) == superclassName)
    }

    // MARK: - Damaged records

    @Test("A type whose name cannot be read costs that type and what is inside it")
    func damagedNames() throws {
        let deepName = String(repeating: "V", count: 60) + "7Drawing" + String(repeating: "1A", count: 60)
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift3Library: "Swift3DamagedNames",
            release: .swift3,
            types: ["Garbage", "Inner", "Function", "Mismatch", "Deep", "Empty", "Point"].map { Assembly.typeRecord(.descriptor($0)) },
            records: [
                Assembly.type("Garbage", kind: .structure, mangledName: "V7Draw"),
                // The type around it is nowhere in the file.
                Assembly.type("Inner", kind: .structure, mangledName: "VV7Drawing7Missing5Inner"),
                Assembly.type("Function", kind: .structure, mangledName: "FT_T_"),
                Assembly.type("Mismatch", kind: .class, mangledName: "V7Drawing8Mismatch"),
                Assembly.type("Deep", kind: .structure, mangledName: deepName),
                Assembly.type("Empty", kind: .structure, mangledName: ""),
                Assembly.type("Point", kind: .structure, mangledName: "V7Drawing5Point"),
            ]
        ))
        #expect(try library.typeNames == ["Drawing.Point"])
        let damagedAddresses = try ["Garbage", "Inner", "Function", "Mismatch", "Deep", "Empty"].map { try library.originalFile.symbolAddress("_\($0)") }
        #expect(library.skippedAddresses(of: "__swift2_types").sorted() == damagedAddresses.sorted())
    }

    @Test("Of two types with one name, the first is kept")
    func typesOfOneName() throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift3Library: "Swift3TypesOfOneName",
            release: .swift4,
            types: ["First", "Second"].map { Assembly.typeRecord(.descriptor($0)) },
            records: [
                Assembly.type("First", kind: .structure, mangledName: "7Drawing5PointV", layout: (1, 2), fieldNames: ["x"]),
                Assembly.type("Second", kind: .structure, mangledName: "7Drawing5PointV", layout: (2, 2)),
            ]
        ))
        #expect(try library.typeNames == ["Drawing.Point"])
        #expect(try library.skippedAddresses(of: "__swift2_types") == [library.originalFile.symbolAddress("_Second")])
        guard case .struct(let point) = library.types[0] else { Issue.record("no struct"); return }
        #expect(point.descriptor.numFields == 1)
    }

    @Test("A reference of no known kind, a null slot and impossible numbers cost their record alone")
    func damagedRecords() throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift3Library: "Swift3DamagedRecords",
            release: .swift4,
            types: [
                Assembly.typeRecord(.init(kind: 9, symbol: "Point")),
                Assembly.typeRecord(.init(kind: 4, symbol: "Null_slot", isIndirect: true)),
                Assembly.typeRecord(.descriptor("Crowded")),
                Assembly.typeRecord(.descriptor("Point")),
            ],
            records: [
                // More type parameters than arguments.
                Assembly.type("Crowded", kind: .structure, mangledName: "7Drawing7CrowdedV", genericParameters: .init(parameterCount: 3, argumentCount: 1)),
                Assembly.type("Point", kind: .structure, mangledName: "7Drawing5PointV"),
            ],
            data: [".p2align 3\n\"_Null_slot\":\n.quad 0"]
        ))
        #expect(try library.typeNames == ["Drawing.Point"])
        #expect(library.skippedAddresses(of: "__swift2_types").count == 3)
    }

    /// Among the read-only records, where a damaged reference leads just as
    /// well as anywhere: what only looks like the metadata of `Point`, and like
    /// the pattern for the one of `Box`.
    @Test("What looks like metadata outside the data is none, and stays as it is")
    func metadataOutsideTheData() throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift3Library: "Swift3MetadataOutsideTheData",
            release: .swift4,
            types: [
                Assembly.typeRecord(.metadata("Point_look_alike")),
                Assembly.typeRecord(.descriptor("Point")),
                Assembly.typeRecord(.descriptor("Box")),
            ],
            records: [
                Assembly.type("Point", kind: .structure, mangledName: "7Drawing5PointV"),
                Assembly.type("Box", kind: .structure, mangledName: "7Drawing3BoxV", genericParameters: .init(parameterCount: 1, argumentOffset: 2, pattern: "Box_pattern")),
                Assembly.valueMetadata("Point_look_alike", kind: 1, descriptor: "Point"),
                Assembly.genericPattern("Box_pattern", addressPoint: 8, metadata: Assembly.valueMetadata("Box_look_alike", kind: 1, descriptor: "Box")),
            ]
        ))
        #expect(try library.typeNames == ["Drawing.Point", "Drawing.Box"])
        #expect(try library.skippedAddresses(of: "__swift2_types") == [library.originalFile.sectionAddress("__swift2_types")])
        #expect(library.source.skippedRecords.count == 1)

        let originalImage = try LegacyImage(library.originalFile)
        let rewrittenImage = try LegacyImage(library.machOFile)
        for symbol in ["_Point_look_alike", "_Box_look_alike"] {
            let address = try library.originalFile.symbolAddress(symbol)
            #expect(try rewrittenImage.bytes(at: address, count: 16) == originalImage.bytes(at: address, count: 16), "\(symbol)")
        }
    }
}

@Suite
struct Swift3DeclarationTests {
    /// The declaration of the innermost of as many structs in one another.
    private static func declarationNode(typeCount: Int, isPrivate: Bool) throws -> Node {
        let names = Array(repeating: "1A", count: typeCount - 1) + [isPrivate ? "P33_0123456789ABCDEF0123456789ABCDEF1A" : "1A"]
        return try Swift3Mangling(grammar: .swift3).typeDeclarationNode(mangledAs: String(repeating: "V", count: typeCount) + "7Drawing" + names.joined())
    }

    /// Whoever names a type by its contexts stops after so many of them, and
    /// then has no name for it. A module is one, and so is what Swift 5 has
    /// around a private type.
    @Test("A type is read in as many contexts as a reader follows, and not in one more", arguments: [true, false])
    func longestContextChain(isPrivate: Bool) throws {
        let contextCountBesidesTypes = isPrivate ? 2 : 1
        let largestTypeCount = Swift3Declaration.longestContextChain - contextCountBesidesTypes
        let declaration = try Swift3Declaration(Self.declarationNode(typeCount: largestTypeCount, isPrivate: isPrivate))
        #expect(declaration.nestingDepth == largestTypeCount)

        let deeperNode = try Self.declarationNode(typeCount: largestTypeCount + 1, isPrivate: isPrivate)
        let error = #expect(throws: UnreadableRecordError.self) { try Swift3Declaration(deeperNode) }
        #expect(error?.reason.contains("more types than a reader follows") == true)
    }
}

/// How every name gets its Swift 5 spelling, see ``Swift3Mangling``.
@Suite
struct Swift3ManglingTests {
    @Test("A type of either grammar is spelled as Swift 5 does", arguments: [
        (.swift3, "V7Drawing5Point", "7Drawing5PointV"),
        (.swift4, "7Drawing5PointV", "7Drawing5PointV"),
        (.swift3, "GSqSS_", "SSSg"),
        (.swift4, "SSSg", "SSSg"),
        (.swift3, "GVs10DictionarySSSi_", "SDySSSiG"),
        (.swift4, "s10DictionaryVySSSiG", "SDySSSiG"),
        (.swift3, "VSC6CGSize", "So6CGSizeV"),
        // The names in C, where they are known.
        (.swift4, "SaySC16ComparisonResultOG", "SaySo18NSComparisonResultVG"),
        (.swift4, "SC7CKErrorV4CodeO", "So11CKErrorCodeV"),
        // An enum in an extension of a C type is a Swift enum.
        (.swift4, "SC7DecimalV10FoundationE10CodingKeysO", "So9NSDecimala10FoundationE10CodingKeysO"),
        // `T!`, and the enum it was when that is meant itself.
        (.swift3, "GSQSi_", "SiSg"),
        (.swift4, "SQySiG", "SiSg"),
        (.swift3, "GSaGSQSS__", "SaySSSgG"),
        (.swift4, "SaySQySSGG", "SaySSSgG"),
        (.swift4, "SQySQySiGG", "SiSgSg"),
        (.swift3, "SQ", "s27ImplicitlyUnwrappedOptionalO"),
        (.swift4, "SQ", "s27ImplicitlyUnwrappedOptionalO"),
        (.swift4, "s9Equatable_p", "SQ_p"),
    ] as [(Swift3Mangling.Grammar, String, String)])
    func types(grammar: Swift3Mangling.Grammar, mangledType: String, expectedType: String) throws {
        #expect(try Swift3Mangling(grammar: grammar).currentMangledType(for: mangledType) == expectedType)
    }

    @Test("What is not the name of a type is not read as one", arguments: ["", "7Draw", "7Drawing5PointV7Drawing"])
    func damagedNames(mangledType: String) {
        #expect(throws: UnreadableRecordError.self) { try Swift3Mangling(grammar: .swift4).currentMangledType(for: mangledType) }
    }
}

extension UpgradedLibrary {
    /// Where the descriptor is whose address the struct or enum metadata at
    /// `symbol` has.
    fileprivate func descriptorOffset(inValueMetadata symbol: String) throws -> Int {
        let fields = RecordFields<Swift3Layout.ValueMetadata>(at: try originalFile.symbolAddress(symbol))
        let address: UInt64 = try machOFile.readElement(offset: machOFile.resolveOffset(at: fields.address(of: \.descriptorDistance)))
        return machOFile.resolveOffset(at: address)
    }
}
