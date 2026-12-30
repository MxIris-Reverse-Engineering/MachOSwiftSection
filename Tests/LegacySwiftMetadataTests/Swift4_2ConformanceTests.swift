import Foundation
@testable import LegacySwiftMetadata
import MachOBase
import MachOKit
import MachOSwiftSection
import SwiftDeclaration
import SwiftSectionFixtureSupport
import Testing

private typealias Assembly = Swift4_2Assembly

@Suite
struct Swift4_2ConformanceTests {
    // MARK: - Types and protocols

    @Test("A conformance names its type in each of the four ways, and a protocol of any image")
    func typesAndProtocols() throws {
        func conformance(_ symbol: String, of type: Assembly.ConformingType, to protocolReference: String = Assembly.reference(to: "Container"), isSynthesizedNonUnique: Bool = false) -> String {
            Assembly.conformance(symbol, of: type, to: protocolReference, witnessTable: .table("\(symbol)_table"), isSynthesizedNonUnique: isSynthesizedNonUnique)
        }
        let conformances = ["Direct", "Local", "External", "Named_class", "Class", "Foreign"]
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift4_2Library: "ConformanceTypes",
            types: [".long 0"],
            protocols: ["Container"],
            // What the importer made up for a C declaration is listed by each
            // object file using it.
            conformances: conformances + ["Direct"],
            records: [
                Assembly.module("Module", name: "Drawing"),
                Assembly.structure("Point", name: "Point", parent: "Module"),
                Assembly.structure("Shape", name: "Shape", parent: "Module"),
                conformance("Direct", of: .descriptor("Point"), isSynthesizedNonUnique: true),
                conformance("Local", of: .descriptor(inSlot: "Shape_slot"), to: Assembly.reference(to: "Container_slot", flags: 1)),
                conformance("External", of: .descriptor(inSlot: "String_slot")),
                conformance("Named_class", of: .objectiveCClassName("Class_name")),
                conformance("Class", of: .objectiveCClass(inSlot: "NSObject_slot")),
                conformance("Foreign", of: .descriptor("Point"), to: Assembly.reference(to: "Element_slot", flags: 1)),
                Assembly.string("Class_name", "LegacyView"),
            ],
            data: [
                Assembly.protocol("Container", mangledName: "$S7Drawing9ContainerP"),
                Assembly.slot("Shape_slot", target: "Shape"),
                Assembly.slot("Container_slot", target: "Container"),
                Assembly.slot("String_slot", target: "$SSSMn"),
                Assembly.slot("NSObject_slot", target: "OBJC_CLASS_$_NSObject"),
                Assembly.slot("Element_slot", target: "$S5Other7ElementMp"),
            ] + conformances.map { Assembly.witnessTable("\($0)_table", conformance: $0) },
            undefinedSymbols: ["$SSSMn", "$S5Other7ElementMp"],
            linkerArguments: ["-lobjc"]
        ))
        #expect(try library.conformanceDescriptions == [
            "Drawing.Point: Drawing.Container",
            "Drawing.Shape: Drawing.Container",
            "_$SSSMn: Drawing.Container",
            "LegacyView: Drawing.Container",
            "_OBJC_CLASS_$_NSObject: Drawing.Container",
            "Drawing.Point: _$S5Other7ElementMp",
        ])
        #expect(try library.conformances.map(\.flags.isSynthesizedNonUnique) == [true, false, false, false, false, false])
        #expect(try library.conformances.allSatisfy { !$0.flags.isRetroactive && $0.conditionalRequirements.isEmpty && $0.resilientWitnesses.isEmpty })
        #expect(library.source.skippedRecords.isEmpty)
        #expect(library.source.unrecordedFacts == [.everySwift4_2File, .associatedTypeWitnesses])
        let sectionNames = library.machOFile.sections64.map(\.sectionName)
        #expect(sectionNames.contains("__swift5_proto"))
        #expect(!sectionNames.contains("__swift4_proto"))
    }

    /// The slot is bound to the class object, whose symbol is the Objective-C
    /// one whichever language the class is written in.
    @Test("A conformance of another image's class is read as one of the class the slot is bound to")
    func classesOfOtherImages() throws {
        let classSlots = ["NSObject_slot": "OBJC_CLASS_$_NSObject", "Widget_slot": "OBJC_CLASS_$__TtC5Other6Widget"]
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift4_2Library: "ClassesOfOtherImages",
            types: [".long 0"],
            protocols: ["Container"],
            conformances: ["ObjectiveC", "Swift"],
            records: [
                Assembly.module("Module", name: "Drawing"),
                Assembly.conformance("ObjectiveC", of: .objectiveCClass(inSlot: "NSObject_slot"), to: Assembly.reference(to: "Container"), witnessTable: .table("ObjectiveC_table")),
                Assembly.conformance("Swift", of: .objectiveCClass(inSlot: "Widget_slot"), to: Assembly.reference(to: "Container"), witnessTable: .table("Swift_table")),
            ],
            data: [
                Assembly.protocol("Container", mangledName: "$S7Drawing9ContainerP"),
            ] + classSlots.sorted { $0.key < $1.key }.map { Assembly.slot($0.key, target: $0.value) }
                + ["ObjectiveC", "Swift"].map { Assembly.witnessTable("\($0)_table", conformance: $0) },
            undefinedSymbols: ["OBJC_CLASS_$__TtC5Other6Widget"],
            linkerArguments: ["-lobjc"]
        ))
        let typeNames = try library.conformances.map { try $0.typeName(in: library.context) }
        #expect(typeNames.map { $0?.name } == ["__C.NSObject", "Other.Widget"])
        #expect(typeNames.allSatisfy { $0?.kind == .class })
    }

    @Test("A conformance keeps the module declaring it and the constraints it depends on")
    func retroactiveAndConditional() throws {
        func container(_ parameterIndex: Int) -> Assembly.Requirement {
            .conformance(of: Assembly.Requirement.parameter(parameterIndex), toProtocolAt: "Container")
        }
        let conformances = ["Retroactive", "Retroactive_elsewhere", "Conditional", "Conditional_retroactive", "Nested"]
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift4_2Library: "RetroactiveAndConditional",
            types: ["Store"],
            conformances: conformances,
            records: [
                Assembly.module("Module", name: "Drawing"),
                Assembly.structure("Point", name: "Point", parent: "Module"),
                Assembly.structure("Store", name: "Store", parent: "Module", genericSignature: .init(parameterCount: 1)),
                Assembly.structure("Inner", name: "Inner", parent: "Store", genericSignature: .init(parameterCount: 2)),
                Assembly.conformance("Retroactive", of: .descriptor("Point"), to: Assembly.reference(to: "Container"), witnessTable: .table("Retroactive_table"), retroactiveIn: Assembly.reference(to: "Module")),
                Assembly.conformance("Retroactive_elsewhere", of: .descriptor("Point"), to: Assembly.reference(to: "Container"), witnessTable: .table("Retroactive_elsewhere_table"), retroactiveIn: Assembly.reference(to: "Other_module_slot", flags: 1)),
                Assembly.conformance("Conditional", of: .descriptor("Inner"), to: Assembly.reference(to: "Container"), witnessTable: .table("Conditional_table"), conditionalRequirements: [
                    container(0),
                    container(1),
                    // Only the conformance names the type.
                    .sameType(Assembly.Requirement.parameter(1), name: "Marker_type"),
                ]),
                Assembly.structure("Marker", name: "Marker", parent: "Module"),
                // All parameters of a type outside any other are one level.
                Assembly.conformance("Conditional_retroactive", of: .descriptor(inSlot: "Dictionary_slot"), to: Assembly.reference(to: "Container"), witnessTable: .table("Conditional_retroactive_table"), retroactiveIn: Assembly.reference(to: "Module"), conditionalRequirements: [
                    container(0),
                    container(1),
                ]),
                // Of one inside another, nothing says where the second belongs.
                Assembly.conformance("Nested", of: .descriptor(inSlot: "Nested_slot"), to: Assembly.reference(to: "Container"), witnessTable: .table("Nested_table"), conditionalRequirements: [
                    container(0),
                    container(1),
                ]),
            ],
            names: [Assembly.symbolicName("Marker_type", context: "Marker")],
            data: [
                Assembly.protocol("Container", mangledName: "$S7Drawing9ContainerP"),
                Assembly.slot("Other_module_slot", target: "$S5OtherMXM"),
                Assembly.slot("Dictionary_slot", target: "$SSDMn"),
                Assembly.slot("Nested_slot", target: "$S5Other5OuterV5InnerVMn"),
            ] + conformances.map { Assembly.witnessTable("\($0)_table", conformance: $0) },
            undefinedSymbols: ["$S5OtherMXM", "$SSDMn", "$S5Other5OuterV5InnerVMn"]
        ))
        let read = try library.conformances
        try #require(read.count == 5)
        #expect(read.map(\.flags.isRetroactive) == [true, true, false, true, false])
        #expect(try read[0].retroactiveContextDescriptor?.resolved?.moduleContextDescriptor?.name(in: library.context) == "Drawing")
        #expect(read[1].retroactiveContextDescriptor?.symbol?.name == "_$S5OtherMXM")
        #expect(read[2].retroactiveContextDescriptor == nil)
        #expect(try read[3].retroactiveContextDescriptor?.resolved?.moduleContextDescriptor?.name(in: library.context) == "Drawing")

        #expect(try read.map { try library.descriptions(of: $0.conditionalRequirements) } == [
            [],
            [],
            ["A: Drawing.Container", "A1: Drawing.Container", "A1 == Drawing.Marker"],
            ["A: Drawing.Container", "B: Drawing.Container"],
            ["A: Drawing.Container"],
        ])
        try #require(library.source.skippedRecords.count == 1)
        #expect(library.source.skippedRecords[0].section == "__swift4_proto")
        #expect(library.source.skippedRecords[0].reason.contains("parameter 1"))
        // The name in a constraint is no sign of reflection.
        #expect(library.source.unrecordedFacts == [.everySwift4_2File, .someGenericRequirements, .associatedTypeWitnesses])
    }

    // MARK: - Witnesses

    @Test("A witness table is found however the conformance leads to it, and begins with the conformance")
    func witnessTables() throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift4_2Library: "WitnessTables",
            types: ["Point"],
            conformances: ["Table", "Instantiating", "Conditional", "Returning"],
            records: [
                Assembly.module("Module", name: "Drawing"),
                Assembly.structure("Point", name: "Point", parent: "Module"),
                Assembly.conformance("Table", of: .descriptor("Point"), to: Assembly.reference(to: "Container"), witnessTable: .table("Table_table")),
                Assembly.conformance("Instantiating", of: .descriptor("Point"), to: Assembly.reference(to: "Container"), witnessTable: .function("Instantiating_function")),
                Assembly.conformance("Conditional", of: .descriptor("Point"), to: Assembly.reference(to: "Container"), witnessTable: .conditionalFunction("Conditional_function")),
                Assembly.conformance("Returning", of: .descriptor("Point"), to: Assembly.reference(to: "Container"), witnessTable: .function("Returning_function")),
                Assembly.witnessTableFunction("Instantiating_function", .instantiating("Instantiating_record")),
                Assembly.witnessTableFunction("Conditional_function", .instantiatingWithArguments("Conditional_record")),
                Assembly.witnessTableFunction("Returning_function", .returning("Returning_table")),
                Assembly.genericWitnessTable("Instantiating_record", witnessTable: "Instantiating_table"),
                Assembly.genericWitnessTable("Conditional_record", witnessTable: "Conditional_table"),
            ],
            data: [Assembly.protocol("Container", mangledName: "$S7Drawing9ContainerP", requirementKinds: [1])]
                + ["Table", "Instantiating", "Conditional", "Returning"].map { Assembly.witnessTable("\($0)_table", conformance: $0) }
        ))
        let conformances = try library.conformances
        try #require(conformances.count == 4)
        for (conformance, symbol) in zip(conformances, ["Table", "Instantiating", "Conditional", "Returning"]) {
            let witnessTable = try #require(conformance.witnessTablePattern)
            #expect(try witnessTable.offset == library.offset(ofSymbol: "_\(symbol)_table"))
            #expect(try witnessTable.descriptor.resolve(in: library.context).offset == conformance.descriptor.offset)
        }
        #expect(library.source.skippedRecords.isEmpty)
        #expect(library.source.unrecordedFacts == [.everySwift4_2File, .associatedTypeWitnesses])
    }

    @Test("A conformance whose witness table is nowhere to be found stays, without one, and says so")
    func missingWitnessTables() throws {
        let unknownWitnessTables = ["Unknown", "Another", "Damaged", "Unaligned"]
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift4_2Library: "MissingWitnessTables",
            types: ["Point"],
            conformances: unknownWitnessTables + ["Returning"],
            records: [
                Assembly.module("Module", name: "Drawing"),
                Assembly.structure("Point", name: "Point", parent: "Module"),
            ] + (unknownWitnessTables + ["Returning"]).map {
                Assembly.conformance($0, of: .descriptor("Point"), to: Assembly.reference(to: "Container"), witnessTable: .function("\($0)_function"))
            } + [
                Assembly.witnessTableFunction("Unknown_function", .unknown),
                // The table of the conformance after it.
                Assembly.witnessTableFunction("Another_function", .returning("Returning_table")),
                // The bytes of another record are no reference to a table.
                Assembly.witnessTableFunction("Damaged_function", .instantiating("Damaged_record")),
                "\"_Damaged_record\":\n.long 0\n.long 0\n.long 0x40000000",
                Assembly.witnessTableFunction("Unaligned_function", .returning("Unaligned_table")),
                Assembly.witnessTableFunction("Returning_function", .returning("Returning_table")),
            ],
            data: [
                Assembly.protocol("Container", mangledName: "$S7Drawing9ContainerP"),
                Assembly.witnessTable("Returning_table", conformance: "Returning"),
                ".space 4\n\"_Unaligned_table\":\n.long 0\n.long 0",
            ]
        ))
        #expect(try library.conformanceDescriptions == Array(repeating: "Drawing.Point: Drawing.Container", count: 5))
        #expect(try library.conformances.map(\.descriptor.layout.witnessTablePattern.isNull) == [true, true, true, true, false])
        #expect(try library.conformances[4].witnessTablePattern?.offset == library.offset(ofSymbol: "_Returning_table"))
        #expect(library.source.unrecordedFacts == [.everySwift4_2File, .conformanceWitnesses, .associatedTypeWitnesses])
        #expect(try library.skippedAddresses(of: "__swift4_proto") == unknownWitnessTables.map { try library.originalFile.symbolAddress("_\($0)") })
        #expect(library.source.skippedRecords.count == unknownWitnessTables.count)
    }

    /// The witness table of such a conformance has no place for them: which
    /// places it has is up to the other image.
    @Test("The witnesses of another image's resilient protocol follow the conformance")
    func resilientWitnesses() throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift4_2Library: "ResilientWitnesses",
            types: ["Store"],
            conformances: ["Resilient", "Damaged"],
            records: [
                Assembly.module("Module", name: "Drawing"),
                Assembly.structure("Store", name: "Store", parent: "Module", genericSignature: .init(parameterCount: 1)),
                // Behind everything else a conformance can have.
                Assembly.conformance("Resilient", of: .descriptor("Store"), to: Assembly.reference(to: "Element_slot", flags: 1), witnessTable: .conditionalFunction("Resilient_function"), retroactiveIn: Assembly.reference(to: "Module"), conditionalRequirements: [
                    .conformance(of: Assembly.Requirement.parameter(0), toProtocolInSlot: "Element_slot"),
                ]),
                Assembly.conformance("Damaged", of: .descriptor("Store"), to: Assembly.reference(to: "Element_slot", flags: 1), witnessTable: .function("Damaged_function")),
                Assembly.witnessTableFunction("Resilient_function", .instantiatingWithArguments("Resilient_record")),
                Assembly.genericWitnessTable("Resilient_record", witnessTable: "Resilient_table", resilientWitnesses: "Resilient_witnesses"),
                Assembly.resilientWitnesses("Resilient_witnesses", [("First_slot", "legacy_fixture_function"), ("Second_slot", nil)]),
                Assembly.witnessTableFunction("Damaged_function", .instantiating("Damaged_record")),
                Assembly.genericWitnessTable("Damaged_record", witnessTable: "Damaged_table", resilientWitnesses: "Damaged_witnesses"),
                Assembly.resilientWitnesses("Damaged_witnesses", claimedCount: 0x1000_0000, [("First_slot", "legacy_fixture_function")]),
            ],
            data: [
                Assembly.slot("Element_slot", target: "$S5Other7ElementMp"),
                Assembly.slot("First_slot", target: "$S5Other7ElementP5firstyyFTj"),
                Assembly.slot("Second_slot", target: "$S5Other7ElementP6secondyyFTj"),
                Assembly.witnessTable("Resilient_table", conformance: "Resilient"),
                Assembly.witnessTable("Damaged_table", conformance: "Damaged"),
            ],
            undefinedSymbols: ["$S5Other7ElementMp", "$S5Other7ElementP5firstyyFTj", "$S5Other7ElementP6secondyyFTj"]
        ))
        let conformances = try library.conformances
        try #require(conformances.count == 2)
        let resilient = conformances[0]
        #expect(resilient.flags.isRetroactive)
        #expect(try library.descriptions(of: resilient.conditionalRequirements) == ["A: _$S5Other7ElementMp"])
        #expect(try resilient.resilientWitnesses.map { try $0.requirement(in: library.context)?.symbol?.name } == [
            "_$S5Other7ElementP5firstyyFTj",
            "_$S5Other7ElementP6secondyyFTj",
        ])
        #expect(try resilient.resilientWitnesses.map { try $0.implementationAddress(in: library.context) } == [library.offset(ofSymbol: "_legacy_fixture_function"), nil])

        #expect(try conformances[1].witnessTablePattern?.offset == library.offset(ofSymbol: "_Damaged_table"))
        #expect(conformances[1].resilientWitnesses.isEmpty)
        #expect(try library.skippedAddresses(of: "__swift4_proto") == [library.originalFile.symbolAddress("_Damaged")])
        #expect(library.source.unrecordedFacts == [.everySwift4_2File, .conformanceWitnesses, .associatedTypeWitnesses])
    }

    // MARK: - Damaged records

    @Test("A conformance that cannot be read costs that conformance; its neighbors stay")
    func damagedConformances() throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift4_2Library: "DamagedConformances",
            types: ["Point"],
            conformances: ["First", ".long 0x40000000", "Unknown_reference", "Unreadable_type", "Module_as_type", "ObjectiveC", "Unreadable_protocol", "Last"],
            records: [
                Assembly.module("Module", name: "Drawing"),
                Assembly.structure("Point", name: "Point", parent: "Module"),
                // 5 is no kind of context.
                "\"_Unknown_kind\":\n.long 5\n.long 0",
                Assembly.conformance("First", of: .descriptor("Point"), to: Assembly.reference(to: "Container"), witnessTable: .table("First_table")),
                Assembly.conformance("Unknown_reference", of: .init(kind: 5, symbol: "Point"), to: Assembly.reference(to: "Container"), witnessTable: .table("First_table")),
                Assembly.conformance("Unreadable_type", of: .descriptor("Unknown_kind"), to: Assembly.reference(to: "Container"), witnessTable: .table("First_table")),
                Assembly.conformance("Module_as_type", of: .descriptor("Module"), to: Assembly.reference(to: "Container"), witnessTable: .table("First_table")),
                Assembly.conformance("ObjectiveC", of: .descriptor("Point"), to: Assembly.reference(to: "NSCopying_slot", flags: 1), witnessTable: .table("First_table")),
                Assembly.conformance("Unreadable_protocol", of: .descriptor("Point"), to: Assembly.reference(to: "Damaged_protocol"), witnessTable: .table("First_table")),
                Assembly.conformance("Last", of: .descriptor("Point"), to: Assembly.reference(to: "Container"), witnessTable: .table("Last_table")),
            ],
            data: [
                Assembly.protocol("Container", mangledName: "$S7Drawing9ContainerP"),
                Assembly.protocol("Damaged_protocol", mangledName: "$S7Drawing7DamagedP", requirementKinds: [9]),
                Assembly.slot("NSCopying_slot", target: "OBJC_PROTOCOL_$_NSCopying"),
                Assembly.witnessTable("First_table", conformance: "First"),
                Assembly.witnessTable("Last_table", conformance: "Last"),
            ],
            undefinedSymbols: ["OBJC_PROTOCOL_$_NSCopying"]
        ))
        #expect(try library.conformanceDescriptions == Array(repeating: "Drawing.Point: Drawing.Container", count: 2))
        #expect(try library.conformances.map { $0.witnessTablePattern?.offset } == [
            library.offset(ofSymbol: "_First_table"),
            library.offset(ofSymbol: "_Last_table"),
        ])
        let listAddress = try library.originalFile.sectionAddress("__swift4_proto")
        let unreadableRecords = try [listAddress + 4]
            + ["_Unknown_reference", "_Unreadable_type", "_Module_as_type", "_ObjectiveC", "_Unreadable_protocol", "_Unknown_kind"].map { try library.originalFile.symbolAddress($0) }
        #expect(Set(library.skippedAddresses(of: "__swift4_proto")) == Set(unreadableRecords))
        #expect(library.source.skippedRecords.count == unreadableRecords.count)
        #expect(library.source.unrecordedFacts == [.everySwift4_2File, .associatedTypeWitnesses])
    }
}
