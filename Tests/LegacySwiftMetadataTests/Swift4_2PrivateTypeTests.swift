import Foundation
@testable import LegacySwiftMetadata
import MachOBase
import MachOKit
import MachOSwiftSection
import Semantic
import SwiftInterface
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

    // MARK: - Symbols of mangled names

    @Test("The symbol of a mangled name says what the type it refers to is declared in")
    func referenceSymbols() throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift4_2Library: "ReferenceSymbols",
            types: ["Canvas", "Layer", "First", "Second", "Keys", "Token"],
            records: [
                Assembly.module("Module", name: "Drawing"),
                Assembly.structure("Canvas", name: "Canvas", parent: "Module"),
                Assembly.anonymousContext("Layer_context", parent: "Module"),
                Assembly.structure("Layer", name: "Layer", parent: "Layer_context"),
                // Of one name in one file: only what they are in is different.
                Assembly.anonymousContext("First_context", parent: "Module"),
                Assembly.structure("First", name: "CodingKeys", parent: "First_context"),
                Assembly.anonymousContext("Second_context", parent: "Module"),
                Assembly.structure("Second", name: "CodingKeys", parent: "Second_context"),
                Assembly.anonymousContext("Keys_context", parent: "Module"),
                Assembly.structure("Keys", name: "Keys", parent: "Keys_context"),
                Assembly.anonymousContext("Token_context", parent: "Module"),
                Assembly.structure("Token", name: "Token", parent: "Token_context"),
            ],
            names: [
                Assembly.symbolicName("Layer_type", context: "Layer", compilerSymbol: Assembly.compilerSymbol(referents: "7Drawing6CanvasV5Layer33\(Self.firstDiscriminator)LLV")),
                Assembly.symbolicName("First_type", context: "First", compilerSymbol: Assembly.compilerSymbol(referents: "7Drawing6CanvasV10CodingKeys33\(Self.firstDiscriminator)LLV")),
                Assembly.symbolicName("Second_type", context: "Second", compilerSymbol: Assembly.compilerSymbol(referents: "7Drawing10CodingKeys33\(Self.firstDiscriminator)LLV")),
                Assembly.symbolicName("Keys_type", context: "Keys", compilerSymbol: Assembly.compilerSymbol(referents: "So6NSViewC7DrawingE4Keys33\(Self.firstDiscriminator)LLV")),
                // Declared in the method Canvas.draw().
                Assembly.symbolicName("Token_type", context: "Token", compilerSymbol: Assembly.compilerSymbol(referents: "7Drawing6CanvasV4drawyyF5TokenL_V")),
            ],
            fields: ["Layer", "First", "Second", "Keys", "Token"].map { Assembly.fieldDescriptor("\($0)_fields", typeName: "\($0)_type") }
        ))

        // The discriminators and the function are read from the same symbols.
        #expect(try library.typeNames == [
            "Drawing.Canvas",
            "Drawing.Canvas.(Layer in \(Self.firstDiscriminator))",
            "Drawing.Canvas.(CodingKeys in \(Self.firstDiscriminator))",
            "Drawing.(CodingKeys in \(Self.firstDiscriminator))",
            "(extension in Drawing):__C.NSView.(Keys in \(Self.firstDiscriminator))",
            "Token #1 in Drawing.Canvas.draw() -> ()",
        ])
        #expect(library.source.skippedRecords.isEmpty)
        #expect(library.source.unrecordedFacts == [.methodOverrides, .associatedTypeConstraints])

        // One anonymous context around a private type, and around that the
        // type or the extension.
        func surroundings(of type: TypeContextWrapper) throws -> ContextDescriptorWrapper {
            let anonymousContext = try #require(try library.parent(of: type).anonymousContextDescriptor)
            return try #require(try anonymousContext.parent(in: library.context)?.resolved)
        }
        let canvasOffset = library.types[0].contextDescriptorWrapper.contextDescriptor.offset
        #expect(try surroundings(of: library.types[1]).contextDescriptor.offset == canvasOffset)
        let extensionContext = try #require(try surroundings(of: library.types[4]).extensionContextDescriptor)
        #expect(try extensionContext.extendedContext(in: library.context).map { try library.print($0) } == "__C.NSView")
        #expect(try extensionContext.parent(in: library.context)?.resolved?.moduleContextDescriptor?.name(in: library.context) == "Drawing")
        // Two around a local one.
        let outerContext = try #require(try surroundings(of: library.types[5]).anonymousContextDescriptor)
        #expect(try outerContext.parent(in: library.context)?.resolved?.contextDescriptor.offset == canvasOffset)
    }

    /// `Canvas` and a private class `Secret` with a symbol on its mangled name.
    private static func secretFixture(name: String, compilerSymbol: String) -> LegacyMetadataFixture {
        LegacyMetadataFixture(
            swift4_2Library: name,
            types: ["Canvas", "Secret"],
            records: [
                Assembly.module("Module", name: "Drawing"),
                Assembly.structure("Canvas", name: "Canvas", parent: "Module"),
                Assembly.anonymousContext("Secret_context", parent: "Module"),
                Assembly.class("Secret", name: "Secret", parent: "Secret_context"),
            ],
            names: [Assembly.symbolicName("Secret_type", context: "Secret", compilerSymbol: compilerSymbol)],
            fields: [Assembly.fieldDescriptor("Secret_fields", typeName: "Secret_type", kind: 1)],
            data: [Assembly.classMetadata("Secret_metadata", descriptor: "Secret", runtimeName: "_TtC7DrawingP33\(firstDiscriminator)6Secret")]
        )
    }

    private static let untrustedSymbols: [(name: String, compilerSymbol: String)] = [
        // Another name's text in front of a type that would fit.
        ("OtherText", Assembly.compilerSymbol(text: "Say\(Assembly.referencePlaceholder)G", referents: "7Drawing6CanvasV6Secret33\(firstDiscriminator)LLC")),
        ("OtherType", Assembly.compilerSymbol(referents: "7Drawing6CanvasV5Layer33\(firstDiscriminator)LLC")),
        ("NoType", Assembly.compilerSymbol(referents: "7Drawing6CanvasV")),
        ("Unreadable", Assembly.compilerSymbol(referents: "7Drawing6CanvasV6Secret33\(firstDiscriminator)LL")),
        // A type the image has no descriptor of.
        ("OtherSurroundings", Assembly.compilerSymbol(referents: "7Drawing5ShapeV6Secret33\(firstDiscriminator)LLC")),
    ]

    @Test("A symbol that is not of the mangled name, or not of the type, is not believed", arguments: Swift4_2PrivateTypeTests.untrustedSymbols)
    func untrustedReferenceSymbols(name: String, compilerSymbol: String) throws {
        let library = try UpgradedLibrary(Self.secretFixture(name: "\(name)Symbol", compilerSymbol: compilerSymbol))
        #expect(library.source.unrecordedFacts.contains(.enclosingTypes))
        let anonymousContext = try #require(try library.parent(of: library.types[1]).anonymousContextDescriptor)
        #expect(try anonymousContext.offset == library.offset(ofSymbol: "_Secret_context"))
        let outerContext = try #require(try anonymousContext.parent(in: library.context)?.resolved?.anonymousContextDescriptor)
        #expect(try outerContext.parent(in: library.context)?.resolved?.moduleContextDescriptor?.name(in: library.context) == "Drawing")
    }

    @Test("A symbol goes before the Objective-C name, which counts where the symbol is not believed")
    func referenceSymbolBeforeObjectiveCName() throws {
        // The Objective-C name has the class at the top level.
        let nested = try UpgradedLibrary(Self.secretFixture(
            name: "SymbolBeforeObjectiveCName",
            compilerSymbol: Assembly.compilerSymbol(referents: "7Drawing6CanvasV6Secret33\(Self.firstDiscriminator)LLC")
        ).adding(Self.classList("Secret_metadata")))
        #expect(try nested.typeNames == ["Drawing.Canvas", "Drawing.Canvas.(Secret in \(Self.firstDiscriminator))"])
        #expect(!nested.source.unrecordedFacts.contains(.enclosingTypes))

        let topLevel = try UpgradedLibrary(Self.secretFixture(
            name: "ObjectiveCNameAfterSymbol",
            compilerSymbol: Assembly.compilerSymbol(referents: "7Drawing6CanvasV5Layer33\(Self.firstDiscriminator)LLC")
        ).adding(Self.classList("Secret_metadata")))
        #expect(try topLevel.typeNames == ["Drawing.Canvas", "Drawing.Secret"])
        #expect(!topLevel.source.unrecordedFacts.contains(.enclosingTypes))
    }

    /// `First<A>` has the property `<State>yx_G`, which would tell on its own.
    @Test("A symbol goes before what generic arguments tell")
    func referenceSymbolBeforeArguments() throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift4_2Library: "SymbolBeforeArguments",
            types: ["First", "Second", "State"],
            records: [
                Assembly.module("Module", name: "Drawing"),
                Assembly.structure("First", name: "First", parent: "Module", fieldCount: 1, genericSignature: .init(parameterCount: 1)),
                Assembly.structure("Second", name: "Second", parent: "Module", genericSignature: .init(parameterCount: 1)),
                Assembly.anonymousContext("State_context", parent: "Module"),
                Assembly.structure("State", name: "State", parent: "State_context", genericSignature: .init(parameterCount: 1)),
            ],
            names: [
                Assembly.symbolicName("First_type", context: "First"),
                Assembly.symbolicName("State_in_parameters", context: "State", suffix: "yx_G", compilerSymbol: Assembly.compilerSymbol(
                    text: "\(Assembly.referencePlaceholder)yx_G",
                    referents: "7Drawing6SecondV5State33\(Self.firstDiscriminator)LLV"
                )),
                Assembly.fieldNames("state"),
            ],
            fields: [Assembly.fieldDescriptor("First_fields", typeName: "First_type", fields: [.init(name: "state", typeName: "State_in_parameters")])]
        ))
        let stateName = "(State in \(Self.firstDiscriminator))"
        #expect(try library.typeNames == ["Drawing.First", "Drawing.Second", "Drawing.Second.\(stateName)"])
        #expect(try library.fields(of: library.types[0]) == ["let state: Drawing.Second<A>.\(stateName)"])
    }

    /// The second type of the tuple is spelled with a part of the first, `AC`
    /// for `Drawing.Canvas`, and means nothing on its own.
    @Test("The symbol of a mangled name with two references says nothing of what they are in")
    func symbolWithTwoReferents() throws {
        let text = "\(Assembly.referencePlaceholder)_\(Assembly.referencePlaceholder)t"
        let referents = "7Drawing6CanvasV5First33\(Self.firstDiscriminator)LLV AC6Second33\(Self.firstDiscriminator)LLV"
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift4_2Library: "SymbolWithTwoReferents",
            types: ["Canvas", "First", "Second"],
            records: [
                Assembly.module("Module", name: "Drawing"),
                Assembly.structure("Canvas", name: "Canvas", parent: "Module", fieldCount: 1),
                Assembly.anonymousContext("First_context", parent: "Module"),
                Assembly.structure("First", name: "First", parent: "First_context"),
                Assembly.anonymousContext("Second_context", parent: "Module"),
                Assembly.structure("Second", name: "Second", parent: "Second_context"),
            ],
            names: [
                Assembly.symbolicName("Canvas_type", context: "Canvas"),
                """
                "_Pair_type":
                "_\(Assembly.compilerSymbol(text: text, referents: referents))":
                .byte 1
                \(Assembly.reference(to: "First"))
                .ascii "_"
                .byte 1
                \(Assembly.reference(to: "Second"))
                .asciz "t"
                .p2align 2
                """,
                Assembly.fieldNames("pair"),
            ],
            fields: [Assembly.fieldDescriptor("Canvas_fields", typeName: "Canvas_type", fields: [.init(name: "pair", typeName: "Pair_type")])]
        ))
        #expect(library.source.unrecordedFacts.contains(.enclosingTypes))
        for (type, symbol) in zip(library.types.dropFirst(), ["_First_context", "_Second_context"]) {
            let anonymousContext = try #require(try library.parent(of: type).anonymousContextDescriptor)
            #expect(try anonymousContext.offset == library.offset(ofSymbol: symbol))
            #expect(try anonymousContext.parent(in: library.context)?.resolved?.anonymousContextDescriptor != nil)
        }
        #expect(library.source.skippedRecords.isEmpty)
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

    // MARK: - Printed

    private static func interface(of library: UpgradedLibrary) async throws -> String {
        let builder = try SwiftInterfaceBuilder(in: library.machOFile)
        try await builder.prepare()
        return try await builder.printRoot().string
    }

    private static let localTypeComment = "// Local type in a function or closure the binary does not name"
    private static let unplacedTypeComment = "// Private or local type whose enclosing declaration the binary does not record"

    @Test("The interface does not call a type local that may as well be private")
    func commentOnUnplacedType() async throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift4_2Library: "UnplacedType",
            types: ["Style"],
            records: [
                Assembly.module("Module", name: "Drawing"),
                Assembly.anonymousContext("Style_context", parent: "Module"),
                Assembly.structure("Style", name: "Style", parent: "Style_context"),
            ]
        ))
        try #require(library.source.unrecordedFacts.contains(.enclosingTypes))
        let interface = try await Self.interface(of: library)
        #expect(interface.contains("\(Self.unplacedTypeComment)\nstruct Style"), "\(interface)")
        #expect(!interface.contains(Self.localTypeComment), "\(interface)")
    }

    /// The Objective-C name of `Token` says that it is declared in a method,
    /// and the other types are all accounted for.
    @Test("A type known to be local is called one, in a file that places every type")
    func commentOnLocalType() async throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift4_2Library: "KnownLocalType",
            types: ["Canvas", "Token"],
            records: [
                Assembly.module("Module", name: "Drawing"),
                Assembly.class("Canvas", name: "Canvas", parent: "Module"),
                Assembly.anonymousContext("Token_context", parent: "Module"),
                Assembly.class("Token", name: "Token", parent: "Token_context"),
            ],
            data: [Assembly.classMetadata("Token_metadata", descriptor: "Token", runtimeName: "_TtCFC7Drawing6Canvas4drawFT_T_L_5Token")]
        ).adding(Self.classList("Token_metadata")))
        try #require(!library.source.unrecordedFacts.contains(.enclosingTypes))
        let interface = try await Self.interface(of: library)
        #expect(interface.contains(Self.localTypeComment), "\(interface)")
        #expect(!interface.contains(Self.unplacedTypeComment), "\(interface)")
    }
}
