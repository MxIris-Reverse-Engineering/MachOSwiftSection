import Foundation
import Testing
import MachOKit
import MachOFoundation
import Demangling
@testable import MachOSwiftSection
@_spi(Internals) import SwiftInspection
@testable import SwiftLayout
import SwiftSectionFixtureSupport

/// A C++ foreign reference is recorded as `OpaquePointer`
/// (`GenReflection.cpp`, `FieldTypeMetadataBuilder.addField`), which holds any
/// address but null where a reference holds none of the low 4 GiB. A field
/// recorded so is read both ways, and an answer given only where they agree.
@Suite
struct ForeignReferenceLayoutTests {
    private static let library = Result { try compile(named: "ForeignReferenceFixture") }
    /// The same source without the names of its fields and cases.
    private static let namelessLibrary = Result { try compile(named: "NamelessForeignReferenceFixture", arguments: ["-Xfrontend", "-disable-reflection-names"]) }

    private static func compile(named moduleName: String, arguments: [String] = []) throws -> URL {
        let header = FixtureCompiler.shared.productsDirectory.appendingPathComponent("\(moduleName)-Bridging.h")
        try FileManager.default.createDirectory(at: header.deletingLastPathComponent(), withIntermediateDirectories: true)
        try """
        struct __attribute__((swift_attr("import_reference"))) __attribute__((swift_attr("retain:immortal"))) __attribute__((swift_attr("release:immortal"))) Node { int value; };

        """.write(to: header, atomically: true, encoding: .utf8)
        return try FixtureCompiler.shared.dynamicLibrary(
            named: moduleName,
            language: .swift,
            source: """
            public struct NodeAlone { public var node: Node }
            public struct TextThenNode { public var text: String; public var node: Node }
            public struct NodeThenFlag { public var node: Node; public var flag: Bool }
            public struct NodeThenText { public var node: Node; public var text: String }
            public struct PointerThenNode { public var pointer: OpaquePointer; public var node: Node }
            public struct TextThenTwoNodes { public var text: String; public var first: Node; public var second: Node }
            @_alignment(16) public enum AlignedNodeThenText { case value(NodeThenText), none }
            public enum TextThenChoice { case value(TextAndChoice), none }
            public struct TextAndChoice { public var text: String; public var choice: NodeOrState }
            public enum NodeOrNone { case node(Node), none }
            public enum NodeOrState { case node(Node), loading, failed }
            @_cdecl("foreignReferenceOptionalSize") public func optionalSize(_ index: Int) -> Int {
                [MemoryLayout<NodeAlone?>.size, MemoryLayout<TextThenNode?>.size, MemoryLayout<TextThenTwoNodes?>.size][index]
            }
            @_cdecl("foreignReferenceStoreNone") public func storeNone(_ index: Int, _ destination: UnsafeMutableRawPointer) {
                switch index {
                case 0: destination.assumingMemoryBound(to: NodeAlone?.self).initialize(to: nil)
                case 1: destination.assumingMemoryBound(to: TextThenNode?.self).initialize(to: nil)
                default: destination.assumingMemoryBound(to: TextThenTwoNodes?.self).initialize(to: nil)
                }
            }
            """,
            arguments: ["-swift-version", "5", "-O", "-target", "arm64-apple-macosx15.0", "-cxx-interoperability-mode=default", "-import-objc-header", header.path] + arguments
        )
    }

    private static func calculator() throws -> StaticLayoutCalculator<MachOFile> {
        try StaticLayoutCalculator(machO: MachOFile(url: library.get()))
    }

    private static func typeNode(named name: String, in calculator: StaticLayoutCalculator<MachOFile>) throws -> Node {
        try SymbolicDemangler.demangleContext(for: calculator.descriptor(named: name).asContextDescriptorWrapper, in: calculator.imageUniverse.rootImage.machO.context)
    }

