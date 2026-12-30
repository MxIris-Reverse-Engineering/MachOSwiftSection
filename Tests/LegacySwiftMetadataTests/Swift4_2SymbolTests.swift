import Foundation
@testable import LegacySwiftMetadata
import MachOBase
import MachOKit
import MachOSwiftSection
import Semantic
import SwiftInterface
import SwiftSectionFixtureSupport
@_spi(Internals) import SwiftSymbols
import Testing

private typealias Assembly = Swift4_2Assembly

@Suite
struct Swift4_2SymbolTests {
    /// Something with an address; the function a requirement refers to is
    /// never run here.
    private static func function(_ symbol: String, isExported: Bool = false) -> String {
        let export = isExported ? ".globl \"_\(symbol)\"" : ""
        return """
        \(export)
        "_\(symbol)":
        .byte 0xC3
        .p2align 2
        """
    }

    private static let resilientProtocolFlags = Assembly.anyProtocolFlags | Assembly.resilientProtocolFlag

    /// `requirements` are the flags of each and the symbol of its function.
    private static func library(_ name: String, requirements: [(flags: Int, dispatchThunk: String)], functions: [String]) throws -> UpgradedLibrary {
        try UpgradedLibrary(LegacyMetadataFixture(
            swift4_2Library: name,
            types: [".long 0"],
            protocols: ["$S7Drawing9ContainerMp"],
            records: [Assembly.module("$S7DrawingMXM", name: "Drawing")] + functions,
            data: [
                Assembly.protocol(
                    "$S7Drawing9ContainerMp",
                    mangledName: "$S7Drawing9ContainerP",
                    flags: resilientProtocolFlags,
                    requirements: requirements.map { .init(flags: $0.flags, dispatchThunk: $0.dispatchThunk) },
                    isExported: true
                ),
            ]
        ))
    }

    // MARK: - Descriptors

