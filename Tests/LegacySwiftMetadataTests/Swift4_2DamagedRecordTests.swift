import Foundation
@testable import LegacySwiftMetadata
import MachOBase
import MachOKit
import MachOSwiftSection
import SwiftInspection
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

        #expect(library.source.unrecordedFacts == [.everySwift4_2File, .fieldTypes])

        // The section can be walked from end to end again.
        let fieldDescriptors = try library.machOFile.swift.fieldDescriptors
        #expect(fieldDescriptors.filter { $0.kind == .struct }.count == 2)
    }

    /// `Point: Container` with one record of `__swift4_assocty`.
    @Test("An associated type that cannot be read is not one the file does not have", arguments: [
        ("Point_type", "Item_type", 1, 8, false),
        // The name of the associated type, of the conforming one, and the size.
        ("Point_type", "Garbage_type", 1, 8, true),
        ("Garbage_type", "Item_type", 1, 8, true),
        ("Point_type", "Item_type", 0x1000_0000, 8, true),
        // More bytes than an `Int` can count.
        ("Point_type", "Item_type", 0xFFFF_FFFF, 0xFFFF_FFFF, true),
    ] as [(String, String, Int, Int, Bool)])
    func damagedAssociatedTypes(conformingTypeName: String, associatedTypeName: String, claimedCount: Int, claimedRecordSize: Int, isUnrecorded: Bool) throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift4_2Library: "DamagedAssociatedTypes",
            types: ["Point"],
            conformances: ["Conformance"],
            records: [
                Assembly.module("Module", name: "Drawing"),
                Assembly.structure("Point", name: "Point", parent: "Module"),
                Assembly.conformance("Conformance", of: .descriptor("Point"), to: Assembly.reference(to: "Container"), witnessTable: .table("Table")),
                // A context of an unknown kind.
                "\"_Unknown_kind\":\n.long 5\n.long 0",
            ],
            names: [
                Assembly.symbolicName("Point_type", context: "Point"),
                Assembly.symbolicName("Garbage_type", context: "Unknown_kind"),
                Assembly.string("Container_type", "7Drawing9ContainerP"),
                Assembly.string("Item_type", "Si"),
                Assembly.string("Item_name", "Item"),
            ],
            data: [
                Assembly.protocol("Container", mangledName: "$S7Drawing9ContainerP"),
                Assembly.witnessTable("Table", conformance: "Conformance"),
            ]
        ).adding(.init("__TEXT,__swift4_assocty", Swift3Assembly.associatedTypes(
            "Point_associated_types", of: conformingTypeName, to: "Container_type", claimedCount: claimedCount, claimedRecordSize: claimedRecordSize, [(name: "Item_name", typeName: associatedTypeName)]
        ))))
        #expect(library.source.unrecordedFacts.contains(.associatedTypeWitnesses) == isUnrecorded)
        #expect(library.skippedAddresses(of: "__swift4_assocty").isEmpty == !isUnrecorded)
    }

    /// The field and its type's anonymous context lie two bytes off.
    @Test("A context that is not aligned costs what refers to it, not the file")
    func unalignedContext() throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift4_2Library: "UnalignedContext",
            types: ["Point"],
            records: [
                Assembly.module("Module", name: "Drawing"),
                Assembly.structure("Point", name: "Point", parent: "Module", fieldCount: 1),
                ".space 2",
                Assembly.anonymousContext("Shifted_context", parent: "Module"),
                Assembly.structure("Shifted", name: "Shifted", parent: "Shifted_context"),
            ],
            names: [
                Assembly.symbolicName("Point_type", context: "Point"),
                Assembly.symbolicName("Shifted_type", context: "Shifted"),
                Assembly.fieldNames("state"),
            ],
            fields: [Assembly.fieldDescriptor("Point_fields", typeName: "Point_type", fields: [.init(name: "state", typeName: "Shifted_type")])]
        ))
        #expect(try library.typeNames == ["Drawing.Point"])
        #expect(try library.fields(of: library.types[0]) == ["let state"])
        #expect(library.source.unrecordedFacts == [.everySwift4_2File, .fieldTypes])
    }

    /// `(<Point>, <Point>, …)`: whatever has the name depends on each.
    @Test("A name with more references than any compiler wrote costs what has it", arguments: [(256, true), (257, false)])
    func nameOfManyReferences(referenceCount: Int, isReadable: Bool) throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift4_2Library: "NameOfManyReferences",
            types: ["Point"],
            records: [
                Assembly.module("Module", name: "Drawing"),
                Assembly.structure("Point", name: "Point", parent: "Module", fieldCount: 1),
            ],
            names: [
                Assembly.symbolicName("Point_type", context: "Point"),
                "\"_Long_type\":\n" + (0 ..< referenceCount).map { index in
                    ".byte 1\n.long \"_Point\" - ." + (index == 0 ? "\n.ascii \"_\"" : "")
                }.joined(separator: "\n") + "\n.asciz \"t\"",
                Assembly.fieldNames("points"),
            ],
            fields: [Assembly.fieldDescriptor("Point_fields", typeName: "Point_type", fields: [.init(name: "points", typeName: "Long_type")])]
        ))
        #expect(try library.typeNames == ["Drawing.Point"])
        #expect(library.source.unrecordedFacts.contains(.fieldTypes) == !isReadable)
        #expect(library.source.skippedRecords.isEmpty == isReadable)
    }

    /// `(<Type>yx_G, <Type>yx_G, …)` of as many types, each inside another. To
    /// tell takes a reading of the whole name for every one of them.
    @Test("Whose generic arguments a name has is not told for a name of too many types", arguments: [(40, 2), (80, nil)] as [(Int, Int?)])
    func argumentListsOfManyTypes(typeCount: Int, expectedCount: Int?) {
        let name = Swift4_2MangledName(
            address: 0,
            text: (0 ..< typeCount).map { $0 == 0 ? "\u{1}yx_G_" : "\u{1}yx_G" }.joined() + "t",
            references: (0 ..< typeCount).map { .init(address: 0, target: .context(UInt64($0) * 4)) }
        )
        #expect(name.argumentListCount(of: 0) == expectedCount)
    }

    // MARK: - Names that repeat themselves

    @Test("An extension of a type whose name repeats itself at every level is read like any other", .timeLimit(.minutes(1)))
    func extensionOfSelfRepeatingType() throws {
        let signature = Assembly.GenericSignature(parameterCount: 2, requirements: [
            .conformance(of: Assembly.Requirement.parameter(1), toProtocolAt: "Container"),
        ])
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift4_2Library: "ExtensionOfSelfRepeatingType",
            types: ["Token"],
            records: [
                Assembly.module("Module", name: "Drawing"),
                Assembly.extensionContext("Extension", module: "Module", extendedTypeName: "Repeating_type", genericSignature: signature),
                Assembly.structure("Token", name: "Token", parent: "Extension", genericSignature: signature),
            ],
            names: [Assembly.string("Repeating_type", SelfRepeatingTypeName.text())],
            data: [Assembly.protocol("Container", mangledName: "$S7Drawing9ContainerP")]
        ))
        try #require(library.types.count == 1)
        #expect(library.source.skippedRecords.isEmpty)
        #expect(try library.requirements(of: library.types[0]) == ["B: Drawing.Container"])
    }

    @Test("A conformance of another image's type whose name repeats itself is read like any other", .timeLimit(.minutes(1)))
    func conformanceOfSelfRepeatingType() throws {
        let descriptorSymbol = "$S\(SelfRepeatingTypeName.text())Mn"
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift4_2Library: "ConformanceOfSelfRepeatingType",
            types: [],
            conformances: ["Repeating"],
            records: [
                Assembly.module("Module", name: "Drawing"),
                Assembly.conformance("Repeating", of: .descriptor(inSlot: "Repeating_slot"), to: Assembly.reference(to: "Container"), witnessTable: .table("Repeating_table")),
            ],
            data: [
                Assembly.protocol("Container", mangledName: "$S7Drawing9ContainerP"),
                Assembly.slot("Repeating_slot", target: descriptorSymbol),
                Assembly.witnessTable("Repeating_table", conformance: "Repeating"),
            ],
            undefinedSymbols: [descriptorSymbol]
        ))
        #expect(try library.conformances.count == 1)
        #expect(library.source.skippedRecords.isEmpty)
    }

    /// `<Type><[[A: B]: [A: B]]…><A>`: only the first list is a type's around it.
    @Test("The arguments of the types around one are found in a name that repeats itself", .timeLimit(.minutes(1)))
    func argumentListsOfSelfRepeatingName() {
        let name = Swift4_2MangledName(
            address: 0,
            text: "\u{1}y\(SelfRepeatingTypeName.text(substitutionCount: 1))_xG",
            references: [.init(address: 0, target: .context(0))]
        )
        #expect(name.argumentListCount(of: 0) == 2)
        #expect(name.enclosingArgumentLists(of: 0).map { $0.map(\.count) } == [[1]])
    }

    // MARK: - Contexts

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

    /// The flag of a path, and no distance to it.
    @Test("A constraint on an associated type that leads to no path costs the constraint")
    func constraintWithoutPath() throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift4_2Library: "ConstraintWithoutPath",
            types: ["Store"],
            records: [
                Assembly.module("Module", name: "Drawing"),
                Assembly.structure("Store", name: "Store", parent: "Module", genericSignature: .init(parameterCount: 1, requirements: [
                    .anyObject(".long 1"),
                    .anyObject(Assembly.Requirement.parameter(0)),
                ])),
            ]
        ))
        #expect(try library.requirements(of: library.type(named: "Drawing.Store")) == ["A: AnyObject"])
        #expect(library.source.unrecordedFacts == [.everySwift4_2File, .someGenericRequirements])
        #expect(library.source.skippedRecords.map(\.reason) == ["the constraint does not say what it constrains"])
    }

    /// `Canvas` refers to its superclass, `Sprite` names it, and `Root` has
    /// none.
    @Test("A superclass that cannot be read costs the superclass, and the file does not pass for one that says who has any")
    func unreadableSuperclass() throws {
        let methods = [Assembly.Method(flags: 0x10, implementation: "legacy_fixture_function")]
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift4_2Library: "UnreadableSuperclass",
            types: ["Canvas", "Sprite", "Root"],
            records: [
                Assembly.module("Module", name: "Drawing"),
                "\"_Unknown_kind\":\n.long 5\n.long 0",
                Assembly.class("Canvas", name: "Canvas", parent: "Module", superclass: .init(kind: 0, symbol: "Unknown_kind"), methods: methods),
                Assembly.class("Sprite", name: "Sprite", parent: "Module", methods: methods),
                Assembly.class("Root", name: "Root", parent: "Module", methods: methods),
            ],
            names: [
                Assembly.symbolicName("Sprite_type", context: "Sprite"),
                Assembly.symbolicName("Unknown_type", context: "Unknown_kind"),
            ],
            fields: [Assembly.fieldDescriptor("Sprite_fields", typeName: "Sprite_type", superclassName: "Unknown_type", kind: 1)]
        ))
        #expect(library.source.unrecordedFacts == [.everySwift4_2File, .someSuperclasses])
        for className in ["Canvas", "Sprite", "Root"] {
            let type = try library.class(named: "Drawing.\(className)")
            #expect(try library.superclassName(of: type) == nil)
            // Nobody can tell the three apart.
            #expect(!type.canRecoverFinalMembers(in: library.machOFile), "\(className)")
        }
        let skippedAddresses = library.skippedAddresses(of: "__swift4_types")
        #expect(try skippedAddresses.contains(library.originalFile.symbolAddress("_Canvas")))
        #expect(try skippedAddresses.contains(library.originalFile.symbolAddress("_Sprite")))
        #expect(try !skippedAddresses.contains(library.originalFile.symbolAddress("_Root")))
    }

    // MARK: - Lists on top of one another

    /// What a type claims to have thousands of.
    enum OverlappingList: String, CaseIterable, Sendable {
        case methods = "Methods"
        case constraints = "Constraints"

        /// The room behind the last type, enough for its list. Each list runs
        /// through the types behind its own.
        static let sharedSpace = "\"_Shared_space\":\n.space 32768"

        fileprivate func record(_ symbol: String) -> String {
            switch self {
            case .methods:
                let hasVTable = 1 << 15, isReflectable = 4
                return Assembly.type(
                    symbol,
                    kind: 16,
                    name: symbol,
                    parent: "Module",
                    kindFlags: hasVTable | isReflectable,
                    layout: [".long 0", ".long 2", ".long 13", ".long 4000", ".long 0", ".long 10"],
                    trailingRecords: ".long 11\n.long 4000"
                )
            case .constraints:
                // A generic struct: the signature follows the two references
                // to what it is instantiated with.
                return """
                "_\(symbol)":
                .long \(4 << 16 | 0xC0 | 17)
                \(Assembly.reference(to: "Module"))
                \(Assembly.reference(to: "\(symbol)_name"))
                .long 0, 0, 2, 0, 0
                .short 1, 2600, 1, 0
                .byte 0x80, 0, 0, 0
                "_\(symbol)_name":
                .asciz "\(symbol)"
                .p2align 2
                """
            }
        }
    }

    @Test("Lists on top of one another are read until they come to more than the file", arguments: OverlappingList.allCases)
    func overlappingLists(list: OverlappingList) throws {
        // Some 32 KB each, of a file with not much more.
        let types = (0 ..< 200).map { "Type_\($0)" }
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift4_2Library: "Overlapping\(list.rawValue)",
            types: types,
            records: [Assembly.module("Module", name: "Drawing")] + types.map(list.record) + [OverlappingList.sharedSpace]
        ))
        #expect(library.source.skippedRecords.contains { $0.reason.contains("lie on top of one another") })
        #expect(library.types.count < types.count)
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

    /// Clearing the damaged records in front of the first good one clears the
    /// header, and what comes out is no Mach-O file.
    @Test("A section of field descriptors that begins at the file's header is reported")
    func fieldDescriptorsOverHeader() throws {
        let fixture = LegacyMetadataFixture(
            swift4_2Library: "FieldDescriptorsOverHeader",
            types: ["Point"],
            records: [
                Assembly.module("Module", name: "Drawing"),
                Assembly.structure("Point", name: "Point", parent: "Module"),
            ],
            names: [Assembly.symbolicName("Point_type", context: "Point")],
            fields: [Assembly.fieldDescriptor("Point_fields", typeName: "Point_type")]
        )
        let damagedLibrary = try CompiledFixtureCopies.patchedCopy(of: fixture.libraryURL()) { contents, machOFile in
            let section = try #require(try LegacyImage(machOFile).section(named: "__swift4_fieldmd"))
            // The image is linked at 0, and its header is the first thing in it.
            let addressOffset = section.headerFileOffset + 32
            let addressAndSize: [UInt64] = [0, section.address + section.size]
            contents.replaceSubrange(addressOffset ..< addressOffset + 16, with: addressAndSize.flatMap { withUnsafeBytes(of: $0.littleEndian) { Array($0) } })
        }
        let machOFile = try MachOFile(url: damagedLibrary)
        #expect(throws: SwiftMetadataUpgradeError.self) { try machOFile.upgradingSwiftMetadata() }
    }
}
