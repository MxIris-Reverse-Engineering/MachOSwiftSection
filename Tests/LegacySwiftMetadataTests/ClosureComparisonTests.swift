import Foundation
import LegacySwiftMetadata
import MachOBase
import MachOKit
import Semantic
@testable import SwiftDiffing
import SwiftInterface
import SwiftSectionFixtureSupport
import Testing

/// A file of Swift 4.0, which does not say which closures may escape, next to
/// one of today: what the comparisons and the interfaces that show them make of
/// the members both have. The rules are `ABIUnrecordedFactsTests`' business.
@Suite
struct ClosureComparisonTests {
    /// `Canvas` with a stored property whose type is not recorded, and the
    /// methods `fill(_: () -> ())`, `keep(_: @escaping () -> ())` and
    /// `stroke(_: Int)`.
    private static func oldFile() throws -> MachOFile {
        try LegacyMetadataFixture(
            swift3Library: "ComparedClosures",
            release: .swift4,
            types: [Swift3Assembly.typeRecord(.descriptor("Canvas"))],
            records: [
                Swift3Assembly.type("Canvas", kind: .structure, mangledName: "7Drawing6CanvasV", layout: (1, 2), fieldNames: ["count"]),
                Swift3Assembly.function("_T07Drawing6CanvasV4fillyyycF", isExported: true),
                Swift3Assembly.function("_T07Drawing6CanvasV4keepyyycF", isExported: true),
                Swift3Assembly.function("_T07Drawing6CanvasV6strokeySiF", isExported: true),
            ]
        ).machOFile().upgradingSwiftMetadata()
    }

    /// `stroke` takes something else now. The class is there for a segment
    /// `__DATA`.
    private static func currentFile() throws -> MachOFile {
        try HostSlice.machOFile(at: FixtureCompiler.shared.dynamicLibrary(named: "Drawing", language: .swift, source: """
        public struct Canvas {
            public var count: Int
            public func fill(_ body: () -> ()) { body() }
            public func keep(_ body: @escaping () -> ()) { body() }
            public func stroke(_ name: String) {}
        }
        public class Anchor {
            public func run() {}
        }
        """))
    }

    private static func builders() async throws -> (old: SwiftDiffableInterfaceBuilder<MachOFile>, new: SwiftDiffableInterfaceBuilder<MachOFile>) {
        let old = try SwiftDiffableInterfaceBuilder(in: oldFile())
        let new = try SwiftDiffableInterfaceBuilder(in: currentFile())
        try await old.prepare()
        try await new.prepare()
        return (old, new)
    }

    private static func lines(of text: String, containing part: String) -> [String] {
        text.split(separator: "\n").map(String.init).filter { $0.contains(part) }
    }

    /// Of `Canvas`, or the test says nothing.
    private static func methodKeys(of snapshot: ABISnapshot) throws -> Set<ABIKey> {
        let canvas = try #require(snapshot.types.first { $0.name == "Drawing.Canvas" })
        return Set(canvas.members.filter { $0.kind == .function }.map(\.identityKey))
    }

    @Test("The diff and the evolution have a method that takes a closure in both versions")
    func changes() async throws {
        let builders = try await Self.builders()
        let old = builders.old.snapshot()
        let new = builders.new.snapshot()
        #expect(old.unrecordedFacts.contains(.escapingClosures))
        try #require(Self.methodKeys(of: old).contains(.mangled("_$s7Drawing6CanvasV4fillyyyycF")))
        try #require(Self.methodKeys(of: new).contains(.mangled("_$s7Drawing6CanvasV4fillyyyyXEF")))

        let canvas = try #require(ABIDiffer().diff(old: old, new: new).types.first { $0.name == "Drawing.Canvas" })
        let methodChanges = canvas.memberChanges.filter { $0.kind == .function }
        #expect(Set(methodChanges.map(\.key)) == [.mangled("_$s7Drawing6CanvasV6strokeyySiF"), .mangled("_$s7Drawing6CanvasV6strokeyySSF")])

        let evolution = try ABIEvolutionBuilder().evolution(of: [old, new], versions: ["1.0", "2.0"].map { ABIVersionDescriptor(label: $0) })
        let methodEvents = evolution.types.filter { $0.name == "Drawing.Canvas" }.flatMap(\.memberLineages).filter { $0.kind == .function }.flatMap(\.events)
        #expect(methodEvents.count == 2)
    }

