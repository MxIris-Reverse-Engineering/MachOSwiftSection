import Foundation
import Testing
import MachOKit
import MachOFoundation
@_spi(Internals) import Demangling
import MachOSwiftSection
@_spi(Support) @testable import SwiftDeclaration
@_spi(Support) @testable import SwiftIndexing
import OrderedCollections
import SwiftSectionFixtureSupport

/// Members the index used to drop because it told them apart by too little
/// (2026-12-04 codebase audit, findings 3 and 4): by name and labels alone,
/// a hand-written overload passed for the member the compiler synthesizes
/// for a conformance; by name alone, the same-named private variables of
/// two files were one variable.
@Suite
struct MemberIdentityRecoveryTests {
    private static func indexedDefinitions(of library: URL) async throws -> SwiftDeclarationIndexer<MachOFile> {
        let machOFile = try HostSlice.machOFile(at: library)
        let indexer = SwiftDeclarationIndexer(in: machOFile)
        try await indexer.prepare()
        return indexer
    }

    /// The definition named `typeName`, indexed: a definition's members are
    /// read on first use.
    private static func typeDefinition(named typeName: String, in indexer: SwiftDeclarationIndexer<MachOFile>) throws -> TypeDefinition {
        let definition = try #require(indexer.allTypeDefinitions.values.first { $0.typeName.name.hasSuffix(".\(typeName)") }, "no type named \(typeName)")
        try definition.index(in: indexer.machO)
        return definition
    }

    // MARK: - Synthesized members

    /// `Record` gets `init(from: Decoder)`, `encode(to: Encoder)` and `==`
    /// from the compiler, and declares an overload of each beside them.
    /// The overloads are no witnesses and appear in no conformance
    /// extension: dropped from the body, they were printed nowhere.
    /// `Tagged` conforms to a protocol of its own module that is also named
    /// `Hashable`; its `hash(into:)` is no witness of anything.
    private static let synthesizedMembersSource = """
    public final class FixtureAnchor {}

    public struct Payload {
        public init() {}
    }

    public struct Record: Codable, Hashable {
        public var value: Int
        public init(value: Int) { self.value = value }
        public init(from payload: Payload) { self.value = 0 }
        public static func == (left: Record, right: Int) -> Bool { left.value == right }
        public func encode(to payload: inout Payload) {}
    }

    public enum Custom {
        public protocol Hashable {}
    }

    public struct Tagged: Custom.Hashable {
        public init() {}
        public func hash(into hasher: inout Swift.Hasher) {}
    }
    """

    @Test func aHandWrittenOverloadOfASynthesizedMemberStaysInTheBody() async throws {
        let library = try FixtureCompiler.shared.dynamicLibrary(
            named: "SynthesizedMemberOverloadFixture",
            language: .swift,
            source: Self.synthesizedMembersSource,
            arguments: ["-swift-version", "5", "-Onone", "-target", "arm64-apple-macosx15.0"]
        )
        let indexer = try await Self.indexedDefinitions(of: library)

        let record = try Self.typeDefinition(named: "Record", in: indexer)
        let initializers = (record.allocators + record.constructors).map { $0.node.print(using: .default) }
        #expect(initializers.contains { $0.contains("init(from: SynthesizedMemberOverloadFixture.Payload)") }, "\(initializers)")
        #expect(!initializers.contains { $0.contains("Decoder") }, "the synthesized init(from:) stays in the body: \(initializers)")
        let equalityOperators = record.staticFunctions.filter { $0.name == "==" }.map { $0.node.print(using: .default) }
        #expect(equalityOperators.count == 1 && equalityOperators.first?.contains("Swift.Int") == true, "\(equalityOperators)")
        let encoders = record.functions.filter { $0.name == "encode" }.map { $0.node.print(using: .default) }
        #expect(encoders.count == 1 && encoders.first?.contains("Payload") == true, "\(encoders)")

        let tagged = try Self.typeDefinition(named: "Tagged", in: indexer)
        #expect(tagged.functions.contains { $0.name == "hash" }, "\(tagged.functions.map { $0.name })")
    }

    // MARK: - Same-named private variables

    private static let firstCounterFile = """
    public final class FixtureAnchor {}

    private var counter = 1

    public func bumpFirstCounter() -> Int {
        counter += 1
        return counter
    }
    """

    private static let secondCounterFile = """
    private var counter = "second"

    public func bumpSecondCounter() -> String {
        counter += "!"
        return counter
    }
    """

    @Test func sameNamedPrivateGlobalsOfTwoFilesStayTwoVariables() async throws {
        let library = try FixtureCompiler.shared.dynamicLibrary(
            named: "SameNamedPrivateVariableFixture",
            language: .swift,
            sourceFiles: [
                FixtureSourceFile(name: "FirstCounter.swift", contents: Self.firstCounterFile),
                FixtureSourceFile(name: "SecondCounter.swift", contents: Self.secondCounterFile),
            ],
            arguments: ["-swift-version", "5", "-Onone", "-target", "arm64-apple-macosx15.0"]
        )
        let indexer = try await Self.indexedDefinitions(of: library)
        let counters = indexer.globalVariableDefinitions.filter { $0.name == "counter" }
        #expect(counters.count == 2, "\(counters.map { $0.node.print(using: .default) })")
    }
}
