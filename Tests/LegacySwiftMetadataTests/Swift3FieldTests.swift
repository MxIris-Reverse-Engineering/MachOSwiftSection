import Foundation
@testable import LegacySwiftMetadata
import MachOBase
import MachOKit
import MachOSwiftSection
import SwiftSectionFixtureSupport
import Testing

private typealias Assembly = Swift3Assembly

extension Swift3Release {
    /// The one of two spellings this compiler has.
    fileprivate func spelling(_ swift3Spelling: String, _ swift4Spelling: String) -> String {
        switch self {
        case .swift3: swift3Spelling
        case .swift4: swift4Spelling
        }
    }
}

/// The stored properties and cases of Swift 3.0 to 4.0: out of
/// `__swift3_fieldmd`, or out of the names in a type's descriptor and the
/// symbols that have the types.
@Suite
struct Swift3FieldTests {
    private static let discriminator = "_0123456789ABCDEF0123456789ABCDEF"

    private static func fieldDescriptor(of type: TypeContextWrapper, in library: UpgradedLibrary) throws -> FieldDescriptor {
        try type.typeContextDescriptorWrapper.typeContextDescriptor.fieldDescriptor(in: library.context)
    }

    private static func sectionNames(of library: UpgradedLibrary) -> [String] {
        library.machOFile.sections64.map(\.sectionName)
    }

    // MARK: - From field descriptors