    @Test("The symbol of a descriptor is on the new record, exported or not as before; a function stays where it is")
    func descriptorSymbols() throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift4_2Library: "DescriptorSymbols",
            types: ["$S7Drawing6CanvasCMn", "$S7Drawing5PointVMn"],
            protocols: ["$S7Drawing9ContainerMp"],
            conformances: ["$S7Drawing6CanvasCAA9ContainerAAMc"],
            records: [
                Assembly.module("$S7DrawingMXM", name: "Drawing"),
                ".globl \"_$S7Drawing6CanvasCMn\"",
                Assembly.class("$S7Drawing6CanvasCMn", name: "Canvas", parent: "$S7DrawingMXM"),
                Assembly.structure("$S7Drawing5PointVMn", name: "Point", parent: "$S7DrawingMXM"),
                Assembly.conformance(
                    "$S7Drawing6CanvasCAA9ContainerAAMc",
                    of: .descriptor("$S7Drawing6CanvasCMn"),
                    to: Assembly.reference(to: "$S7Drawing9ContainerMp"),
                    witnessTable: .table("Canvas_witnesses")
                ),
            ],
            data: [
                Assembly.protocol("$S7Drawing9ContainerMp", mangledName: "$S7Drawing9ContainerP", requirements: [], isExported: true),
                Assembly.witnessTable("Canvas_witnesses", conformance: "$S7Drawing6CanvasCAA9ContainerAAMc"),
            ]
        ))
        let canvas = try library.type(named: "Drawing.Canvas")
        let point = try library.type(named: "Drawing.Point")
        let container = try library.protocol(named: "Drawing.Container")
        let conformance = try #require(try library.conformances.first)
        let module = try library.parent(of: canvas).contextDescriptor
        #expect(library.symbolNames(at: canvas.contextDescriptorWrapper.contextDescriptor.offset) == ["_$S7Drawing6CanvasCMn"])
        #expect(library.symbolNames(at: point.contextDescriptorWrapper.contextDescriptor.offset) == ["_$S7Drawing5PointVMn"])
        #expect(library.symbolNames(at: container.descriptor.offset) == ["_$S7Drawing9ContainerMp"])
        #expect(library.symbolNames(at: conformance.descriptor.offset) == ["_$S7Drawing6CanvasCAA9ContainerAAMc"])
        #expect(library.symbolNames(at: module.offset) == ["_$S7DrawingMXM"])
        // Nothing is left at the old record.
        #expect(try library.symbolNames(at: library.offset(ofSymbol: "_$S7Drawing6CanvasCMn")).isEmpty)

        let store = SwiftSymbolIndexStore.shared
        #expect(store.isExported(name: "_$S7Drawing6CanvasCMn", in: library.machOFile) == true)
        #expect(store.isExported(name: "_$S7Drawing5PointVMn", in: library.machOFile) == false)
        #expect(store.isExported(name: "_$S7Drawing9ContainerMp", in: library.machOFile) == true)

        for name in ["_legacy_fixture_function", "_legacy_fixture_rebased_pointer", "_Canvas_witnesses"] {
            #expect(try library.machOFile.symbolAddress(name) == library.originalFile.symbolAddress(name))
        }
        let originalFunction = try #require(library.originalFile.exportedSymbols.first { $0.name == "_legacy_fixture_function" })
        let function = try #require(library.machOFile.exportedSymbols.first { $0.name == "_legacy_fixture_function" })
        #expect(function.offset == originalFunction.offset)
        #expect(library.source.skippedRecords.isEmpty)
    }

    // MARK: - Requirements

    @Test("A requirement of a resilient protocol is named after its dispatch thunk, and exported if that is")
    func requirementNames() throws {
        let library = try Self.library(
            "RequirementNames",
            requirements: [
                (0x13, "$S7Drawing9ContainerP5countSivgTj"),
                (0x14, "$S7Drawing9ContainerP5countSivsTj"),
                (0x15, "$S7Drawing9ContainerP5countSivmTj"),
                (0x11, "$S7Drawing9ContainerP4fillyyFTj"),
                (0x05, "$S7Drawing9ContainerP5limitSivmZTj"),
                (0x02, "$S7Drawing9ContainerPxycfCTj"),
            ],
            functions: [
                Self.function("$S7Drawing9ContainerP5countSivgTj", isExported: true),
                Self.function("$S7Drawing9ContainerP5countSivsTj", isExported: true),
                Self.function("$S7Drawing9ContainerP5countSivmTj", isExported: true),
                Self.function("$S7Drawing9ContainerP4fillyyFTj"),
                Self.function("$S7Drawing9ContainerP5limitSivmZTj"),
                Self.function("$S7Drawing9ContainerPxycfCTj"),
            ]
        )
        let container = try library.protocol(named: "Drawing.Container")
        #expect(try library.requirementNames(of: container) == [
            "_$S7Drawing9ContainerP5countSivgTq",
            "_$S7Drawing9ContainerP5countSivsTq",
            // The record is one of a `modify` accessor now, and so is its name.
            "_$S7Drawing9ContainerP5countSivMTq",
            "_$S7Drawing9ContainerP4fillyyFTq",
            "_$S7Drawing9ContainerP5limitSivMZTq",
            "_$S7Drawing9ContainerPxycfCTq",
        ])
        #expect(container.requirements.map(\.flags.kind) == [.getter, .setter, .modifyCoroutine, .method, .modifyCoroutine, .`init`])

        let store = SwiftSymbolIndexStore.shared
        #expect(store.isExported(name: "_$S7Drawing9ContainerP5countSivgTq", in: library.machOFile) == true)
        #expect(store.isExported(name: "_$S7Drawing9ContainerP5countSivMTq", in: library.machOFile) == true)
        #expect(store.isExported(name: "_$S7Drawing9ContainerP4fillyyFTq", in: library.machOFile) == false)

        // The functions keep their symbols and places.
        for name in ["_$S7Drawing9ContainerP5countSivgTj", "_$S7Drawing9ContainerP4fillyyFTj"] {
            #expect(try library.machOFile.symbolAddress(name) == library.originalFile.symbolAddress(name))
        }
        #expect(library.source.skippedRecords.isEmpty)
    }

    @Test("A requirement is named after a dispatch thunk whose own name had to be respelled")
    func requirementNamesWithRetroactiveConformances() throws {
        let dispatchThunk = "$S7Drawing9ContainerP4fillyyShyAA4NameVSo8NSObjectCSH10ObjectiveCg_GFTj"
        let library = try Self.library(
            "RespelledRequirementNames",
            requirements: [(0x11, dispatchThunk)],
            functions: [Self.function(dispatchThunk, isExported: true)]
        )
        #expect(try library.requirementNames(of: library.protocol(named: "Drawing.Container")) == ["_$S7Drawing9ContainerP4fillyyShyAA4NameVGFTq"])
        #expect(library.machOFile.symbols.contains { $0.name == "_$S7Drawing9ContainerP4fillyyShyAA4NameVGFTj" })
    }

    @Test("A requirement whose function has no name of its own has none")
    func unnamedRequirements() throws {
        let library = try Self.library(
            "UnnamedRequirements",
            requirements: [
                // Two names for one function.
                (0x11, "$S7Drawing9ContainerP4fillyyFTj"),
                // One function for two requirements.
                (0x11, "$S7Drawing9ContainerP5clearyyFTj"),
                (0x11, "$S7Drawing9ContainerP5clearyyFTj"),
                // No dispatch thunk.
                (0x11, "legacy_fixture_function"),
                (0x11, "$S7Drawing9ContainerP4drawyyFTj"),
            ],
            functions: [
                "\"_$S7Drawing9ContainerP5eraseyyFTj\":",
                Self.function("$S7Drawing9ContainerP4fillyyFTj"),
                Self.function("$S7Drawing9ContainerP5clearyyFTj"),
                Self.function("$S7Drawing9ContainerP4drawyyFTj"),
            ]
        )
        #expect(try library.requirementNames(of: library.protocol(named: "Drawing.Container")) == [nil, nil, nil, nil, "_$S7Drawing9ContainerP4drawyyFTq"])
    }

    @Test("The requirements of a protocol that is not resilient stay without names")
    func nonResilientProtocol() throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift4_2Library: "NonResilientProtocol",
            types: [".long 0"],
            protocols: ["$S7Drawing9ContainerMp"],
            records: [Assembly.module("Module", name: "Drawing")],
            data: [
                Assembly.protocol("$S7Drawing9ContainerMp", mangledName: "$S7Drawing9ContainerP", requirements: [.init(flags: 0x13), .init(flags: 0x11)]),
            ]
        ))
        #expect(try library.requirementNames(of: library.protocol(named: "Drawing.Container")) == [nil, nil])
        #expect(library.machOFile.symbols.map(\.name) == library.originalFile.symbols.map(\.name))
        #expect(library.source.skippedRecords.isEmpty)
    }

    /// A `materializeForSet` taken for no accessor made its property print as
    /// a stored one.
    @Test("The interface has the requirements by name, a property with its accessors")
    func printedInterface() async throws {
        let library = try Self.library(
            "PrintedRequirements",
            requirements: [
                (0x13, "$S7Drawing9ContainerP5countSivgTj"),
                (0x14, "$S7Drawing9ContainerP5countSivsTj"),
                (0x15, "$S7Drawing9ContainerP5countSivmTj"),
                (0x03, "$S7Drawing9ContainerP5limitSivgZTj"),
                (0x04, "$S7Drawing9ContainerP5limitSivsZTj"),
                (0x05, "$S7Drawing9ContainerP5limitSivmZTj"),
                (0x13, "$S7Drawing9ContainerPyS2icigTj"),
                (0x14, "$S7Drawing9ContainerPyS2icisTj"),
                (0x15, "$S7Drawing9ContainerPyS2icimTj"),
                (0x11, "$S7Drawing9ContainerP4fillyyFTj"),
            ],
            functions: [
                Self.function("$S7Drawing9ContainerP5countSivgTj"),
                Self.function("$S7Drawing9ContainerP5countSivsTj"),
                Self.function("$S7Drawing9ContainerP5countSivmTj"),
                Self.function("$S7Drawing9ContainerP5limitSivgZTj"),
                Self.function("$S7Drawing9ContainerP5limitSivsZTj"),
                Self.function("$S7Drawing9ContainerP5limitSivmZTj"),
                Self.function("$S7Drawing9ContainerPyS2icigTj"),
                Self.function("$S7Drawing9ContainerPyS2icisTj"),
                Self.function("$S7Drawing9ContainerPyS2icimTj"),
                Self.function("$S7Drawing9ContainerP4fillyyFTj"),
            ]
        )
        let builder = try SwiftInterfaceBuilder(in: library.machOFile)
        try await builder.prepare()
        let interface = try await builder.printRoot().string
        let words = interface.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        for declaration in [
            "protocol Container {",
            " var count: Swift.Int { get set }",
            "static var limit: Swift.Int { get set }",
            "subscript(_: Swift.Int) -> Swift.Int { get set }",
            "func fill()",
        ] {
            #expect(words.contains(declaration), "no \(declaration) in:\n\(interface)")
        }
    }
}
