import Foundation
@testable import LegacySwiftMetadata
import MachOBase
import MachOKit
import MachOSwiftSection
import SwiftDeclaration
import SwiftSectionFixtureSupport
import Testing

private typealias Assembly = Swift3Assembly

extension Swift3Release {
    fileprivate var containerSymbol: String {
        spelling("_TMp7Drawing9Container", "_T07Drawing9ContainerMp")
    }

    fileprivate var hashableSymbol: String {
        spelling("_TMps8Hashable", "_T0s8HashableMp")
    }

    /// A protocol of the image itself.
    fileprivate var container: String {
        Swift3Assembly.protocol(containerSymbol, mangledName: spelling("_TtP7Drawing9Container_", "_T07Drawing9Container_pD"))
    }

    fileprivate func structure(_ name: String) -> String {
        Swift3Assembly.type(name, kind: .structure, mangledName: spelling("V7Drawing\(name.utf8.count)\(name)", "7Drawing\(name.utf8.count)\(name)V"))
    }

    fileprivate func `class`(_ name: String) -> String {
        Swift3Assembly.type(name, kind: .class, mangledName: spelling("C7Drawing\(name.utf8.count)\(name)", "7Drawing\(name.utf8.count)\(name)C"))
    }

    /// The symbol of the witness of `Point: Hashable` for a method.
    fileprivate func witnessSymbol(of methodName: String) -> String {
        let name = "\(methodName.utf8.count)\(methodName)"
        return spelling("_TTWV7Drawing5Points8HashableS_FS1_\(name)fT_T_", "_T07Drawing5PointVs8HashableAAsADP\(name)yyFTW")
    }
}

@Suite
struct Swift3ConformanceTests {
    // MARK: - Types and protocols

