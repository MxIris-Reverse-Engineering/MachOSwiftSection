import Foundation
@testable import LegacySwiftMetadata
import MachOBase
import MachOKit
import MachOSwiftSection
import SwiftSectionFixtureSupport
import Testing

private typealias Assembly = Swift4_2Assembly

@Suite
struct Swift4_2GenericTests {
    private static let privateDiscriminator = "_0123456789ABCDEF0123456789ABCDEF"

    // MARK: - Constraints

    @Test("A generic type has its parameters and every kind of constraint")
    func constraints() throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift4_2Library: "Constraints",
            types: ["Store"],
            records: [
                Assembly.module("Module", name: "Drawing"),
                Assembly.class("Base", name: "Base", parent: "Module"),
                Assembly.structure("Store", name: "Store", parent: "Module", genericSignature: .init(
                    parameterCount: 2,
                    requirements: [
                        .conformance(of: Assembly.Requirement.parameter(0), toProtocolAt: "Container"),
                        .conformance(of: Assembly.Requirement.parameter(0), toProtocolInSlot: "Hidden_slot"),
                        .conformance(of: Assembly.Requirement.parameter(0), toProtocolInSlot: "NSCopying_slot", hasWitnessTable: false),
                        .superclass(of: Assembly.Requirement.parameter(0), name: "Base_type"),
                        .anyObject(Assembly.Requirement.parameter(0)),
                        .conformance(of: Assembly.Requirement.associatedType(path: "First_item"), toProtocolInSlot: "Other_slot"),
                        .conformance(of: Assembly.Requirement.associatedType(path: "Second_item"), toProtocolAt: "Container"),
                        .sameType(Assembly.Requirement.parameter(1), name: "Int_type"),
                    ],
                    instantiationCache: "Store_cache",
                    instantiationPattern: "Store_pattern"
                )),
                Assembly.associatedTypePath("First_item", parameterIndex: 0, protocolReference: Assembly.reference(to: "Container"), requirementIndex: 1),
                Assembly.associatedTypePath("Second_item", parameterIndex: 1, protocolReference: Assembly.reference(to: "Container"), requirementIndex: 2),
                "\"_Store_pattern\":\n.long 0",
            ],
            names: [
                Assembly.symbolicName("Base_type", context: "Base"),
                Assembly.string("Int_type", "Si"),
            ],
            data: [
                Assembly.protocol("Container", mangledName: "$S7Drawing9ContainerP", requirementKinds: [1, 6, 6], associatedTypeNames: "Item Key"),
                Assembly.protocol("Hidden", mangledName: "$S7Drawing6Hidden33\(Self.privateDiscriminator)LLP"),
                Assembly.slot("Hidden_slot", target: "Hidden"),
                Assembly.slot("Other_slot", target: "$S5Other7ElementMp"),
                Assembly.slot("NSCopying_slot", target: "OBJC_PROTOCOL_$_NSCopying"),
                "\"_Store_cache\":\n.quad 0",
            ],
            undefinedSymbols: ["$S5Other7ElementMp", "OBJC_PROTOCOL_$_NSCopying"]
        ))

        #expect(library.source.skippedRecords.isEmpty)
        let store = try library.type(named: "Drawing.Store")
        #expect(try library.requirements(of: store) == [
            "A: Drawing.Container",
            "A: Drawing.(Hidden in \(Self.privateDiscriminator))",
            "A: _OBJC_PROTOCOL_$_NSCopying",
            "A : Drawing.Base",
            "A: AnyObject",
            "A.Item: _$S5Other7ElementMp",
            "B.Key: Drawing.Container",
            "B == Swift.Int",
        ])
        let signature = try library.genericContext(of: store)
        #expect(signature.parameters.map(\.hasKeyArgument) == [true, true])
        // Two parameters and the four witness tables, which 4.2 counts apart.
        #expect(signature.header.numKeyArguments == 6)
        #expect(signature.requirements.map { $0.flags.contains(.hasKeyArgument) } == [true, true, false, false, false, true, true, false])

        let typeSignature = try #require(try store.typeContextDescriptorWrapper.typeGenericContext(in: library.context))
        #expect(try typeSignature.header.resolvedDirectOffset(from: \.instantiationCache, in: library.machOFile) == library.offset(ofSymbol: "_Store_cache"))
        #expect(try typeSignature.header.resolvedDirectOffset(from: \.defaultInstantiationPattern, in: library.machOFile) == library.offset(ofSymbol: "_Store_pattern"))
    }

    // MARK: - Nested types

    /// `Store<A, B>`, `Store.Plain`, `Store.Plain.Inner<C>`, and in an
    /// extension of that, `Deep<D>`.
    @Test("A parameter of a nested type has the depth of the type declaring it")
    func nestedParameters() throws {
        func container(_ parameterIndex: Int) -> Assembly.Requirement {
            .conformance(of: Assembly.Requirement.parameter(parameterIndex), toProtocolAt: "Container")
        }
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift4_2Library: "NestedParameters",
            types: ["Store", "Plain", "Inner", "Deep"],
            records: [
                Assembly.module("Module", name: "Drawing"),
                Assembly.structure("Store", name: "Store", parent: "Module", genericSignature: .init(parameterCount: 2, requirements: [container(1)])),
                Assembly.structure("Plain", name: "Plain", parent: "Store", genericSignature: .init(parameterCount: 2, requirements: [container(1)])),
                Assembly.structure("Inner", name: "Inner", parent: "Plain", genericSignature: .init(parameterCount: 3, requirements: [container(1), container(2)])),
                Assembly.extensionContext("Extension", module: "Module", extendedTypeName: "Inner_in_parameters", genericSignature: .init(parameterCount: 3, requirements: [container(1), container(2)])),
                Assembly.structure("Deep", name: "Deep", parent: "Extension", genericSignature: .init(parameterCount: 4, requirements: [container(1), container(2), container(3)])),
            ],
            names: [Assembly.symbolicName("Inner_in_parameters", context: "Inner", suffix: "yxq__qd__G")],
            data: [Assembly.protocol("Container", mangledName: "$S7Drawing9ContainerP")]
        ))
        try #require(library.types.count == 4)
        #expect(library.source.skippedRecords.isEmpty)
        #expect(try library.requirements(of: library.types[1]) == ["B: Drawing.Container"])
        #expect(try library.requirements(of: library.types[2]) == ["B: Drawing.Container", "A1: Drawing.Container"])
        #expect(try library.requirements(of: library.types[3]) == ["B: Drawing.Container", "A1: Drawing.Container", "A2: Drawing.Container"])
        #expect(try library.genericContext(of: library.types[2]).currentParameters.count == 1)
    }

    @Test("A parameter is spelled by its depth and its place there", arguments: [
        ([1], 0, [], "x"),
        ([3], 1, [], "q_"),
        ([3], 2, [], "q0_"),
        ([1, 3], 1, [], "qd__"),
        ([1, 3], 2, [], "qd_0_"),
        ([1, 2, 3], 2, [], "qd0__"),
        // Contexts that declare no parameter of their own count once.
        ([2, 2, 3, 0], 2, [], "qd__"),
        ([2], 0, ["Item"], "4ItemQz"),
        ([2], 1, ["Item"], "4ItemQy_"),
        ([1, 2], 1, ["Item"], "4ItemQyd__"),
        ([1], 0, ["Item", "Key"], "4Item_3KeyQZ"),
        ([2], 1, ["Item", "Key", "Value"], "4Item_3Key5ValueQY_"),
        ([2], 2, [], nil),
        ([], 0, [], nil),
        ([1], 0, ["\u{E9}l\u{E9}ment"], nil),
    ] as [([Int], Int, [String], String?)])
    func parameterSpelling(cumulativeParameterCounts: [Int], parameterIndex: Int, associatedTypeNames: [String], mangledName: String?) {
        let mangling = GenericParameterMangling(cumulativeParameterCounts: cumulativeParameterCounts)
        #expect(mangling.mangledName(ofParameterAt: parameterIndex, associatedTypeNames: associatedTypeNames) == mangledName)
    }

    // MARK: - Associated types of other images' protocols

    private struct Dependencies: LegacyDependencyProvider {
        let images: [String: LegacyImage]

        func image(installedAt installPath: String) -> LegacyImage? {
            images[installPath]
        }
    }

    private static func externalAssociatedTypeFixture() throws -> LegacyMetadataFixture {
        try LegacyMetadataFixture(
            swift4_2Library: "ExternalAssociatedType",
            types: ["Store"],
            records: [
                Assembly.module("Module", name: "Drawing"),
                Assembly.structure("Store", name: "Store", parent: "Module", genericSignature: .init(parameterCount: 1, requirements: [
                    .conformance(of: Assembly.Requirement.parameter(0), toProtocolInSlot: "Sequence_slot"),
                    .conformance(of: Assembly.Requirement.associatedType(path: "Element"), toProtocolAt: "Container"),
                    .anyObject(Assembly.Requirement.parameter(0)),
                ])),
                Assembly.associatedTypePath("Element", parameterIndex: 0, protocolReference: Assembly.reference(to: "Sequence_slot", flags: 1), requirementIndex: 0),
            ],
            data: [
                Assembly.protocol("Container", mangledName: "$S7Drawing9ContainerP"),
                Assembly.slot("Sequence_slot", target: "$S5Other8SequenceMp"),
            ],
            linkerArguments: [otherLibrary().libraryURL().path]
        )
    }

    private static func otherLibrary() -> LegacyMetadataFixture {
        LegacyMetadataFixture(
            swift4_2Library: "OtherLibrary",
            types: [".long 0"],
            records: [Assembly.module("Module", name: "Other")],
            data: [Assembly.protocol("$S5Other8SequenceMp", mangledName: "$S5Other8SequenceP", requirementKinds: [6], associatedTypeNames: "Element", isExported: true)]
        )
    }

    @Test("A constraint whose associated type nobody can name is left out and reported")
    func unnamedAssociatedType() throws {
        let library = try UpgradedLibrary(Self.externalAssociatedTypeFixture())
        #expect(try library.requirements(of: library.type(named: "Drawing.Store")) == ["A: _$S5Other8SequenceMp", "A: AnyObject"])
        try #require(library.source.skippedRecords.count == 1)
        #expect(library.source.skippedRecords[0].section == "__swift4_types")
        #expect(library.source.skippedRecords[0].reason.contains("_$S5Other8SequenceMp"))
    }

    @Test("An associated type takes its name from the image declaring its protocol")
    func associatedTypeOfOtherImage() throws {
        let otherImage = try LegacyImage(Self.otherLibrary().machOFile())
        let library = try UpgradedLibrary(Self.externalAssociatedTypeFixture(), dependencies: Dependencies(images: ["@rpath/libOtherLibrary.dylib": otherImage]))
        #expect(try library.requirements(of: library.type(named: "Drawing.Store")) == [
            "A: _$S5Other8SequenceMp",
            "A.Element: Drawing.Container",
            "A: AnyObject",
        ])
        #expect(library.source.skippedRecords.isEmpty)
    }
}