    @Test("The annotated diff prints what is in both versions once")
    func annotatedDiff() async throws {
        let builders = try await Self.builders()
        let text = await SwiftDiffableInterfaceRenderer(old: builders.old, new: builders.new).printAnnotatedInterface().string
        for declaration in ["func fill(", "func keep(", "var count:"] {
            let lines = Self.lines(of: text, containing: declaration)
            #expect(lines.count == 1, "\(declaration) in:\n\(text)")
            #expect(lines.allSatisfy { $0.hasPrefix(" ") }, "\(declaration) in:\n\(text)")
        }
        // As the version says it that records the type.
        #expect(Self.lines(of: text, containing: "var count:").allSatisfy { $0.contains("Swift.Int") }, "\(text)")
        #expect(Self.lines(of: text, containing: "func stroke(").compactMap { $0.first }.sorted() == ["+", "-"], "\(text)")
    }

    @Test("The evolution's interface prints what is in both versions once, and without a history")
    func evolutionInterface() async throws {
        let builder = try AnySwiftEvolutionInterfaceBuilder(versions: [Self.oldFile(), Self.currentFile()], labels: ["1.0", "2.0"])
        try await builder.prepare()
        let text = try await builder.printAnnotatedInterface().string
        for declaration in ["func fill(", "func keep("] {
            let lines = Self.lines(of: text, containing: declaration)
            #expect(lines.count == 1, "\(declaration) in:\n\(text)")
            #expect(lines.allSatisfy { !$0.contains("//") }, "\(declaration) in:\n\(text)")
        }
        let strokeLines = Self.lines(of: text, containing: "func stroke(")
        #expect(strokeLines.count == 2, "\(text)")
        #expect(strokeLines.allSatisfy { $0.contains("//") }, "\(text)")
    }
}

/// The last release of macOS 10.13, whose libraries are of Swift 4.0, against
/// the last with Swift 4.2.
@Suite(.enabled(if: ArchivedSystem.isArchiveAvailable, "needs the archived macOS 10.12 to 10.15 files"))
struct ArchivedClosureComparisonTests {
    @Test("No member of macOS 10.13.6 is gone and there again because 10.14.3 says whether its closure may escape", arguments: [
        "libswiftCore", "libswiftFoundation", "libswiftDispatch", "libswiftObjectiveC",
    ])
    func libraries(name: String) async throws {
        let installPath = "/System/Library/PrivateFrameworks/Swift/\(name).dylib"
        var snapshots: [ABISnapshot] = []
        for version in ["10.13.6", "10.14.3"] {
            let builder = try SwiftDiffableInterfaceBuilder(in: ArchivedSystem(version: version).machOFile(installedAt: installPath).upgradingSwiftMetadata())
            try await builder.prepare()
            snapshots.append(builder.snapshot())
        }
        #expect(snapshots.map { $0.unrecordedFacts.contains(.escapingClosures) } == [true, false])

        let diff = ABIDiffer().diff(old: snapshots[0], new: snapshots[1])
        let containerChanges = diff.types + diff.protocols + diff.typeExtensions + diff.protocolExtensions + diff.typeAliasExtensions + diff.conformanceExtensions
        let changesByScope = containerChanges.map(\.memberChanges) + [diff.globalVariables + diff.globalFunctions]
        for changes in changesByScope {
            func comparableKeys(_ status: ChangeStatus) -> Set<ABIKey> {
                Set(changes.filter { $0.status == status }.map { $0.key.without([.escapingClosures, .retroactiveConformances]) })
            }
            #expect(comparableKeys(.removed).intersection(comparableKeys(.added)) == [])
        }
    }
}