    @Test("Fields recorded by Swift 4.0 have their names and types, spelled as Swift 5 does")
    func recordedFields() throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift3Library: "Swift3RecordedFields",
            release: .swift4,
            types: ["Point", "Shape"].map { Assembly.typeRecord(.descriptor($0)) },
            records: [
                Assembly.type("Point", kind: .structure, mangledName: "7Drawing5PointV", layout: (3, 2), fieldNames: ["x", "y", "size"]),
                Assembly.type("Shape", kind: .enumeration, mangledName: "7Drawing5ShapeO", layout: (1, 1), fieldNames: ["circle", "empty"]),
                // `x` can only be read. Nothing is known of `size`.
                Assembly.symbols("_T07Drawing5PointV1xSifg", "_T07Drawing5PointV1ySifg", "_T07Drawing5PointV1ySifs"),
            ],
            names: [
                Swift4_2Assembly.string("Point_type", "7Drawing5PointV"),
                Swift4_2Assembly.string("Shape_type", "7Drawing5ShapeO"),
                Swift4_2Assembly.string("Inker_type", "7Drawing5Inker_p"),
                Swift4_2Assembly.string("Int_type", "Si"),
                Swift4_2Assembly.string("Size_type", "SC6CGSizeV"),
                Swift4_2Assembly.fieldNames("x", "y", "size", "circle", "empty"),
            ],
            fields: [
                Assembly.fieldDescriptor("Shape_fields", typeName: "Shape_type", kind: 2, fields: [
                    .init("circle", typeName: "Int_type", isIndirect: true),
                    .init("empty", typeName: nil),
                ]),
                // An `@objc` protocol has no other record at all.
                Assembly.fieldDescriptor("Inker_fields", typeName: "Inker_type", kind: 6),
                Assembly.fieldDescriptor("Point_fields", typeName: "Point_type", fields: [
                    .init("x", typeName: "Int_type"),
                    .init("y", typeName: "Int_type"),
                    .init("size", typeName: "Size_type"),
                ]),
            ]
        ))
        #expect(library.source.skippedRecords.isEmpty)
        #expect(library.source.unrecordedFacts == .everySwift3File)

        let point = try library.type(named: "Drawing.Point")
        #expect(try library.fields(of: point) == ["let x: Swift.Int", "var y: Swift.Int", "var size: __C.CGSize"])
        #expect(try library.fieldTypeSpellings(of: point) == ["Si", "Si", "So6CGSizeV"])
        let shape = try library.type(named: "Drawing.Shape")
        #expect(try library.fields(of: shape) == ["let circle: Swift.Int", "let empty"])
        let cases = try Self.fieldDescriptor(of: shape, in: library).records(in: library.context)
        #expect(cases.map { $0.flags.contains(.isIndirectCase) } == [true, false])

        // The section has them all, whole and in the order they were in.
        let fieldDescriptors = try library.machOFile.swift.fieldDescriptors
        #expect(fieldDescriptors.map { $0.kind } == [.enum, .objCProtocol, .struct])
        #expect(try fieldDescriptors.map { try $0.mangledTypeName(in: library.context).typeString } == ["7Drawing5ShapeO", "7Drawing5Inker_p", "7Drawing5PointV"])
        #expect(try Self.fieldDescriptor(of: point, in: library).offset == fieldDescriptors.last?.offset)

        let sectionNames = Self.sectionNames(of: library)
        #expect(sectionNames.contains("__swift5_typeref"))
        #expect(!sectionNames.contains { $0.hasPrefix("__swift3_fieldmd") || $0.hasPrefix("__swift3_typeref") })
    }

    @Test("Types without a field descriptor in a file with others have the names of their fields")
    func importedStruct() throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift3Library: "Swift3ImportedStruct",
            release: .swift4,
            types: ["Size", "Status", "Point"].map { Assembly.typeRecord(.descriptor($0)) },
            records: [
                Assembly.type("Size", kind: .structure, mangledName: "SC6CGSizeV", layout: (2, 2), fieldNames: ["width", "height"]),
                // The names of its cases are nowhere, in Swift 5 as little.
                Assembly.type("Status", kind: .enumeration, mangledName: "SC16ComparisonResultO", layout: (0, 3)),
                Assembly.type("Point", kind: .structure, mangledName: "7Drawing5PointV", layout: (1, 2), fieldNames: ["x"]),
            ],
            names: [
                Swift4_2Assembly.string("Point_type", "7Drawing5PointV"),
                Swift4_2Assembly.string("Int_type", "Si"),
                Swift4_2Assembly.fieldNames("x"),
            ],
            fields: [Assembly.fieldDescriptor("Point_fields", typeName: "Point_type", fields: [.init("x", typeName: "Int_type")])]
        ))
        #expect(library.source.skippedRecords.isEmpty)
        #expect(library.source.unrecordedFacts == [.everySwift3File, .fieldTypes])
        #expect(try library.types.map { try library.fields(of: $0) } == [["var width", "var height"], [], ["var x: Swift.Int"]])
        // What is made of names is no part of the section.
        #expect(try library.machOFile.swift.fieldDescriptors.count == 1)
    }

    // MARK: - From names and symbols

    @Test("Without field descriptors, the types are those of the symbols, the one of an offset before that of a getter", arguments: Swift3Release.allCases)
    func fieldsFromSymbols(release: Swift3Release) throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift3Library: "Swift3FieldsFromSymbols",
            release: release,
            types: ["Point", "Canvas", "Box"].map { Assembly.typeRecord(.descriptor($0)) },
            records: [
                Assembly.type("Point", kind: .structure, mangledName: release.spelling("V7Drawing5Point", "7Drawing5PointV"), layout: (3, 2), fieldNames: ["x", "y", "z"]),
                Assembly.type("Canvas", kind: .class, mangledName: release.spelling("C7Drawing6Canvas", "7Drawing6CanvasC"), layout: (3, 10), fieldNames: ["width", "height", "secret"]),
                Assembly.type("Box", kind: .class, mangledName: release.spelling("C7Drawing3Box", "7Drawing3BoxC"), layout: (1, 11), fieldNames: ["value"], genericParameters: .init(parameterCount: 1)),
                Assembly.symbols(
                    release.spelling("_TFV7Drawing5Pointg1xSi", "_T07Drawing5PointV1xSifg"),
                    release.spelling("_TFV7Drawing5Pointg1ySi", "_T07Drawing5PointV1ySifg"),
                    release.spelling("_TFV7Drawing5Pointm1ySi", "_T07Drawing5PointV1ySifm"),
                    // A static property is another one.
                    release.spelling("_TZFV7Drawing5Pointg1zSi", "_T07Drawing5PointV1zSifgZ"),
                    release.spelling("_TWvdvC7Drawing6Canvas5widthSi", "_T07Drawing6CanvasC5widthSivWvd"),
                    release.spelling("_TWvdvC7Drawing6Canvas6heightSd", "_T07Drawing6CanvasC6heightSdvWvd"),
                    release.spelling("_TFC7Drawing6Canvasg6heightSi", "_T07Drawing6CanvasC6heightSifg"),
                    release.spelling("_TWvdvC7Drawing6CanvasP33\(Self.discriminator)6secretSS", "_T07Drawing6CanvasC6secret33\(Self.discriminator)LLSSvWvd"),
                    release.spelling("_TWvivC7Drawing3Box5valuex", "_T07Drawing3BoxC5valuexvWvi")
                ),
            ]
        ))
        #expect(library.source.skippedRecords.isEmpty)
        #expect(try library.fields(of: library.types[0]) == ["let x: Swift.Int", "var y: Swift.Int", "var z"])
        #expect(try library.fields(of: library.types[1]) == ["var width: Swift.Int", "let height: Swift.Double", "var secret: Swift.String"])
        #expect(try library.fields(of: library.types[2]) == ["var value: A"])
        // The classes have no class objects, which would have their superclasses.
        #expect(library.source.unrecordedFacts == [.everySwift3File, .fieldTypes, .genericRequirements, .superclasses])
        #expect(try library.types.map { try Self.fieldDescriptor(of: $0, in: library).kind } == [.struct, .class, .class])
        // One with nothing else in it would say that there are no `@objc`
        // protocols.
        #expect(!Self.sectionNames(of: library).contains("__swift5_fieldmd"))
    }

    @Test("Where the symbols have every type, none is reported missing", arguments: Swift3Release.allCases)
    func everyTypeKnown(release: Swift3Release) throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift3Library: "Swift3EveryTypeKnown",
            release: release,
            types: [Assembly.typeRecord(.descriptor("Point"))],
            records: [
                Assembly.type("Point", kind: .structure, mangledName: release.spelling("V7Drawing5Point", "7Drawing5PointV"), layout: (1, 2), fieldNames: ["x"]),
                Assembly.symbols(release.spelling("_TFV7Drawing5Pointg1xSi", "_T07Drawing5PointV1xSifg")),
            ]
        ))
        #expect(try library.fields(of: library.types[0]) == ["let x: Swift.Int"])
        #expect(library.source.unrecordedFacts == .everySwift3File)
    }

    /// The type of a property says no longer that it is unwrapped where it is
    /// used, whether the type is out of a record or a symbol.
    @Test("An implicitly unwrapped property has an optional type", arguments: Swift3Release.allCases)
    func implicitlyUnwrappedProperties(release: Swift3Release) throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift3Library: "Swift3ImplicitlyUnwrappedProperties",
            release: release,
            types: ["Canvas", "Point"].map { Assembly.typeRecord(.descriptor($0)) },
            records: [
                Assembly.type("Canvas", kind: .class, mangledName: release.spelling("C7Drawing6Canvas", "7Drawing6CanvasC"), layout: (2, 10), fieldNames: ["title", "names"]),
                Assembly.type("Point", kind: .structure, mangledName: release.spelling("V7Drawing5Point", "7Drawing5PointV"), layout: (1, 2), fieldNames: ["label"]),
                Assembly.symbols(
                    release.spelling("_TWvdvC7Drawing6Canvas5titleGSQSS_", "_T07Drawing6CanvasC5titleSQySSGvWvd"),
                    release.spelling("_TWvdvC7Drawing6Canvas5namesGSaGSQSS__", "_T07Drawing6CanvasC5namesSaySQySSGGvWvd")
                ),
                release.spelling(Assembly.symbols("_TFV7Drawing5Pointg5labelGSQSS_"), ""),
            ],
            names: [
                Swift4_2Assembly.string("Point_type", "7Drawing5PointV"),
                Swift4_2Assembly.string("Label_type", "SQySSG"),
                Swift4_2Assembly.fieldNames("label"),
            ],
            // Only Swift 4.0 has the section, and what is in it is not read
            // for the other.
            fields: [Assembly.fieldDescriptor("Point_fields", typeName: "Point_type", fields: [.init("label", typeName: "Label_type")])]
        ))
        #expect(library.source.skippedRecords.isEmpty)
        #expect(try library.fieldTypeSpellings(of: library.types[0]) == ["SSSg", "SaySSSgG"])
        #expect(try library.fieldTypeSpellings(of: library.types[1]) == ["SSSg"])
    }

    /// Nothing tells which of the two getters is the stored property's.
    @Test("A name with two types has none")
    func ambiguousGetters() throws {
        let otherDiscriminator = "_FEDCBA9876543210FEDCBA9876543210"
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift3Library: "Swift3AmbiguousGetters",
            release: .swift3,
            types: [Assembly.typeRecord(.descriptor("Point"))],
            records: [
                Assembly.type("Point", kind: .structure, mangledName: "V7Drawing5Point", layout: (1, 2), fieldNames: ["x"]),
                Assembly.symbols("_TFV7Drawing5PointgP33\(Self.discriminator)1xSi", "_TFV7Drawing5PointgP33\(otherDiscriminator)1xSd"),
            ]
        ))
        #expect(try library.fields(of: library.types[0]) == ["let x"])
        #expect(library.source.unrecordedFacts.contains(.fieldTypes))
    }

    // MARK: - Enums

    /// The image has nothing but enums, which count no fields.
    @Test("The cases of an enum have their names, and the types of their payloads are reported missing", arguments: Swift3Release.allCases)
    func casesFromNames(release: Swift3Release) throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift3Library: "Swift3CasesFromNames",
            release: release,
            types: ["Shape", "Tree"].map { Assembly.typeRecord(.descriptor($0)) },
            records: [
                Assembly.type("Shape", kind: .enumeration, mangledName: release.spelling("O7Drawing5Shape", "7Drawing5ShapeO"), layout: (2, 1), fieldNames: ["circle", "square", "empty"]),
                // The high byte says where its metadata has the size of the
                // payload.
                Assembly.type("Tree", kind: .enumeration, mangledName: release.spelling("O7Drawing4Tree", "7Drawing4TreeO"), layout: (3 << 24 | 2, 0), fieldNames: ["leaf", "node"], genericParameters: .init(parameterCount: 1)),
            ]
        ))
        #expect(library.source.skippedRecords.isEmpty)
        #expect(try library.types.map { try library.fields(of: $0) } == [["let circle", "let square", "let empty"], ["let leaf", "let node"]])
        #expect(try library.types.map { try Self.fieldDescriptor(of: $0, in: library).kind } == [.multiPayloadEnum, .enum])
        #expect(library.source.unrecordedFacts == [.everySwift3File, .fieldTypes, .genericRequirements])
    }

    @Test("An enum without payloads lacks nothing, and neither does one of C or for Objective-C", arguments: Swift3Release.allCases)
    func enumsWithoutPayloads(release: Swift3Release) throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift3Library: "Swift3EnumsWithoutPayloads",
            release: release,
            types: ["Side", "Status", "Failure"].map { Assembly.typeRecord(.descriptor($0)) },
            records: [
                Assembly.type("Side", kind: .enumeration, mangledName: release.spelling("O7Drawing4Side", "7Drawing4SideO"), layout: (0, 2), fieldNames: ["top", "bottom"]),
                Assembly.type("Status", kind: .enumeration, mangledName: release.spelling("OSC16ComparisonResult", "SC16ComparisonResultO"), layout: (0, 3)),
                Assembly.type("Failure", kind: .enumeration, mangledName: release.spelling("O7Drawing7Failure", "7Drawing7FailureO"), layout: (0, 4)),
            ]
        ))
        #expect(library.source.skippedRecords.isEmpty)
        #expect(library.source.unrecordedFacts == .everySwift3File)
        #expect(try library.types.map { try library.fields(of: $0) } == [["let top", "let bottom"], [], []])
    }

    // MARK: - Damaged records

    @Test("Names that are not as many as the fields cost the type its fields, and no other", arguments: Swift3Release.allCases)
    func damagedNames(release: Swift3Release) throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift3Library: "Swift3DamagedFieldNames",
            release: release,
            types: ["Short", "Long", "Nameless", "Endless", "Lost", "Point"].map { Assembly.typeRecord(.descriptor($0)) },
            records: [
                Assembly.type("Short", kind: .structure, mangledName: release.spelling("V7Drawing5Short", "7Drawing5ShortV"), layout: (3, 2), fieldNames: ["x", "y"]),
                Assembly.type("Long", kind: .class, mangledName: release.spelling("C7Drawing4Long", "7Drawing4LongC"), layout: (1, 2), fieldNames: ["x", "y"]),
                Assembly.type("Nameless", kind: .structure, mangledName: release.spelling("V7Drawing8Nameless", "7Drawing8NamelessV"), layout: (1, 2)),
                Assembly.type("Endless", kind: .enumeration, mangledName: release.spelling("O7Drawing7Endless", "7Drawing7EndlessO"), layout: (0xFF_FFFF, 0x7FFF_FFFF), fieldNames: ["x"]),
                // Its names are where the file has nothing.
                Assembly.type("Lost", kind: .structure, mangledName: release.spelling("V7Drawing4Lost", "7Drawing4LostV"), layout: (1, 2), fieldNames: ["x"])
                    .replacingOccurrences(of: Swift4_2Assembly.reference(to: "field_names_of_Lost"), with: ".long 0x40000000"),
                Assembly.type("Point", kind: .structure, mangledName: release.spelling("V7Drawing5Point", "7Drawing5PointV"), layout: (1, 2), fieldNames: ["x"]),
            ]
        ))
        #expect(try library.typeNames == ["Drawing.Short", "Drawing.Long", "Drawing.Nameless", "Drawing.Endless", "Drawing.Lost", "Drawing.Point"])
        #expect(try library.types.map { try library.fields(of: $0) } == [[], [], [], [], [], ["var x"]])
        #expect(library.source.unrecordedFacts.contains(.fieldTypes))
        let damagedAddresses = try ["Short", "Long", "Nameless", "Endless", "Lost"].map { try library.originalFile.symbolAddress("_\($0)") }
        #expect(library.skippedAddresses(of: "__swift2_types") == damagedAddresses)
    }

    @Test("A field whose type cannot be read is kept without it, and a record without a readable name is left out")
    func damagedFieldDescriptors() throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift3Library: "Swift3DamagedFieldDescriptors",
            release: .swift4,
            types: [Assembly.typeRecord(.descriptor("Point"))],
            records: [Assembly.type("Point", kind: .structure, mangledName: "7Drawing5PointV", layout: (2, 2), fieldNames: ["x", "broken"])],
            names: [
                Swift4_2Assembly.string("Point_type", "7Drawing5PointV"),
                Swift4_2Assembly.string("Int_type", "Si"),
                Swift4_2Assembly.string("Broken_type", "7Draw"),
                Swift4_2Assembly.fieldNames("x", "broken"),
            ],
            fields: [
                Assembly.fieldDescriptor("Broken_fields", typeName: "Broken_type"),
                Assembly.fieldDescriptor("Point_fields", typeName: "Point_type", fields: [
                    .init("x", typeName: "Int_type"),
                    .init("broken", typeName: "Broken_type"),
                ]),
            ]
        ))
        #expect(try library.fields(of: library.types[0]) == ["var x: Swift.Int", "var broken"])
        #expect(library.source.unrecordedFacts == [.everySwift3File, .fieldTypes])
        let fieldDescriptorSize: UInt64 = 16
        let fieldRecordSize: UInt64 = 12
        #expect(try library.skippedAddresses(of: "__swift3_fieldmd") == [
            library.originalFile.symbolAddress("_Broken_fields"),
            library.originalFile.symbolAddress("_Point_fields") + fieldDescriptorSize + fieldRecordSize,
        ])
        #expect(try library.machOFile.swift.fieldDescriptors.map { $0.kind } == [.struct])
    }

    // MARK: - The other reflection sections

    @Test("Builtin types and captures are named as Swift 5 does, and the section ends before a damaged capture")
    func builtinTypesAndCaptures() throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift3Library: "Swift3BuiltinTypesAndCaptures",
            release: .swift4,
            types: [Assembly.typeRecord(.descriptor("Point"))],
            records: [Assembly.type("Point", kind: .structure, mangledName: "7Drawing5PointV")],
            names: [
                Swift4_2Assembly.string("Size_type", "SC6CGSizeV"),
                // A box, which only a capture has.
                Swift4_2Assembly.string("Box_type", "SiXb"),
                Swift4_2Assembly.string("Parameter_type", "x"),
                Swift4_2Assembly.string("First_capture_source", "B0"),
            ]
        )
        .adding(LegacyMetadataFixture.Section("__TEXT,__swift3_builtin", Assembly.builtinType("Size_builtin", typeName: "Size_type")))
        .adding(LegacyMetadataFixture.Section("__TEXT,__swift3_capture", [
            Assembly.capture("First_capture", typeNames: ["Size_type", "Box_type"], sourceTypeNames: ["Parameter_type"]),
            Assembly.capture("Second_capture", typeNames: ["Size_type"]),
            Assembly.capture("Damaged_capture", typeNames: ["Size_type"], claimedTypeCount: 0x1000_0000),
        ].joined(separator: "\n"))))

        let builtinTypes = try library.machOFile.swift.builtinTypeDescriptors
        #expect(try builtinTypes.map { try $0.typeName(in: library.context)?.typeString } == ["So6CGSizeV"])
        #expect(builtinTypes.map { $0.layout.size } == [16])

        let captures = try library.machOFile.swift.captureDescriptors
        #expect(try captures.map { capture in
            try capture.captureTypeRecords(in: library.context).map { try $0.mangledTypeName(in: library.context).typeString }
        } == [["So6CGSizeV", "SiXb"], ["So6CGSizeV"]])
        let sources = try captures.flatMap { try $0.metadataSourceRecords(in: library.context) }
        #expect(try sources.map { try $0.mangledTypeName(in: library.context).typeString } == ["x"])
        #expect(try sources.map { try $0.mangledMetadataSource(in: library.context).typeString } == ["B0"])
        #expect(try library.source.skippedRecords.map(\.address) == [library.originalFile.symbolAddress("_Damaged_capture")])
    }
}
