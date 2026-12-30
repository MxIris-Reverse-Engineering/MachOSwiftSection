import Foundation
@testable import LegacySwiftMetadata
import MachOBase
import MachOKit
import MachOSwiftSection
import SwiftSectionFixtureSupport
import Testing

private typealias Assembly = Swift4_2Assembly

/// Swift 4.2 puts the anonymous context around a private type into the module,
/// whatever the type is declared in.
@Suite
struct Swift4_2PrivateTypeTests {
    private static let firstDiscriminator = "_0123456789ABCDEF0123456789ABCDEF"
    private static let secondDiscriminator = "_FEDCBA9876543210FEDCBA9876543210"

    /// `metadata` are the symbols of ``Swift4_2Assembly/classMetadata(_:descriptor:runtimeName:)``.
    private static func classList(_ metadata: String...) -> LegacyMetadataFixture.Section {
        // In a segment of its own: the linker reads the class list of `__DATA`,
        // and these are no classes it would take.
        LegacyMetadataFixture.Section("__LEGACY,__objc_classlist", metadata.map { Assembly.slot("\($0)_list_entry", target: $0) }.joined(separator: "\n"))
    }

    // MARK: - Objective-C names

    @Test("The Objective-C name of a class says what the class is declared in")
    func objectiveCNames() throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift4_2Library: "PrivateClasses",
            types: ["Canvas", "Layer", "Secret", "Token"],
            records: [
                Assembly.module("Module", name: "Drawing"),
                Assembly.class("Canvas", name: "Canvas", parent: "Module"),
                Assembly.anonymousContext("Layer_context", parent: "Module"),
                Assembly.class("Layer", name: "Layer", parent: "Layer_context"),
                Assembly.anonymousContext("Secret_context", parent: "Module"),
                Assembly.class("Secret", name: "Secret", parent: "Secret_context"),
                // Declared in the method Canvas.draw().
                Assembly.anonymousContext("Token_context", parent: "Module"),
                Assembly.class("Token", name: "Token", parent: "Token_context"),
            ],
            data: [
                Assembly.classMetadata("Layer_metadata", descriptor: "Layer", runtimeName: "_TtCC7Drawing6CanvasP33\(Self.firstDiscriminator)5Layer"),
                Assembly.classMetadata("Secret_metadata", descriptor: "Secret", runtimeName: "_TtC7DrawingP33\(Self.firstDiscriminator)6Secret"),
                Assembly.classMetadata("Token_metadata", descriptor: "Token", runtimeName: "_TtCFC7Drawing6Canvas4drawFT_T_L_5Token"),
            ]
        ).adding(Self.classList("Layer_metadata", "Secret_metadata", "Token_metadata")))

        #expect(try library.typeNames == [
            "Drawing.Canvas",
            "Drawing.Canvas.Layer",
            "Drawing.Secret",
            library.positionName(of: "Token", in: "Drawing.Canvas", anonymousContext: "Token_context"),
        ])
        #expect(library.source.skippedRecords.isEmpty)
        #expect(!library.source.unrecordedFacts.contains(.enclosingTypes))

        let layerContext = try #require(try library.parent(of: library.types[1]).anonymousContextDescriptor)
        let enclosingType = try #require(try layerContext.parent(in: library.context)?.resolved)
        #expect(enclosingType.contextDescriptor.offset == library.types[0].contextDescriptorWrapper.contextDescriptor.offset)

        // The metadata still leads to the class.
        let metadata: ClassMetadataObjCInterop = try library.machOFile.readWrapperElement(offset: library.offset(ofSymbol: "_Layer_metadata"))
        #expect(try metadata.descriptor.resolve(in: library.context)?.offset == library.types[1].contextDescriptorWrapper.contextDescriptor.offset)
    }

    @Test("Private classes of one name in two files of a module keep apart by their discriminators")
    func classesOfOneName() throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift4_2Library: "PrivateClassesOfOneName",
            types: ["First", "Second", "Other"],
            records: [
                Assembly.module("Module", name: "Drawing"),
                Assembly.anonymousContext("First_context", parent: "Module"),
                Assembly.class("First", name: "Proxy", parent: "First_context"),
                Assembly.anonymousContext("Second_context", parent: "Module"),
                Assembly.class("Second", name: "Proxy", parent: "Second_context"),
                Assembly.anonymousContext("Other_context", parent: "Module"),
                Assembly.class("Other", name: "Handler", parent: "Other_context"),
            ],
            data: [
                Assembly.classMetadata("First_metadata", descriptor: "First", runtimeName: "_TtC7DrawingP33\(Self.firstDiscriminator)5Proxy"),
                Assembly.classMetadata("Second_metadata", descriptor: "Second", runtimeName: "_TtC7DrawingP33\(Self.secondDiscriminator)5Proxy"),
                Assembly.classMetadata("Other_metadata", descriptor: "Other", runtimeName: "_TtC7DrawingP33\(Self.secondDiscriminator)7Handler"),
            ]
        ).adding(Self.classList("First_metadata", "Second_metadata", "Other_metadata")))

        #expect(try library.typeNames == [
            "Drawing.(Proxy in \(Self.firstDiscriminator))",
            "Drawing.(Proxy in \(Self.secondDiscriminator))",
            // As a Swift 5 file without symbols has it.
            "Drawing.Handler",
        ])
        #expect(!library.source.unrecordedFacts.contains(.enclosingTypes))
    }

    // MARK: - Generic arguments

    @Test("The generic arguments of the types around it tell what a private type is declared in")
    func genericArguments() throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift4_2Library: "PrivateTypesInGenericTypes",
            types: ["Seal", "State", "Resolution", "Cache", "Node"],
            records: [
                Assembly.module("Module", name: "Drawing"),
                Assembly.structure("Seal", name: "Seal", parent: "Module", fieldCount: 2, genericSignature: .init(parameterCount: 1)),
                // Without a parameter of its own.
                Assembly.anonymousContext("State_context", parent: "Module"),
                Assembly.structure("State", name: "State", parent: "State_context", genericSignature: .init(parameterCount: 1)),
                // With one, and only mentioned inside another type.
                Assembly.anonymousContext("Resolution_context", parent: "Module"),
                Assembly.structure("Resolution", name: "Resolution", parent: "Resolution_context", genericSignature: .init(
                    parameterCount: 2,
                    requirements: [.conformance(of: Assembly.Requirement.parameter(1), toProtocolAt: "Container")]
                )),
                Assembly.structure("Cache", name: "Cache", parent: "Module", fieldCount: 1, genericSignature: .init(parameterCount: 2)),
                // Two parameters of its own, not one each at two levels.
                Assembly.anonymousContext("Node_context", parent: "Module"),
                Assembly.structure("Node", name: "Node", parent: "Node_context", genericSignature: .init(parameterCount: 2)),
            ],
            names: [
                Assembly.symbolicName("Seal_type", context: "Seal"),
                Assembly.symbolicName("Cache_type", context: "Cache"),
                Assembly.symbolicName("State_in_Seal", context: "State", suffix: "yx_G"),
                Assembly.symbolicName("Resolutions_in_Seal", prefix: "Say", context: "Resolution", suffix: "yx_xGG"),
                Assembly.symbolicName("Node_in_parameters", context: "Node", suffix: "yxq_G"),
                Assembly.fieldNames("state", "resolutions", "head"),
            ],
            fields: [
                Assembly.fieldDescriptor("Seal_fields", typeName: "Seal_type", fields: [
                    .init(name: "state", typeName: "State_in_Seal"),
                    .init(name: "resolutions", typeName: "Resolutions_in_Seal"),
                ]),
                Assembly.fieldDescriptor("Cache_fields", typeName: "Cache_type", fields: [.init(name: "head", typeName: "Node_in_parameters")]),
            ],
            data: [Assembly.protocol("Container", mangledName: "$S7Drawing9ContainerP")]
        ))

        let nodeName = try library.positionName(of: "Node", in: "Drawing", anonymousContext: "Node_context")
        #expect(try library.typeNames == ["Drawing.Seal", "Drawing.Seal.State", "Drawing.Seal.Resolution", "Drawing.Cache", nodeName])
        #expect(try library.fields(of: library.types[0]) == [
            "let state: Drawing.Seal<A>.State",
            "let resolutions: Swift.Array<Drawing.Seal<A>.Resolution<A>>",
        ])
        #expect(try library.fields(of: library.types[3]) == ["let head: \(nodeName)<A, B>"])
        // Its own parameter is one level below that of Seal.
        #expect(try library.requirements(of: library.types[2]) == ["A1: Drawing.Container"])
        #expect(library.source.skippedRecords.isEmpty)
        #expect(library.source.unrecordedFacts == [.methodOverrides, .associatedTypeConstraints, .enclosingTypes])
    }

    @Test("A property of a private type tells of another one, once the first is placed")
    func genericArgumentsInPrivateTypes() throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift4_2Library: "PrivateTypesInPrivateTypes",
            types: ["Entry", "Stack", "Session"],
            records: [
                Assembly.module("Module", name: "Drawing"),
                Assembly.anonymousContext("Entry_context", parent: "Module"),
                Assembly.structure("Entry", name: "Entry", parent: "Entry_context", genericSignature: .init(parameterCount: 1)),
                Assembly.structure("Stack", name: "Stack", parent: "Module", fieldCount: 1, genericSignature: .init(parameterCount: 1)),
                Assembly.anonymousContext("Session_context", parent: "Module"),
                Assembly.structure("Session", name: "Session", parent: "Session_context", fieldCount: 1, genericSignature: .init(parameterCount: 1)),
            ],
            names: [
                Assembly.symbolicName("Stack_type", context: "Stack"),
                Assembly.symbolicName("Session_type", context: "Session"),
                Assembly.symbolicName("Session_in_Stack", context: "Session", suffix: "yx_G"),
                Assembly.symbolicName("Entry_in_Stack", context: "Entry", suffix: "yx_G"),
                Assembly.fieldNames("session", "entry"),
            ],
            fields: [
                Assembly.fieldDescriptor("Session_fields", typeName: "Session_type", fields: [.init(name: "entry", typeName: "Entry_in_Stack")]),
                Assembly.fieldDescriptor("Stack_fields", typeName: "Stack_type", fields: [.init(name: "session", typeName: "Session_in_Stack")]),
            ]
        ))
        #expect(try library.typeNames == ["Drawing.Stack.Entry", "Drawing.Stack", "Drawing.Stack.Session"])
        #expect(try library.fields(of: library.types[2]) == ["let entry: Drawing.Stack<A>.Entry"])
        #expect(library.source.unrecordedFacts == [.methodOverrides, .associatedTypeConstraints])
    }

    /// `First<A>` and `Second<A>`, which both have a property of the type
    /// `<State>yx_G`: one of them `State`'s own surroundings, or neither.
    private static func contradictingFixture(name: String, stateRuntimeName: String?) -> LegacyMetadataFixture {
        LegacyMetadataFixture(
            swift4_2Library: name,
            types: ["First", "Second", "State"],
            records: [
                Assembly.module("Module", name: "Drawing"),
                Assembly.class("First", name: "First", parent: "Module", fieldCount: 1, genericSignature: .init(parameterCount: 1)),
                Assembly.class("Second", name: "Second", parent: "Module", fieldCount: 2, genericSignature: .init(parameterCount: 1)),
                Assembly.anonymousContext("State_context", parent: "Module"),
                Assembly.class("State", name: "State", parent: "State_context", genericSignature: .init(parameterCount: 1)),
            ],
            names: [
                Assembly.symbolicName("First_type", context: "First"),
                Assembly.symbolicName("Second_type", context: "Second"),
                Assembly.symbolicName("State_in_parameters", context: "State", suffix: "yx_G"),
                Assembly.string("Int_type", "Si"),
                Assembly.fieldNames("state", "count"),
            ],
            fields: [
                Assembly.fieldDescriptor("First_fields", typeName: "First_type", kind: 1, fields: [.init(name: "state", typeName: "State_in_parameters")]),
                Assembly.fieldDescriptor("Second_fields", typeName: "Second_type", kind: 1, fields: [
                    .init(name: "state", typeName: "State_in_parameters"),
                    .init(name: "count", typeName: "Int_type"),
                ]),
            ],
            data: stateRuntimeName.map { [Assembly.classMetadata("State_metadata", descriptor: "State", runtimeName: $0)] } ?? []
        )
    }

    @Test("Two types that could each be around a private one leave it unplaced, and cost the properties naming it")
    func contradictingArguments() throws {
        let library = try UpgradedLibrary(Self.contradictingFixture(name: "ContradictingArguments", stateRuntimeName: nil))
        #expect(try library.typeNames == [
            "Drawing.First",
            "Drawing.Second",
            library.positionName(of: "State", in: "Drawing", anonymousContext: "State_context"),
        ])
        // The arguments of a type nobody knows cannot be read.
        #expect(try library.fields(of: library.types[0]) == ["let state"])
        #expect(try library.fields(of: library.types[1]) == ["let state", "let count: Swift.Int"])
        #expect(library.skippedAddresses(of: "__swift4_fieldmd").count == 2)
        #expect(library.source.unrecordedFacts == [.methodOverrides, .associatedTypeConstraints, .enclosingTypes])
    }

    @Test("The Objective-C name goes before what generic arguments tell")
    func objectiveCNameBeforeArguments() throws {
        let fixture = Self.contradictingFixture(name: "ObjectiveCNameBeforeArguments", stateRuntimeName: "_TtCC7Drawing5FirstP33\(Self.firstDiscriminator)5State")
        let library = try UpgradedLibrary(fixture.adding(Self.classList("State_metadata")))
        #expect(try library.typeNames == ["Drawing.First", "Drawing.Second", "Drawing.First.State"])
        #expect(try library.fields(of: library.types[1]) == ["let state: Drawing.First<A>.State", "let count: Swift.Int"])
        #expect(library.source.skippedRecords.isEmpty)
        #expect(!library.source.unrecordedFacts.contains(.enclosingTypes))
    }

    // MARK: - Neither

    @Test("Private types nothing tells of are named after their place in the original file")
    func unrecordedSurroundings() throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift4_2Library: "UnrecordedSurroundings",
            types: ["First", "Second", "Nested"],
            records: [
                Assembly.module("Module", name: "Drawing"),
                Assembly.anonymousContext("First_context", parent: "Module"),
                Assembly.enumeration("First", name: "CodingKeys", parent: "First_context", payloadCaseCount: 0, emptyCaseCount: 1),
                Assembly.anonymousContext("Second_context", parent: "Module"),
                Assembly.enumeration("Second", name: "CodingKeys", parent: "Second_context", payloadCaseCount: 0, emptyCaseCount: 2),
                Assembly.structure("Nested", name: "Nested", parent: "Second"),
            ]
        ))
        let secondName = try library.positionName(of: "CodingKeys", in: "Drawing", anonymousContext: "Second_context")
        #expect(try library.typeNames == [
            library.positionName(of: "CodingKeys", in: "Drawing", anonymousContext: "First_context"),
            secondName,
            "\(secondName).Nested",
        ])
        for (type, symbol) in zip(library.types, ["_First_context", "_Second_context"]) {
            #expect(try library.parent(of: type).contextDescriptor.offset == library.offset(ofSymbol: symbol))
        }
        #expect(library.source.skippedRecords.isEmpty)
        #expect(library.source.unrecordedFacts == [.methodOverrides, .associatedTypeConstraints, .enclosingTypes])
    }
}
