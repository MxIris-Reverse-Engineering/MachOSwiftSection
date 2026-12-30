import Foundation
@testable import LegacySwiftMetadata
import MachOBase
import MachOKit
import MachOSwiftSection
import SwiftSectionFixtureSupport
import Testing

private typealias Assembly = Swift3Assembly

/// What Swift 3.0 and 3.1 wrote for reflection. The system's libraries of the
/// time were compiled without it, and everybody else's with it.
@Suite
struct Swift3ReflectionTests {
    private static let associatedTypeSection = "__TEXT,__swift3_assocty"

    /// The library has no symbols of accessors or offsets, which would have the
    /// types too.
    @Test("Stored properties and cases have the types of their field descriptors")
    func recordedFields() throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift3Library: "Swift3ReflectionFields",
            release: .swift3,
            types: ["Point", "Canvas", "Shape"].map { Assembly.typeRecord(.descriptor($0)) },
            records: [
                Assembly.type("Point", kind: .structure, mangledName: "V7Drawing5Point", layout: (2, 2), fieldNames: ["x", "size"]),
                Assembly.type("Canvas", kind: .class, mangledName: "C7Drawing6Canvas", layout: (1, 10), fieldNames: ["title"]),
                Assembly.type("Shape", kind: .enumeration, mangledName: "O7Drawing5Shape", layout: (1, 1), fieldNames: ["circle", "empty"]),
            ],
            names: [
                Swift4_2Assembly.string("Point_type", "V7Drawing5Point"),
                Swift4_2Assembly.string("Canvas_type", "C7Drawing6Canvas"),
                Swift4_2Assembly.string("Shape_type", "O7Drawing5Shape"),
                Swift4_2Assembly.string("Inker_type", "P7Drawing5Inker_"),
                Swift4_2Assembly.string("Kit_type", "C5Other3Kit"),
                Swift4_2Assembly.string("Int_type", "Si"),
                Swift4_2Assembly.string("Double_type", "Sd"),
                Swift4_2Assembly.string("Size_type", "VSC6CGSize"),
                Swift4_2Assembly.string("Title_type", "GSqSS_"),
                Assembly.superclassRecordNames,
                Swift4_2Assembly.fieldNames("x", "size", "title", "circle", "empty"),
            ],
            fields: [
                Assembly.fieldDescriptor("Shape_fields", typeName: "Shape_type", kind: 2, release: .swift3, fields: [
                    .init("circle", typeName: "Double_type", isIndirect: true),
                    .init("empty", typeName: nil),
                ]),
                Assembly.fieldDescriptor("Inker_fields", typeName: "Inker_type", kind: 6, release: .swift3),
                Assembly.fieldDescriptor("Canvas_fields", typeName: "Canvas_type", kind: 1, release: .swift3, fields: [
                    .init("title", typeName: "Title_type"),
                ]),
                Assembly.fieldDescriptor("Point_fields", typeName: "Point_type", release: .swift3, fields: [
                    .init("x", typeName: "Int_type"),
                    .init("size", typeName: "Size_type"),
                ]),
            ]
        ).adding(.init(Self.associatedTypeSection, Assembly.superclass("Canvas_superclass", of: "Canvas_type", named: "Kit_type"))))
        #expect(library.source.skippedRecords.isEmpty)
        #expect(library.source.unrecordedFacts == .everySwift3File)

        let point = try library.type(named: "Drawing.Point")
        #expect(try library.fields(of: point) == ["var x: Swift.Int", "var size: __C.CGSize"])
        #expect(try library.fieldTypeSpellings(of: point) == ["Si", "So6CGSizeV"])
        #expect(try library.fieldTypeSpellings(of: library.type(named: "Drawing.Canvas")) == ["SSSg"])
        #expect(try library.superclassName(of: library.class(named: "Drawing.Canvas")) == "Other.Kit")
        let shape = try library.type(named: "Drawing.Shape")
        #expect(try library.fields(of: shape) == ["let circle: Swift.Double", "let empty"])
        let cases = try shape.typeContextDescriptorWrapper.typeContextDescriptor.fieldDescriptor(in: library.context).records(in: library.context)
        #expect(cases.map { $0.flags.contains(.isIndirectCase) } == [true, false])

        // The section has them all, in the layout Swift 5 reads.
        let fieldDescriptors = try library.machOFile.swift.fieldDescriptors
        #expect(fieldDescriptors.map { $0.kind } == [.enum, .objCProtocol, .class, .struct])
        #expect(try fieldDescriptors.map { try $0.mangledTypeName(in: library.context).typeString } == ["7Drawing5ShapeO", "7Drawing5Inker_p", "7Drawing6CanvasC", "7Drawing5PointV"])
        let sectionNames = library.machOFile.sections64.map(\.sectionName)
        #expect(sectionNames.contains("__swift5_typeref"))
        #expect(!sectionNames.contains { ["__swift3_fieldmd", "__swift3_typeref", "__swift3_assocty"].contains($0) })
    }

    /// `Row` in `extension Box where Content: Sequence, Content.Element == Int`.
    /// Only the names for reflection say whose associated type `Element` is.
    @Test("A type in an extension with a constraint on an associated type has its field descriptor", arguments: Swift3Release.allCases)
    func fieldsOfTypeInConstrainedExtension(release: Swift3Release) throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift3Library: "Swift3FieldsInConstrainedExtension",
            release: release,
            types: [Assembly.typeRecord(.descriptor("Row"))],
            records: [
                Assembly.type("Row", kind: .structure, mangledName: release.spelling(
                    "Ve7DrawingRxs8Sequencewx7ElementzSirVS_3Box3Row",
                    "7Drawing3BoxVAAs8SequenceRzSi7ElementRtzlE3RowV"
                ), layout: (1, 2), fieldNames: ["index"], genericParameters: .init(parameterCount: 1)),
            ],
            names: [
                Swift4_2Assembly.string("Row_type", release.spelling(
                    "Ve7DrawingRxs8SequencewxPS0_7ElementzSirVS_3Box3Row",
                    "7Drawing3BoxVAAs8SequenceRzSi7Elements8SequencePRtzlE3RowV"
                )),
                Swift4_2Assembly.string("Index_type", "Si"),
                Swift4_2Assembly.fieldNames("index"),
            ],
            fields: [Assembly.fieldDescriptor("Row_fields", typeName: "Row_type", release: release, fields: [.init("index", typeName: "Index_type")])]
        ))
        #expect(library.source.skippedRecords.isEmpty)
        #expect(try library.fieldTypeSpellings(of: #require(library.types.first)) == ["Si"])
        #expect(!library.source.unrecordedFacts.contains(.fieldTypes))
    }

    // MARK: - Superclasses

    /// The module
    ///
    ///     class Base<Element> {}
    ///     class Box<Element>: Base<Element> {}
    ///     class Store: Base<Int> {}
    ///     class Document: FileManager, Container { typealias Item = Int32 }
    @Test("The superclasses Swift 3.1 has among the associated types are superclasses, and no associated types")
    func superclasses() throws {
        let classNames = ["Base", "Box", "Store", "Document"]
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift3Library: "Swift3ReflectionSuperclasses",
            release: .swift3,
            types: classNames.map { Assembly.typeRecord(.descriptor($0)) },
            conformances: [Assembly.conformance(of: .descriptor("Document"), to: Swift4_2Assembly.reference(to: "_TMp7Drawing9Container"))],
            records: classNames.map { className in
                let isGeneric = ["Base", "Box"].contains(className)
                return Assembly.type(className, kind: .class, mangledName: "C7Drawing\(className.count)\(className)", genericParameters: .init(parameterCount: isGeneric ? 1 : 0))
            },
            names: classNames.map { Swift4_2Assembly.string("\($0)_type", "C7Drawing\($0.count)\($0)") } + [
                Swift4_2Assembly.string("Base_of_parameter", "GC7Drawing4Basex_"),
                Swift4_2Assembly.string("Base_of_Int", "GC7Drawing4BaseSi_"),
                // The class object has the name Swift 5 goes by.
                Swift4_2Assembly.string("Manager_type", "CSo11FileManager"),
                Swift4_2Assembly.string("Container_type", "P7Drawing9Container_"),
                Swift4_2Assembly.string("Item_type", "Vs5Int32"),
                Swift4_2Assembly.string("Item_name", "Item"),
                Assembly.superclassRecordNames,
            ],
            fields: classNames.map { Assembly.fieldDescriptor("\($0)_fields", typeName: "\($0)_type", kind: $0 == "Document" ? 7 : 1, release: .swift3) },
            data: [
                // The runtime makes the superclass and fills it in.
                Assembly.classObject("Store_object", descriptor: "Store", runtimeName: "_TtC7Drawing5Store"),
                Assembly.classObject("Document_object", descriptor: "Document", superclass: "OBJC_CLASS_$_NSFileManager", runtimeName: "_TtC7Drawing8Document"),
                Assembly.protocol("_TMp7Drawing9Container", mangledName: "_TtP7Drawing9Container_"),
            ],
            undefinedSymbols: ["OBJC_CLASS_$_NSFileManager"]
        )
        .adding(Assembly.classList("Store_object", "Document_object"))
        .adding(.init(Self.associatedTypeSection, [
            Assembly.superclass("Box_superclass", of: "Box_type", named: "Base_of_parameter"),
            Assembly.associatedTypes("Document_associated_types", of: "Document_type", to: "Container_type", [(name: "Item_name", typeName: "Item_type")]),
            Assembly.superclass("Store_superclass", of: "Store_type", named: "Base_of_Int"),
            Assembly.superclass("Document_superclass", of: "Document_type", named: "Manager_type"),
        ].joined(separator: "\n"))))
        #expect(library.source.skippedRecords.isEmpty)
        // Neither the superclasses nor the associated types: `Base` has no
        // superclass, or it had a record like the others.
        #expect(library.source.unrecordedFacts == [.everySwift3File, .genericRequirements])

        let superclassNames = try classNames.map { try library.superclassName(of: library.class(named: "Drawing.\($0)")) }
        #expect(superclassNames == [nil, "Drawing.Base<A>", "Drawing.Base<Swift.Int>", "__C.NSFileManager"])

        let associatedTypes = try library.machOFile.swift.associatedTypes
        #expect(associatedTypes.map(\.conformingTypeName.rawString) == ["7Drawing8DocumentC"])
        #expect(associatedTypes.map(\.protocolTypeName.rawString) == ["$s7Drawing9ContainerP"])
        let descriptions = try associatedTypes.flatMap { associatedType in
            try associatedType.records.map { try "\($0.name(in: library.context)) = \(library.print($0.substitutedTypeName(in: library.context)))" }
        }
        #expect(descriptions == ["Item = Swift.Int32"])
    }

    /// A library with the generic class `Box`, of which no class object says
    /// anything.
    private static func boxFixture(_ name: String, superclassNames: [String], associatedTypeRecords: [String]) -> LegacyMetadataFixture {
        let fixture = LegacyMetadataFixture(
            swift3Library: name,
            release: .swift3,
            types: [Assembly.typeRecord(.descriptor("Box"))],
            conformances: [Assembly.conformance(of: .descriptor("Box"))],
            records: [Assembly.type("Box", kind: .class, mangledName: "C7Drawing3Box", genericParameters: .init(parameterCount: 1))],
            names: [Swift4_2Assembly.string("Box_type", "C7Drawing3Box"), Assembly.superclassRecordNames] + superclassNames,
            fields: [Assembly.fieldDescriptor("Box_fields", typeName: "Box_type", kind: 1, release: .swift3)]
        )
        return associatedTypeRecords.isEmpty ? fixture : fixture.adding(.init(associatedTypeSection, associatedTypeRecords.joined(separator: "\n")))
    }

    /// Swift 3.0.0 did not write superclasses down, 3.0.1 did, and nothing else
    /// tells the two apart.
    @Test("In a file without any superclass, one that may have been left out is reported missing")
    func superclassesOfFirstRelease() throws {
        let library = try UpgradedLibrary(Self.boxFixture("Swift3ReflectionWithoutSuperclasses", superclassNames: [], associatedTypeRecords: []))
        #expect(library.source.skippedRecords.isEmpty)
        #expect(try library.superclassName(of: library.class(named: "Drawing.Box")) == nil)
        #expect(library.source.unrecordedFacts == [.everySwift3File, .genericRequirements, .superclasses])
    }

    @Test("A superclass whose name cannot be read costs the class its superclass, and no associated type")
    func damagedSuperclass() throws {
        let library = try UpgradedLibrary(Self.boxFixture(
            "Swift3ReflectionDamagedSuperclass",
            superclassNames: [Swift4_2Assembly.string("Garbage_type", "C7Draw")],
            associatedTypeRecords: [Assembly.superclass("Box_superclass", of: "Box_type", named: "Garbage_type")]
        ))
        #expect(try library.superclassName(of: library.class(named: "Drawing.Box")) == nil)
        #expect(library.source.unrecordedFacts == [.everySwift3File, .genericRequirements, .superclasses])
        #expect(try library.skippedAddresses(of: "__swift3_assocty") == [library.originalFile.symbolAddress("_Box_superclass")])
        #expect(try library.skippedAddresses(of: "__swift2_types") == [library.originalFile.symbolAddress("_Box")])
        #expect(library.source.skippedRecords.count == 2)
    }

    // MARK: - Damaged records

    @Test("A damaged field descriptor costs its own type the types of its fields, and no other")
    func damagedFieldDescriptors() throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift3Library: "Swift3ReflectionDamagedFields",
            release: .swift3,
            types: ["Crowded", "Partial", "Point"].map { Assembly.typeRecord(.descriptor($0)) },
            records: [
                Assembly.type("Crowded", kind: .structure, mangledName: "V7Drawing7Crowded", layout: (1, 2), fieldNames: ["x"]),
                Assembly.type("Partial", kind: .structure, mangledName: "V7Drawing7Partial", layout: (2, 2), fieldNames: ["x", "broken"]),
                Assembly.type("Point", kind: .structure, mangledName: "V7Drawing5Point", layout: (1, 2), fieldNames: ["x"]),
            ],
            names: [
                Swift4_2Assembly.string("Crowded_type", "V7Drawing7Crowded"),
                Swift4_2Assembly.string("Partial_type", "V7Drawing7Partial"),
                Swift4_2Assembly.string("Point_type", "V7Drawing5Point"),
                Swift4_2Assembly.string("Int_type", "Si"),
                Swift4_2Assembly.string("Broken_type", "V7Draw"),
                Swift4_2Assembly.fieldNames("x", "broken"),
            ],
            fields: [
                Assembly.fieldDescriptor("Crowded_fields", typeName: "Crowded_type", release: .swift3, claimedFieldCount: 0x1000_0000, fields: [.init("x", typeName: "Int_type")]),
                Assembly.fieldDescriptor("Partial_fields", typeName: "Partial_type", release: .swift3, fields: [
                    .init("x", typeName: "Int_type"),
                    .init("broken", typeName: "Broken_type"),
                ]),
                Assembly.fieldDescriptor("Point_fields", typeName: "Point_type", release: .swift3, fields: [.init("x", typeName: "Int_type")]),
            ]
        ))
        #expect(try library.types.map { try library.fields(of: $0) } == [["var x"], ["var x: Swift.Int", "var broken"], ["var x: Swift.Int"]])
        #expect(library.source.unrecordedFacts == [.everySwift3File, .fieldTypes])
        let headerSize: UInt64 = 12
        let fieldRecordSize: UInt64 = 12
        #expect(try library.skippedAddresses(of: "__swift3_fieldmd") == [
            library.originalFile.symbolAddress("_Crowded_fields"),
            library.originalFile.symbolAddress("_Partial_fields") + headerSize + fieldRecordSize,
        ])
        #expect(library.source.skippedRecords.count == 2)
        #expect(try library.machOFile.swift.fieldDescriptors.count == 2)
    }

    // MARK: - The other sections

    @Test("Builtin types and captures are named as Swift 5 does")
    func builtinTypesAndCaptures() throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift3Library: "Swift3ReflectionBuiltinTypes",
            release: .swift3,
            types: [Assembly.typeRecord(.descriptor("Point"))],
            records: [Assembly.type("Point", kind: .structure, mangledName: "V7Drawing5Point")],
            names: [
                Swift4_2Assembly.string("Size_type", "VSC6CGSize"),
                Swift4_2Assembly.string("Parameter_type", "x"),
                Swift4_2Assembly.string("Capture_source", "B0"),
            ]
        )
        .adding(.init("__TEXT,__swift3_builtin", Assembly.builtinType("Size_builtin", typeName: "Size_type")))
        .adding(.init("__TEXT,__swift3_capture", Assembly.capture("Capture", typeNames: ["Size_type"], sourceTypeNames: ["Parameter_type"]))))
        #expect(library.source.skippedRecords.isEmpty)
        #expect(try library.machOFile.swift.builtinTypeDescriptors.map { try $0.typeName(in: library.context)?.typeString } == ["So6CGSizeV"])
        let capture = try #require(try library.machOFile.swift.captureDescriptors.first)
        #expect(try capture.captureTypeRecords(in: library.context).map { try $0.mangledTypeName(in: library.context).typeString } == ["So6CGSizeV"])
        #expect(try capture.metadataSourceRecords(in: library.context).map { try $0.mangledTypeName(in: library.context).typeString } == ["x"])
    }
}