    @Test("A conformance names its type in each of the five ways, and a protocol of any image", arguments: Swift3Release.allCases)
    func typesAndProtocols(release: Swift3Release) throws {
        let intSymbol = release.spelling("_TMSi", "_T0SiN")
        let stringSymbol = release.spelling("_TMnSS", "_T0SSMn")
        func conformance(of type: Assembly.TypeReference) -> String {
            Assembly.conformance(of: type, to: Swift4_2Assembly.reference(to: release.containerSymbol))
        }
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift3Library: "Swift3ConformanceTypes",
            release: release,
            types: [Assembly.typeRecord(.descriptor("Point"))],
            conformances: [
                conformance(of: .descriptor("Point")),
                conformance(of: .descriptor(inSlot: "Shape_slot")),
                conformance(of: .descriptor(inSlot: "String_slot")),
                conformance(of: .metadata("Size_metadata")),
                conformance(of: .metadata(inSlot: "Int_slot")),
                conformance(of: .nonuniqueMetadata("Rect_metadata")),
                // Always through a slot, whatever the reference says.
                conformance(of: .init(kind: 3, symbol: "Canvas_slot")),
                conformance(of: .classObject("Layer_object")),
                conformance(of: .classObject(inSlot: "NSObject_slot")),
                Assembly.conformance(of: .descriptor("Point")),
            ],
            records: [
                release.structure("Point"),
                release.structure("Shape"),
                release.structure("Size"),
                Assembly.type("Rect", kind: .structure, mangledName: release.spelling("VSC6CGRect", "SC6CGRectV")),
                release.class("Canvas"),
                release.class("Layer"),
            ],
            data: [
                release.container,
                Swift4_2Assembly.slot("Shape_slot", target: "Shape"),
                Swift4_2Assembly.slot("String_slot", target: stringSymbol),
                Assembly.valueMetadata("Size_metadata", kind: 1, descriptor: "Size"),
                Swift4_2Assembly.slot("Int_slot", target: intSymbol),
                Assembly.valueMetadata("Rect_metadata", kind: 1, descriptor: "Rect"),
                Assembly.classObject("Canvas_object", descriptor: "Canvas", superclass: "OBJC_CLASS_$_SwiftObject", runtimeName: "_TtC7Drawing6Canvas"),
                Swift4_2Assembly.slot("Canvas_slot", target: "Canvas_object"),
                Assembly.classObject("Layer_object", descriptor: "Layer", superclass: "OBJC_CLASS_$_SwiftObject", runtimeName: "_TtC7Drawing5Layer"),
                Swift4_2Assembly.slot("NSObject_slot", target: "OBJC_CLASS_$_NSObject"),
            ],
            undefinedSymbols: [intSymbol, stringSymbol, "OBJC_CLASS_$_SwiftObject"],
            linkerArguments: ["-lobjc"]
        ))
        #expect(library.source.skippedRecords.isEmpty)
        #expect(try library.conformanceDescriptions == [
            "Drawing.Point: Drawing.Container",
            "Drawing.Shape: Drawing.Container",
            "_\(stringSymbol): Drawing.Container",
            "Drawing.Size: Drawing.Container",
            // The slot of the metadata: the image has none for the descriptor.
            "_\(intSymbol): Drawing.Container",
            "__C.CGRect: Drawing.Container",
            "Drawing.Canvas: Drawing.Container",
            "Drawing.Layer: Drawing.Container",
            "_OBJC_CLASS_$_NSObject: Drawing.Container",
            "Drawing.Point: _\(release.hashableSymbol)",
        ])
        let conformances = try library.conformances
        #expect(conformances.allSatisfy { !$0.flags.isRetroactive && $0.conditionalRequirements.isEmpty })
        #expect(try conformances.allSatisfy { try $0.witnessTablePattern?.offset == library.offset(ofSymbol: "_\(Assembly.hashableWitnessTable)") })
        let sectionNames = library.machOFile.sections64.map(\.sectionName)
        #expect(sectionNames.contains("__swift5_proto"))
        #expect(!sectionNames.contains("__swift2_proto"))
    }

    /// The slots are bound to the symbols of their time, which the rewriting
    /// leaves as they are: those are names of other images.
    @Test("A type and a protocol of another image have the names their symbols spell", arguments: Swift3Release.allCases)
    func namesOfOtherImages(release: Swift3Release) throws {
        let intSymbol = release.spelling("_TMSi", "_T0SiN")
        let stringSymbol = release.spelling("_TMnSS", "_T0SSMn")
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift3Library: "Swift3NamesOfOtherImages",
            release: release,
            types: [Assembly.typeRecord(.descriptor("Point"))],
            conformances: [
                Assembly.conformance(of: .descriptor(inSlot: "String_slot")),
                Assembly.conformance(of: .metadata(inSlot: "Int_slot")),
            ],
            records: [release.structure("Point")],
            data: [
                Swift4_2Assembly.slot("String_slot", target: stringSymbol),
                Swift4_2Assembly.slot("Int_slot", target: intSymbol),
            ],
            undefinedSymbols: [intSymbol, stringSymbol]
        ))
        let conformances = try library.conformances
        let typeNames = try conformances.map { try $0.typeName(in: library.context) }
        #expect(typeNames.map { $0?.name } == ["Swift.String", "Swift.Int"])
        #expect(typeNames.allSatisfy { $0?.kind == .struct })
        #expect(try conformances.map { try $0.protocolName(in: library.context)?.name } == ["Swift.Hashable", "Swift.Hashable"])
    }

    /// Neither has a descriptor in the file.
    @Test("An Objective-C class goes by its runtime name, and a Core Foundation class by the typedef of the one in its metadata", arguments: Swift3Release.allCases)
    func importedClasses(release: Swift3Release) throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift3Library: "Swift3ImportedClasses",
            release: release,
            types: [Assembly.typeRecord(.descriptor("Point"))],
            conformances: [
                Assembly.conformance(of: .classObject("View_object")),
                Assembly.conformance(of: .nonuniqueMetadata("Color_metadata")),
            ],
            records: [release.structure("Point")],
            data: [
                Assembly.classObject("View_object", descriptor: nil, runtimeName: "NSView"),
                Assembly.foreignClassMetadata("Color_metadata", mangledName: release.spelling("CSo7CGColor", "So7CGColorC")),
            ]
        ))
        #expect(library.source.skippedRecords.isEmpty)
        let typeNames = try library.conformances.map { try $0.typeName(in: library.context) }
        #expect(typeNames.map { $0?.name } == ["__C.NSView", "__C.CGColorRef"])
    }

    @Test("A type and a protocol have one conformance, however often they are listed and by whatever way", arguments: Swift3Release.allCases)
    func repeatedConformances(release: Swift3Release) throws {
        let toContainer = Swift4_2Assembly.reference(to: release.containerSymbol)
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift3Library: "Swift3RepeatedConformances",
            release: release,
            types: [Assembly.typeRecord(.descriptor("Canvas"))],
            conformances: [
                Assembly.conformance(of: .descriptor("Canvas"), to: toContainer),
                Assembly.conformance(of: .classObject("Canvas_object"), to: toContainer),
                Assembly.conformance(of: .descriptor("Canvas"), to: Swift4_2Assembly.reference(to: "Container_slot", flags: 1)),
                // Another protocol, twice.
                Assembly.conformance(of: .classObject("Canvas_object")),
                Assembly.conformance(of: .descriptor("Canvas")),
            ],
            records: [release.class("Canvas")],
            data: [
                release.container,
                Swift4_2Assembly.slot("Container_slot", target: release.containerSymbol),
                Assembly.classObject("Canvas_object", descriptor: "Canvas", superclass: "OBJC_CLASS_$_SwiftObject", runtimeName: "_TtC7Drawing6Canvas"),
            ],
            undefinedSymbols: ["OBJC_CLASS_$_SwiftObject"]
        ))
        #expect(try library.conformanceDescriptions == ["Drawing.Canvas: Drawing.Container", "Drawing.Canvas: _\(release.hashableSymbol)"])
        #expect(library.source.skippedRecords.isEmpty)
    }

    // MARK: - Witnesses

    private static func witnessFixture(_ name: String, release: Swift3Release, conformances: [String], tables: [String]) -> LegacyMetadataFixture {
        LegacyMetadataFixture(
            swift3Library: name,
            release: release,
            types: [Assembly.typeRecord(.descriptor("Point"))],
            conformances: conformances,
            records: [release.structure("Point"), release.structure("Shape")],
            data: [release.container] + tables
        )
    }

    /// As Swift 5 has them, behind the conformance.
    @Test("The witnesses of another image's protocol are the functions of the witness table with the symbol of one", arguments: Swift3Release.allCases)
    func witnesses(release: Swift3Release) throws {
        let symbols = ["first", "second", "third"].map { release.witnessSymbol(of: $0) }
        let library = try UpgradedLibrary(
            Self.witnessFixture(
                "Swift3Witnesses",
                release: release,
                conformances: [Assembly.conformance(of: .descriptor("Point"), witnessTable: "Point_table")],
                tables: [
                    // A table for a protocol it refines, one the runtime fills
                    // in, a function for an associated type, and a pointer to
                    // another image.
                    Assembly.witnessTable("Point_table", [symbols[0], Assembly.hashableWitnessTable, nil, "legacy_fixture_function", release.hashableSymbol, symbols[1]]),
                    // Neither a pointer nor null, so the table is over.
                    ".quad 64",
                    Assembly.witnessTable("Behind", [symbols[2]]),
                ]
            ).addingFunctions(symbols[0], symbols[1], symbols[2])
        )
        let conformance = try #require(try library.conformances.first)
        #expect(try conformance.witnessTablePattern?.offset == library.offset(ofSymbol: "_Point_table"))
        let implementations: [Int?] = try conformance.resilientWitnesses.map { try $0.implementationAddress(in: library.context) }
        let expectedImplementations: [Int?] = try symbols.prefix(2).map { try library.offset(ofSymbol: "_\($0)") }
        #expect(implementations == expectedImplementations)
        // The symbol says which requirement it is.
        #expect(conformance.resilientWitnesses.allSatisfy { $0.layout.requirement.isNull })
        #expect(library.source.unrecordedFacts == [.everySwift3File, .associatedTypeWitnesses])
        #expect(library.source.skippedRecords.isEmpty)
    }

    @Test("A witness table ends where the next one begins")
    func adjacentWitnessTables() throws {
        let release = Swift3Release.swift4
        let symbols = ["first", "second"].map { release.witnessSymbol(of: $0) }
        let library = try UpgradedLibrary(
            Self.witnessFixture(
                "Swift3AdjacentWitnessTables",
                release: release,
                conformances: [
                    Assembly.conformance(of: .descriptor("Point"), witnessTable: "Point_table"),
                    Assembly.conformance(of: .descriptor("Shape"), witnessTable: "Shape_table"),
                ],
                tables: [Assembly.witnessTable("Point_table", [symbols[0]]), Assembly.witnessTable("Shape_table", [symbols[1]])]
            ).addingFunctions(symbols[0], symbols[1])
        )
        let implementations: [[Int?]] = try library.conformances.map { conformance in
            try conformance.resilientWitnesses.map { try $0.implementationAddress(in: library.context) }
        }
        let expectedImplementations: [[Int?]] = try symbols.map { try [library.offset(ofSymbol: "_\($0)")] }
        #expect(implementations == expectedImplementations)
    }

    @Test("Witnesses without a symbol are not recorded, which matters for another image's protocol only", arguments: Swift3Release.allCases)
    func witnessesWithoutSymbols(release: Swift3Release) throws {
        func library(_ name: String, isProtocolOfOtherImage: Bool) throws -> UpgradedLibrary {
            let conformance = isProtocolOfOtherImage
                ? Assembly.conformance(of: .descriptor("Point"), witnessTable: "Point_table")
                : Assembly.conformance(of: .descriptor("Point"), to: Swift4_2Assembly.reference(to: release.containerSymbol), witnessTable: "Point_table")
            return try UpgradedLibrary(Self.witnessFixture(name, release: release, conformances: [conformance], tables: [
                Assembly.witnessTable("Point_table", [Assembly.namelessFunction, Assembly.namelessFunction]),
            ]))
        }
        let toOtherImage = try library("Swift3NamelessWitnesses", isProtocolOfOtherImage: true)
        #expect(try toOtherImage.conformances.map(\.resilientWitnesses.count) == [0])
        #expect(toOtherImage.source.unrecordedFacts == [.everySwift3File, .conformanceWitnesses, .associatedTypeWitnesses])
        // Nothing is damaged.
        #expect(toOtherImage.source.skippedRecords.isEmpty)

        // Swift 5 has nothing to compare with these.
        let toOwnProtocol = try library("Swift3NamelessWitnessesOfOwnProtocol", isProtocolOfOtherImage: false)
        #expect(try toOwnProtocol.conformanceDescriptions == ["Drawing.Point: Drawing.Container"])
        #expect(toOwnProtocol.source.unrecordedFacts == [.everySwift3File, .associatedTypeWitnesses])
    }

    /// The fields of `Point` are part of what is for reflection. Whoever writes
    /// these writes the types for associated types, if there are any.
    @Test("A file with metadata for reflection and no associated types has none", arguments: Swift3Release.allCases)
    func conformancesWithoutAssociatedTypes(release: Swift3Release) throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift3Library: "Swift3NoAssociatedTypes",
            release: release,
            types: [Assembly.typeRecord(.descriptor("Point"))],
            conformances: [Assembly.conformance(of: .descriptor("Point"))],
            records: [release.structure("Point")],
            names: [Swift4_2Assembly.string("Point_type", release == .swift3 ? "V7Drawing5Point" : "7Drawing5PointV")],
            fields: [Assembly.fieldDescriptor("Point_fields", typeName: "Point_type", release: release)]
        ))
        #expect(try library.conformances.count == 1)
        #expect(!library.source.unrecordedFacts.contains(.associatedTypeWitnesses))
    }

    // MARK: - Damaged records

    @Test("A conformance that cannot be read costs that conformance, and one without a witness table keeps the rest", arguments: Swift3Release.allCases)
    func damagedConformances(release: Swift3Release) throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift3Library: "Swift3DamagedConformances",
            release: release,
            types: [Assembly.typeRecord(.descriptor("Point"))],
            conformances: [
                Assembly.conformance(of: .descriptor("Point"), to: ".long 0"),
                Assembly.conformance(of: .descriptor("Point"), to: ".long 0x40000000"),
                Assembly.conformance(of: .descriptor("Point"), to: Swift4_2Assembly.reference(to: "Null_slot", flags: 1)),
                // Of no type in particular.
                Assembly.conformance(of: .init(kind: 0, symbol: "Point")),
                Assembly.conformance(of: .init(kind: 9, symbol: "Point")),
                Assembly.conformance(of: .descriptor("Nameless")),
                // Tuples have no name in their metadata.
                Assembly.conformance(of: .metadata("Tuple_metadata")),
                Assembly.conformance(of: .descriptor("Point"), witnessTable: "Unaligned_table"),
                Assembly.conformance(of: .descriptor("Shape")),
            ],
            records: [
                release.structure("Point"),
                release.structure("Shape"),
                Assembly.type("Nameless", kind: .structure, mangledName: ""),
            ],
            data: [
                ".p2align 3\n\"_Null_slot\":\n.quad 0",
                Assembly.valueMetadata("Tuple_metadata", kind: 9, descriptor: nil),
                ".space 4\n\"_Unaligned_table\":\n.long 0\n.long 0",
            ]
        ))
        #expect(try library.conformanceDescriptions == ["Drawing.Point: _\(release.hashableSymbol)", "Drawing.Shape: _\(release.hashableSymbol)"])
        #expect(try library.conformances.map(\.descriptor.layout.witnessTablePattern.isNull) == [true, false])
        #expect(library.source.unrecordedFacts == [.everySwift3File, .conformanceWitnesses, .associatedTypeWitnesses])

        let listAddress = try library.originalFile.sectionAddress("__swift2_proto")
        let reportedConformances = (0 ..< 8).map { listAddress + UInt64($0) * 16 }
        // The type is reported by its own address.
        let namelessType = try library.originalFile.symbolAddress("_Nameless")
        #expect(Set(library.skippedAddresses(of: "__swift2_proto")) == Set(reportedConformances + [namelessType]))
    }

    // MARK: - Associated types

    @Test("The associated types of a conformance have the spelling of Swift 5, the protocol's name too")
    func associatedTypes() throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift3Library: "Swift3AssociatedTypes",
            release: .swift4,
            types: [Assembly.typeRecord(.descriptor("Point"))],
            conformances: [Assembly.conformance(of: .descriptor("Point"), to: Swift4_2Assembly.reference(to: Swift3Release.swift4.containerSymbol))],
            records: [Swift3Release.swift4.structure("Point")],
            names: [
                Swift4_2Assembly.string("Point_type", "7Drawing5PointV"),
                Swift4_2Assembly.string("Rect_type", "SC6CGRectV"),
                Swift4_2Assembly.string("Container_type", "7Drawing9Container_p"),
                Swift4_2Assembly.string("Sequence_type", "s8Sequence_p"),
                Swift4_2Assembly.string("Item_type", "s5Int32V"),
                Swift4_2Assembly.string("Element_type", "7Elements8SequencePQz"),
                Swift4_2Assembly.string("Garbage_type", "7Draw"),
                Swift4_2Assembly.string("Item_name", "Item"),
                Swift4_2Assembly.string("Element_name", "Element"),
            ],
            data: [Swift3Release.swift4.container]
        ).adding(.init("__TEXT,__swift3_assocty", [
            Assembly.associatedTypes("Point_associated_types", of: "Point_type", to: "Container_type", [
                (name: "Item_name", typeName: "Item_type"),
                // It costs itself alone.
                (name: "Element_name", typeName: "Garbage_type"),
                (name: "Element_name", typeName: "Element_type"),
            ]),
            Assembly.associatedTypes("Garbage_associated_types", of: "Garbage_type", to: "Container_type", []),
            Assembly.associatedTypes("Struct_associated_types", of: "Point_type", to: "Point_type", []),
            Assembly.associatedTypes("Nameless_associated_types", of: nil, to: "Container_type", []),
            Assembly.associatedTypes("Rect_associated_types", of: "Rect_type", to: "Sequence_type", [(name: "Element_name", typeName: "Rect_type")]),
            // Whatever is behind it cannot be found.
            Assembly.associatedTypes("Crowded_associated_types", of: "Point_type", to: "Sequence_type", claimedCount: 0x1000_0000, []),
            Assembly.associatedTypes("Last_associated_types", of: "Point_type", to: "Sequence_type", []),
        ].joined(separator: "\n"))))

        let associatedTypes = try library.machOFile.swift.associatedTypes
        #expect(associatedTypes.map(\.conformingTypeName.rawString) == ["7Drawing5PointV", "So6CGRectV"])
        #expect(associatedTypes.map(\.protocolTypeName.rawString) == ["$s7Drawing9ContainerP", "$sST"])
        let descriptions = try associatedTypes.map { associatedType in
            try associatedType.records.map { try "\($0.name(in: library.context)) = \(library.print($0.substitutedTypeName(in: library.context)))" }
        }
        #expect(descriptions == [
            ["Item = Swift.Int32", "Element = A.Swift.Sequence.Element"],
            ["Element = __C.CGRect"],
        ])

        // This is how a conformance finds its own.
        let conformance = try #require(try library.conformances.first)
        #expect(try associatedTypes[0].typeName(in: library.context) == conformance.typeName(in: library.context))
        #expect(try associatedTypes[0].protocolName(in: library.context) == conformance.protocolName(in: library.context))

        let damagedRecords = try [
            // The second associated type, behind the header of 16 bytes.
            library.originalFile.symbolAddress("_Point_associated_types") + 24,
            library.originalFile.symbolAddress("_Garbage_associated_types"),
            library.originalFile.symbolAddress("_Struct_associated_types"),
            library.originalFile.symbolAddress("_Nameless_associated_types"),
            library.originalFile.symbolAddress("_Crowded_associated_types"),
        ]
        #expect(library.skippedAddresses(of: "__swift3_assocty") == damagedRecords)
        #expect(library.source.skippedRecords.count == damagedRecords.count)
        #expect(library.source.unrecordedFacts == [.everySwift3File, .associatedTypeWitnesses])
        #expect(!library.machOFile.sections64.contains { $0.sectionName == "__swift3_assocty" })
    }

    /// The product of the two numbers is more than an `Int` can count.
    @Test("Associated types that claim to be larger than any file end the section")
    func oversizedAssociatedTypes() throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift3Library: "Swift3OversizedAssociatedTypes",
            release: .swift4,
            types: [Assembly.typeRecord(.descriptor("Point"))],
            conformances: [Assembly.conformance(of: .descriptor("Point"), to: Swift4_2Assembly.reference(to: Swift3Release.swift4.containerSymbol))],
            records: [Swift3Release.swift4.structure("Point")],
            names: [
                Swift4_2Assembly.string("Point_type", "7Drawing5PointV"),
                Swift4_2Assembly.string("Container_type", "7Drawing9Container_p"),
                Swift4_2Assembly.string("Item_type", "s5Int32V"),
                Swift4_2Assembly.string("Item_name", "Item"),
            ],
            data: [Swift3Release.swift4.container]
        ).adding(.init("__TEXT,__swift3_assocty", [
            Assembly.associatedTypes("Point_associated_types", of: "Point_type", to: "Container_type", [(name: "Item_name", typeName: "Item_type")]),
            Assembly.associatedTypes("Oversized_associated_types", of: "Point_type", to: "Container_type", claimedCount: 0xFFFF_FFFF, claimedRecordSize: 0xFFFF_FFFF, []),
        ].joined(separator: "\n"))))
        #expect(try library.machOFile.swift.associatedTypes.map(\.conformingTypeName.rawString) == ["7Drawing5PointV"])
        #expect(try library.skippedAddresses(of: "__swift3_assocty") == [library.originalFile.symbolAddress("_Oversized_associated_types")])
    }

    /// `T!` is an `Optional` now, and the enum it was is still in the file.
    @Test("What the implicitly unwrapped optional is itself keeps its name: the type, its cases, a conformance and the associated types of that")
    func implicitlyUnwrappedOptional() throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift3Library: "Swift3ImplicitlyUnwrappedOptionalConformance",
            release: .swift4,
            types: [Assembly.typeRecord(.descriptor("Implicit"))],
            conformances: [Assembly.conformance(of: .descriptor("Implicit"), to: Swift4_2Assembly.reference(to: Swift3Release.swift4.containerSymbol))],
            records: [Assembly.type("Implicit", kind: .enumeration, mangledName: "SQ", layout: (1, 1), fieldNames: ["some", "none"], genericParameters: .init(parameterCount: 1))],
            names: [
                Swift4_2Assembly.string("Implicit_type", "SQ"),
                Swift4_2Assembly.string("Wrapped_type", "x"),
                Swift4_2Assembly.string("Container_type", "7Drawing9Container_p"),
                Swift4_2Assembly.string("Item_type", "SQySiG"),
                Swift4_2Assembly.string("Item_name", "Item"),
                Swift4_2Assembly.fieldNames("some", "none"),
            ],
            fields: [Assembly.fieldDescriptor("Implicit_fields", typeName: "Implicit_type", kind: 2, fields: [
                .init("some", typeName: "Wrapped_type"),
                .init("none", typeName: nil),
            ])],
            data: [Swift3Release.swift4.container]
        ).adding(.init("__TEXT,__swift3_assocty", Assembly.associatedTypes("Implicit_associated_types", of: "Implicit_type", to: "Container_type", [
            (name: "Item_name", typeName: "Item_type"),
        ]))))
        #expect(library.source.skippedRecords.isEmpty)
        #expect(try library.typeNames == ["Swift.ImplicitlyUnwrappedOptional"])
        #expect(try library.fields(of: library.types[0]) == ["let some: A", "let none"])
        #expect(try library.machOFile.swift.fieldDescriptors.map { try $0.mangledTypeName(in: library.context).typeString } == ["s27ImplicitlyUnwrappedOptionalO"])

        #expect(try library.conformanceDescriptions == ["Swift.ImplicitlyUnwrappedOptional: Drawing.Container"])
        let conformance = try #require(try library.conformances.first)
        let associatedType = try #require(try library.machOFile.swift.associatedTypes.first)
        #expect(associatedType.conformingTypeName.rawString == "s27ImplicitlyUnwrappedOptionalO")
        #expect(try associatedType.typeName(in: library.context) == conformance.typeName(in: library.context))
        #expect(try associatedType.records.map { try library.print($0.substitutedTypeName(in: library.context)) } == ["Swift.Optional<Swift.Int>"])
    }
}
