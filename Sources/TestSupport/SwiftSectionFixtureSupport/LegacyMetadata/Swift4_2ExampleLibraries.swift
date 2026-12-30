#if os(macOS)

import Foundation

private typealias Assembly = Swift4_2Assembly

/// Two Swift 4.2 libraries, the second linking the first: enough declarations
/// for a request to have something to print, and the one thing a record leaves
/// to another image.
package enum Swift4_2ExampleLibraries {
    /// The module `Other`: the protocols `Sequence`, with the associated type
    /// `Element`, and `Element`.
    package static var other: LegacyMetadataFixture {
        LegacyMetadataFixture(
            swift4_2Library: "OtherLibrary",
            types: [".long 0"],
            protocols: ["$S5Other8SequenceMp", "$S5Other7ElementMp"],
            records: [Assembly.module("Module", name: "Other")],
            data: [
                Assembly.protocol("$S5Other8SequenceMp", mangledName: "$S5Other8SequenceP", requirementKinds: [6], associatedTypeNames: "Element", isExported: true),
                Assembly.protocol("$S5Other7ElementMp", mangledName: "$S5Other7ElementP", isExported: true),
            ]
        )
    }

    /// The module `Drawing`:
    ///
    ///     protocol Container {}
    ///     struct Point: Other.Element { let x: Int }
    ///     struct Store<A> where A: Other.Sequence, A.Element: Container {}
    ///
    /// `Other.Element` is resilient here. Nothing but the dispatch thunks of
    /// its requirements names the witnesses of `Point`: `first()`, and `count`
    /// and the static `limit` with a getter, a setter and a
    /// `materializeForSet` each.
    package static func drawing() throws -> LegacyMetadataFixture {
        let dispatchThunks = [
            "$S5Other7ElementP5firstyyFTj",
            "$S5Other7ElementP5countSivgTj",
            "$S5Other7ElementP5countSivsTj",
            "$S5Other7ElementP5countSivmTj",
            "$S5Other7ElementP5limitSivgZTj",
            "$S5Other7ElementP5limitSivsZTj",
            "$S5Other7ElementP5limitSivmZTj",
        ]
        let witnessSlots = dispatchThunks.indices.map { "Witness_slot_\($0)" }
        return try LegacyMetadataFixture(
            swift4_2Library: "DrawingLibrary",
            types: ["Point", "Store"],
            protocols: ["Container"],
            conformances: ["Point_element"],
            records: [
                Assembly.module("Module", name: "Drawing"),
                Assembly.structure("Point", name: "Point", parent: "Module", fieldCount: 1),
                Assembly.structure("Store", name: "Store", parent: "Module", genericSignature: .init(parameterCount: 1, requirements: [
                    .conformance(of: Assembly.Requirement.parameter(0), toProtocolInSlot: "Sequence_slot"),
                    .conformance(of: Assembly.Requirement.associatedType(path: "Element_path"), toProtocolAt: "Container"),
                ])),
                Assembly.associatedTypePath("Element_path", parameterIndex: 0, protocolReference: Assembly.reference(to: "Sequence_slot", flags: 1), requirementIndex: 0),
                Assembly.conformance("Point_element", of: .descriptor("Point"), to: Assembly.reference(to: "Element_slot", flags: 1), witnessTable: .function("Point_function")),
                Assembly.witnessTableFunction("Point_function", .instantiating("Point_record")),
                Assembly.genericWitnessTable("Point_record", witnessTable: "Point_table", resilientWitnesses: "Point_witnesses"),
                Assembly.resilientWitnesses("Point_witnesses", witnessSlots.map { (slot: $0, implementation: "legacy_fixture_function") }),
            ],
            names: [
                Assembly.symbolicName("Point_type", context: "Point"),
                Assembly.string("Int_type", "Si"),
                Assembly.fieldNames("x"),
            ],
            fields: [Assembly.fieldDescriptor("Point_fields", typeName: "Point_type", fields: [.init(name: "x", typeName: "Int_type")])],
            data: [
                Assembly.protocol("Container", mangledName: "$S7Drawing9ContainerP"),
                Assembly.slot("Sequence_slot", target: "$S5Other8SequenceMp"),
                Assembly.slot("Element_slot", target: "$S5Other7ElementMp"),
                Assembly.witnessTable("Point_table", conformance: "Point_element"),
            ] + zip(witnessSlots, dispatchThunks).map { Assembly.slot($0, target: $1) },
            undefinedSymbols: dispatchThunks,
            linkerArguments: [other.libraryURL().path]
        )
    }
}

#endif
