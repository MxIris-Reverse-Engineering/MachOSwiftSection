import Foundation
import Testing
import MachOKit
import MachOFoundation
import MachOSwiftSection
@_spi(Support) @testable import SwiftInterface
import Semantic
import SwiftSectionFixtureSupport

/// Parts of a declaration the interface left out without a word: a node kind
/// no printer layer knew printed as nothing, a member's own constraints lost
/// to its extension's, a pack constraint printed as an ordinary parameter's,
/// and a unary operator without the side it stands on.
@Suite(.serialized)
struct DeclarationSpellingInterfaceTests {
    /// `FixtureAnchor` gives the library the `__DATA` segment every fixture
    /// compiled here carries.
    private static let source = """
    import Builtin

    public final class FixtureAnchor {}

    public protocol Marker { associatedtype Mark }

    public struct Banner {
        public init(title: _const String, subtitle: String) {}
    }

    @frozen public struct FixedStorage {
        public var storage: Builtin.FixedArray<4, Builtin.Int8>
        public var count: Int
    }

    public struct Tick {
        public var value: Int
        public static prefix func - (tick: Tick) -> Tick { Tick(value: -tick.value) }
        public static postfix func ++ (tick: Tick) -> Tick { Tick(value: tick.value + 1) }
        public static func + (left: Tick, right: Tick) -> Tick { Tick(value: left.value + right.value) }
    }

    public struct Box<Element> {
        public var element: Element
        public init(element: Element) { self.element = element }
    }

    extension Box where Element: Marker {
        public func merged<Other: Marker>(with other: Other) -> Int where Other.Mark == Element.Mark { 0 }
        public func plain() -> Int { 0 }
    }

    public struct Bundle<each Item> {
        public init() {}
    }

    extension Bundle: Equatable where repeat each Item: Equatable {
        public static func == (left: Self, right: Self) -> Bool { true }
    }

    extension Bundle where repeat each Item: Marker {
        public var markedCount: Int { 1 }
        public func marked() -> Int { 1 }
    }
    """

    private static func interfaceLines() async throws -> [String] {
        let library = try FixtureCompiler.shared.dynamicLibrary(
            named: "DeclarationSpellingFixture",
            language: .swift,
            source: "postfix operator ++\n" + source,
            arguments: ["-swift-version", "5", "-Onone", "-enable-library-evolution", "-enable-builtin-module", "-target", "arm64-apple-macosx15.0"]
        )
        let builder = try SwiftInterfaceBuilder(configuration: .init(), eventHandlers: [], in: HostSlice.machOFile(at: library))
        try await builder.prepare()
        return try await builder.printRoot().string.components(separatedBy: "\n")
    }

    /// The one line holding every string of `fragments`.
    private func line(with fragments: String..., in lines: [String]) throws -> String {
        let matches = lines.filter { line in fragments.allSatisfy(line.contains) }
        try #require(matches.count == 1, "\(fragments): \(matches)\n\(lines.joined(separator: "\n"))")
        return matches[0].trimmingCharacters(in: .whitespaces)
    }

    @Test func aCompileTimeConstantParameterKeepsItsType() async throws {
        let line = try line(with: "init(title:", in: await Self.interfaceLines())
        #expect(line == "init(title: _const Swift.String, subtitle: Swift.String)")
    }

    @Test func aBuiltinFixedArrayFieldKeepsItsType() async throws {
        let line = try line(with: "var storage:", in: await Self.interfaceLines())
        #expect(line == "var storage: Builtin.FixedArray<4, Builtin.Int8>")
    }

    @Test func aUnaryOperatorSaysWhichSideItStandsOn() async throws {
        let operatorLines = try await Self.interfaceLines().filter { $0.contains("Tick) -> ") }.map { $0.trimmingCharacters(in: .whitespaces) }
        #expect(operatorLines.contains { $0.hasPrefix("static prefix func - (") }, "\(operatorLines)")
        #expect(operatorLines.contains { $0.hasPrefix("static postfix func ++ (") }, "\(operatorLines)")
        #expect(operatorLines.contains { $0.hasPrefix("static func + (") }, "\(operatorLines)")
    }

    @Test func aMemberOfAConstrainedExtensionKeepsItsOwnConstraints() async throws {
        let lines = try await Self.interfaceLines()
        let merged = try line(with: "func merged", in: lines)
        // The extension's, then the member's own two.
        #expect(merged.contains("where A: DeclarationSpellingFixture.Marker, A1: DeclarationSpellingFixture.Marker, "), "\(merged)")
        #expect(merged.contains("A.Mark == A1.Mark") || merged.contains("A1.Mark == A.Mark"), "\(merged)")
        #expect(try line(with: "func plain", in: lines).hasSuffix("where A: DeclarationSpellingFixture.Marker"))
    }

    @Test func aPackConstraintOfAnExtensionIsAnExpansion() async throws {
        let lines = try await Self.interfaceLines()
        let conformance = try line(with: "extension DeclarationSpellingFixture.Bundle: Swift.Equatable", in: lines)
        #expect(conformance.contains("where repeat each A: Swift.Equatable"), "\(conformance)")
        let variableExtension = try line(with: "extension DeclarationSpellingFixture.Bundle where", in: lines)
        #expect(variableExtension.contains("where repeat each A: DeclarationSpellingFixture.Marker"), "\(variableExtension)")
        let function = try line(with: "func marked()", in: lines)
        #expect(function.hasSuffix("where repeat each A: DeclarationSpellingFixture.Marker"), "\(function)")
    }
}
