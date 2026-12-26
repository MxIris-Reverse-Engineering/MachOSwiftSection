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

    public struct Table<Key, each Column> {
        public init() {}
    }

    extension Table where repeat each Column: Marker {
        public struct Row {
            public init() {}
            public func cells() -> Int { 1 }
        }
        public var width: Int { 1 }
        public func measured() -> Int { 1 }
    }

    public struct Sheaf<each Item: Marker> {
        public init() {}
        public func zipped<each Other: Marker>(with other: repeat each Other) -> Int where repeat (each Other).Mark == (each Item).Mark { 1 }
    }

    extension Sheaf where repeat each Item: Equatable {
        public var total: Int { 1 }
    }
    """

    private static func interfaceLines() async throws -> [String] {
        let library = try FixtureCompiler.shared.dynamicLibrary(
            named: "DeclarationSpellingFixture",
            language: .swift,
            source: "postfix operator ++\n" + source,
            arguments: ["-swift-version", "5", "-Onone", "-enable-library-evolution", "-enable-builtin-module", "-target", "arm64-apple-macosx15.0"]
        )
        return try await interfaceLines(of: library)
    }

    private static func interfaceLines(of library: URL) async throws -> [String] {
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

    /// The mangling marks a parameter as a pack only in a signature that
    /// lists the parameters, which an extension's does for a type with one
    /// unconstrained parameter and for no other: what `Table` and `Sheaf` say
    /// of theirs has to come from the types.
    @Test func aPackConstraintIsAnExpansionWhereTheSymbolDoesNotSaySo() async throws {
        let lines = try await Self.interfaceLines()
        // One block: the nested type's extension, read from its descriptor,
        // and the variable's, read from its symbol, are the same one.
        let tableExtension = try line(with: "extension DeclarationSpellingFixture.Table where", in: lines)
        #expect(tableExtension.contains("where repeat each B: DeclarationSpellingFixture.Marker"), "\(tableExtension)")
        #expect(try line(with: "func measured()", in: lines).hasSuffix("where repeat each B: DeclarationSpellingFixture.Marker"))
        let sheafExtension = try line(with: "extension DeclarationSpellingFixture.Sheaf where", in: lines)
        #expect(sheafExtension.contains("repeat each A: Swift.Equatable"), "\(sheafExtension)")
    }

    /// Both sides of a same-type requirement stand in the one expansion.
    @Test func aPackSameTypeRequirementExpandsBothSides() async throws {
        let line = try line(with: "func zipped<each A1>", in: await Self.interfaceLines())
        #expect(line.contains("repeat (each A).Mark == (each A1).Mark"), "\(line)")
    }

    /// A type nested in an extension constraining a pack is found under the
    /// name its members' symbols give it.
    @Test func aTypeInAnExtensionConstrainingAPackKeepsItsMembers() async throws {
        #expect(try line(with: "func cells() -> Swift.Int", in: await Self.interfaceLines()).hasPrefix("func cells()"))
    }

    /// SwiftUI declares types in `extension TupleContent where repeat each …`,
    /// and `TupleContent` is SwiftUICore's: no descriptor of the image is the
    /// extended type's, and there is no conformance to read either. What has
    /// the pack in scope is the type the extension declares.
    @Test func aPackOfATypeOfAnotherImageIsAnExpansionInTheExtensionDeclaringAType() async throws {
        let lines = try await Self.interfaceLines(of: Self.packClientLibrary())
        let header = try line(with: "extension PackConstraintCore.Parcel where", in: lines)
        #expect(header.hasPrefix("extension PackConstraintCore.Parcel where repeat each B: PackConstraintCore.Marker"), "\(header)")
        #expect(lines.contains { $0.contains("func cells() -> Swift.Int") }, "\(lines.joined(separator: "\n"))")
    }

    private static func packClientLibrary() throws -> URL {
        let coreModuleName = "PackConstraintCore"
        let arguments = ["-swift-version", "5", "-Onone", "-enable-library-evolution", "-target", "arm64-apple-macosx15.0"]
        let moduleDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("\(coreModuleName)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: moduleDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: moduleDirectory) }
        let core = try FixtureCompiler.shared.dynamicLibrary(
            named: coreModuleName,
            language: .swift,
            source: """
            public final class CoreAnchor {}
            public protocol Marker {}
            public struct Parcel<Label, each Item> { public init() {} }
            """,
            arguments: arguments + ["-emit-module", "-emit-module-path", moduleDirectory.appendingPathComponent("\(coreModuleName).swiftmodule").path]
        )
        return try FixtureCompiler.shared.dynamicLibrary(
            named: "PackConstraintClient",
            language: .swift,
            source: """
            import PackConstraintCore
            public final class ClientAnchor {}
            extension Parcel where repeat each Item: Marker {
                public struct Row {
                    public init() {}
                    public func cells() -> Int { 1 }
                }
            }
            """,
            arguments: arguments + ["-I", moduleDirectory.path, "-L", core.deletingLastPathComponent().path, "-l\(coreModuleName)"]
        )
    }
}