    private static func function<Function>(_ name: String, as type: Function.Type) throws -> Function {
        let path = try library.get().path
        let handle = try #require(dlopen(path, RTLD_NOW), "cannot load \(path)")
        return unsafeBitCast(try #require(dlsym(handle, name)), to: type)
    }

    /// The last stores two such fields: with more than one, the answers have to be
    /// equal down to the number of extra inhabitants.
    @Test(arguments: [("NodeAlone", 0), ("TextThenNode", 1), ("TextThenTwoNodes", 2)])
    func anAnswerBothReadingsGiveIsTheCompilers(typeName: String, index: Int) throws {
        let calculator = try Self.calculator()
        let optionalLayout = try calculator.optionalLayout(forWrappedTypeNode: Self.typeNode(named: typeName, in: calculator))
        let size = try Self.function("foreignReferenceOptionalSize", as: (@convention(c) (Int) -> Int).self)(index)
        #expect(optionalLayout.layout.size == size)
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: size, alignment: 16)
        defer { buffer.deallocate() }
        buffer.initializeMemory(as: UInt8.self, repeating: 0xAA)
        try Self.function("foreignReferenceStoreNone", as: (@convention(c) (Int, UnsafeMutableRawPointer) -> Void).self)(index, #require(buffer.baseAddress))
        #expect(optionalLayout.storedNoneBytes == Array(buffer))
    }

    @Test(arguments: [
        ("NodeThenFlag", ["NodeThenFlag.node"]),
        ("NodeThenText", ["NodeThenText.node"]),
        ("PointerThenNode", ["PointerThenNode.node", "PointerThenNode.pointer"]),
        ("NodeOrState", ["NodeOrState.node"]),
        // Laid out from a record of its own, and still written as its payload is.
        ("AlignedNodeThenText", ["NodeThenText.node"]),
    ])
    func anAnswerThatDependsOnTheReadingIsRefused(typeName: String, fields: [String]) throws {
        let calculator = try Self.calculator()
        let typeNode = try Self.typeNode(named: typeName, in: calculator)
        #expect(throws: ExtraInhabitantError.ambiguousOpaquePointer(fields: fields.map { "ForeignReferenceFixture." + $0 })) {
            try calculator.optionalLayout(forWrappedTypeNode: typeNode)
        }
    }

    /// One empty case takes null in both readings; of two, the second is an extra
    /// inhabitant of a reference and a tag byte behind a pointer.
    @Test func casesAreProjectedOnlyWhereBothReadingsAgree() throws {
        let calculator = try Self.calculator()
        let projection = try #require(try calculator.enumCaseLayoutResult(forDescriptor: calculator.descriptor(named: "NodeOrNone")))
        #expect(projection.cases.last?.memoryChanges == Dictionary(uniqueKeysWithValues: (0 ..< 8).map { ($0, 0) }))
        #expect(try calculator.enumCaseLayoutResult(forDescriptor: calculator.descriptor(named: "NodeOrState")) == nil)
    }

    /// The count of a lone pointer is what the two readings differ in.
    @Test func aSecondExtraInhabitantOfALonePointerIsRefused() throws {
        let calculator = try Self.calculator()
        let typeNode = try Self.typeNode(named: "NodeAlone", in: calculator)
        #expect(try calculator.extraInhabitantPattern(at: 0, ofTypeNode: typeNode).valuesByOffset == Dictionary(uniqueKeysWithValues: (0 ..< 8).map { ($0, 0) }))
        #expect(throws: ExtraInhabitantError.ambiguousOpaquePointer(fields: ["ForeignReferenceFixture.NodeAlone.node"])) {
            try calculator.extraInhabitantPattern(at: 1, ofTypeNode: typeNode)
        }
    }

    /// Two fields are two, whether or not the image names them.
    @Test func fieldsWithoutNamesAreToldApart() throws {
        let calculator = try StaticLayoutCalculator(machO: MachOFile(url: Self.namelessLibrary.get()))
        let typeNode = try Self.typeNode(named: "PointerThenNode", in: calculator)
        #expect(throws: ExtraInhabitantError.ambiguousOpaquePointer(fields: ["NamelessForeignReferenceFixture.PointerThenNode.#0", "NamelessForeignReferenceFixture.PointerThenNode.#1"])) {
            try calculator.optionalLayout(forWrappedTypeNode: typeNode)
        }
    }

    /// The cases are the same bytes in both readings, but the size of the payload,
    /// which the explanation of each case spells out, is not.
    @Test func aPayloadOfTwoSizesIsNotProjected() throws {
        let calculator = try Self.calculator()
        #expect(try calculator.enumCaseLayoutResult(forDescriptor: calculator.descriptor(named: "TextThenChoice")) == nil)
    }
}
