import Foundation
import Testing
import SwiftSectionFixtureSupport

/// The pieces of the walk that do not read the fixture: how a record is
/// built, and how a family's snapshot is stored for several toolchains.
@Suite
struct ABIRecordWalkSupportTests {
    private struct ReadFailure: Error, CustomStringConvertible {
        var description: String { "unreadable" }
    }

    @Test func aThrowingMemberIsRecordedAsAFailureAndTheWalkGoesOn() {
        let record = makeRecord("Sample", at: nil) { record in
            record.value("before") { 1 }
            record.value("broken") { () throws -> Int in throw ReadFailure() }
            record.value("after") { "still read" }
        }

        #expect(record.fields == [
            ABIRecordField(name: "before", value: .signed(1)),
            ABIRecordField(name: "broken", value: .failure("unreadable")),
            ABIRecordField(name: "after", value: .text("still read")),
        ])
    }

    @Test func aLayoutReadsAsItsScalarFieldsWithFlagWordsInHex() {
        struct Flags: RawRepresentable { let rawValue: UInt32 }
        struct Layout { let flags: Flags; let count: UInt32; let nested: (UInt16, Int8) }
        let record = makeRecord("Sample", at: nil) { record in
            record.layout { Layout(flags: Flags(rawValue: 0x51), count: 3, nested: (7, -1)) }
        }

        #expect(record.fields == [
            ABIRecordField(name: "layout.flags", value: .bits(0x51)),
            ABIRecordField(name: "layout.count", value: .unsigned(3)),
            ABIRecordField(name: "layout.nested.0", value: .unsigned(7)),
            ABIRecordField(name: "layout.nested.1", value: .signed(-1)),
        ])
    }

    // MARK: - Snapshots across toolchains

    private static let otherCompilerVersion = "9.9"
    private static let base = "First\n  value: 1\n\nSecond\n  value: 2\n\nThird\n  value: 3\n"

    private func makeStore() throws -> ABIModelSnapshotStore {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ABIModelSnapshotStoreTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = ABIModelSnapshotStore(directory: directory)
        try Self.base.write(to: store.baseURL(for: .protocols), atomically: true, encoding: .utf8)
        return store
    }

    @Test func aToolchainOverrideReplacesOnlyTheRecordsItNames() throws {
        let store = try makeStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let override = "Second\n  value: 20\n\nThird\n  <absent>\n"
        try override.write(to: store.overrideURL(for: .protocols, compilerVersion: Self.otherCompilerVersion), atomically: true, encoding: .utf8)

        let actual = "First\n  value: 1\n\nSecond\n  value: 20\n"
        #expect(try store.check(actual, family: .protocols, compilerVersion: Self.otherCompilerVersion, environment: [:]) == .matched)
        #expect(try store.check(Self.base, family: .protocols, compilerVersion: ABIModelSnapshotStore.baseCompilerVersion, environment: [:]) == .matched)
    }

    @Test func recordingOnAnotherToolchainWritesOnlyTheDifferingRecords() throws {
        let store = try makeStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        // Sorted by heading, as the renderer writes a family.
        let actual = "First\n  value: 1\n\nFourth\n  value: 4\n\nSecond\n  value: 20\n"

        let outcome = try store.check(actual, family: .protocols, compilerVersion: Self.otherCompilerVersion, environment: ["SNAPSHOT_TESTING_RECORD": "all"])

        let overrideURL = store.overrideURL(for: .protocols, compilerVersion: Self.otherCompilerVersion)
        #expect(outcome == .recorded(overrideURL))
        #expect(try String(contentsOf: overrideURL, encoding: .utf8) == "Fourth\n  value: 4\n\nSecond\n  value: 20\n\nThird\n  <absent>\n")
        #expect(try String(contentsOf: store.baseURL(for: .protocols), encoding: .utf8) == Self.base)
        #expect(try store.check(actual, family: .protocols, compilerVersion: Self.otherCompilerVersion, environment: [:]) == .matched)
    }

    @Test func aMismatchLeavesWhatWasReadBesideTheSnapshotUntilItMatches() throws {
        let store = try makeStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let changed = Self.base.replacingOccurrences(of: "value: 2", with: "value: 5")
        let actualURL = store.actualURL(for: .protocols, compilerVersion: ABIModelSnapshotStore.baseCompilerVersion)

        _ = try store.check(changed, family: .protocols, compilerVersion: ABIModelSnapshotStore.baseCompilerVersion, environment: [:])
        #expect(try String(contentsOf: actualURL, encoding: .utf8) == changed)

        _ = try store.check(Self.base, family: .protocols, compilerVersion: ABIModelSnapshotStore.baseCompilerVersion, environment: [:])
        #expect(!FileManager.default.fileExists(atPath: actualURL.path))
    }

    @Test func aChangedRecordIsReportedWithItsFirstDifferingLine() throws {
        let store = try makeStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }

        let outcome = try store.check(Self.base.replacingOccurrences(of: "value: 2", with: "value: 5"), family: .protocols, compilerVersion: ABIModelSnapshotStore.baseCompilerVersion, environment: [:])

        guard case .mismatched(_, let firstDifference) = outcome else {
            Issue.record("expected a mismatch, got \(outcome)")
            return
        }
        #expect(firstDifference.contains("line 5"))
        #expect(firstDifference.contains("value: 5"))
    }
}
