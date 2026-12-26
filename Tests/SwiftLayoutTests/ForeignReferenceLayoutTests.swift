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
    private static let library = Result {
        let header = FixtureCompiler.shared.productsDirectory.appendingPathComponent("ForeignReferenceFixture-Bridging.h")
        try FileManager.default.createDirectory(at: header.deletingLastPathComponent(), withIntermediateDirectories: true)
        try """
        struct __attribute__((swift_attr("import_reference"))) __attribute__((swift_attr("retain:immortal"))) __attribute__((swift_attr("release:immortal"))) Node { int value; };

        """.write(to: header, atomically: true, encoding: .utf8)
        return try FixtureCompiler.shared.dynamicLibrary(
            named: "ForeignReferenceFixture",
            language: .swift,
            source: """
            public struct NodeAlone { public var node: Node }
            public struct TextThenNode { public var text: String; public var node: Node }
            public struct NodeThenFlag { public var node: Node; public var flag: Bool }
            public struct NodeThenText { public var node: Node; public var text: String }
            public struct PointerThenNode { public var pointer: OpaquePointer; public var node: Node }
            public enum NodeOrNone { case node(Node), none }
            public enum NodeOrState { case node(Node), loading, failed }
            @_cdecl("foreignReferenceOptionalSize") public func optionalSize(_ index: Int) -> Int {
                [MemoryLayout<NodeAlone?>.size, MemoryLayout<TextThenNode?>.size][index]
            }
            @_cdecl("foreignReferenceStoreNone") public func storeNone(_ index: Int, _ destination: UnsafeMutableRawPointer) {
                if index == 0 {
                    destination.assumingMemoryBound(to: NodeAlone?.self).initialize(to: nil)
                } else {
                    destination.assumingMemoryBound(to: TextThenNode?.self).initialize(to: nil)
                }
            }
            """,
            arguments: ["-swift-version", "5", "-O", "-target", "arm64-apple-macosx15.0", "-cxx-interoperability-mode=default", "-import-objc-header", header.path]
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

    @Test(arguments: [("NodeAlone", 0), ("TextThenNode", 1)])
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
}
