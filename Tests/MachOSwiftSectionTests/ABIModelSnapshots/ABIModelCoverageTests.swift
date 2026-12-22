import Foundation
import Testing
import SwiftSectionFixtureSupport

/// Every public member of `Sources/ABI/MachOSwiftSection/Models/` is read
/// by the walk, tested by a hand-written suite, or allowlisted with a reason.
///
/// The walk's coverage is read from the describers' source
/// (`WalkerCoverageScanner`): a member a describer reads lands in the
/// snapshot, so reading it there is testing it. A member the walk cannot
/// reach — runtime-only metadata, a fixture a suite compiles itself — is
/// covered by a suite declaring `HandWrittenCoverage`. What neither can test
/// stays in `CoverageAllowlistEntries` with its `SentinelReason`.
///
/// To cover a new public member: read it in its type's `describe(_:)`
/// under `Sources/TestSupport/SwiftSectionFixtureSupport/ABIRecordWalk/Describers/`
/// and record the snapshot again.
@Suite
struct ABIModelCoverageTests {
    private static let packageRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent() // ABIModelSnapshots
        .deletingLastPathComponent() // MachOSwiftSectionTests
        .deletingLastPathComponent() // Tests
        .deletingLastPathComponent() // package root

    private static let modelsRoot = packageRoot.appendingPathComponent("Sources/ABI/MachOSwiftSection/Models")
    private static let walkerRoot = packageRoot.appendingPathComponent("Sources/TestSupport/SwiftSectionFixtureSupport/ABIRecordWalk")
    private static let testsRoot = packageRoot.appendingPathComponent("Tests/MachOSwiftSectionTests")

    @Test func everyPublicMemberIsDescribedOrHandWritten() throws {
        let allowlist = CoverageAllowlistEntries.keys
        let expected = try PublicMemberScanner(sourceRoot: Self.modelsRoot).scan(applyingAllowlist: allowlist)
        let described = try WalkerCoverageScanner(walkerSourceRoot: Self.walkerRoot).coveredKeys()
        let declarations = try HandWrittenCoverageScanner(testSourceRoot: Self.testsRoot).declarations()
        let handWritten = Set(declarations.flatMap { declaration in
            declaration.coveredMemberNames.map { MethodKey(typeName: declaration.testedTypeName, memberName: $0) }
        })

        let missing = expected.subtracting(described).subtracting(handWritten)
        #expect(
            missing.isEmpty,
            """
            These public members of MachOSwiftSection/Models are read by no describer, \
            tested by no HandWrittenCoverage suite and allowlisted nowhere:
            \(missing.sorted().map { "  \($0)" }.joined(separator: "\n"))
            """
        )

        // An allowlist entry says nothing tests the member; once a describer
        // reads it or a hand-written suite declares it, the entry is stale
        // and would hide the member's coverage being lost again. An entry
        // saying the fixture lacks the record stays even when a describer is
        // written for it: the walk finds nothing to read until the fixture
        // grows one.
        let fixtureLacksRecord = Set(CoverageAllowlistEntries.entries.compactMap { entry -> MethodKey? in
            if case .sentinel(.needsFixtureExtension) = entry.kind { return entry.key }
            return nil
        })
        let staleAllowlistEntries = allowlist.subtracting(fixtureLacksRecord).intersection(described.union(handWritten))
        #expect(
            staleAllowlistEntries.isEmpty,
            """
            These CoverageAllowlistEntries are covered after all — remove them:
            \(staleAllowlistEntries.sorted().map { "  \($0)" }.joined(separator: "\n"))
            """
        )

        // A describer reading a member that no longer exists does not compile;
        // a hand-written declaration naming one is only a string.
        let allModelKeys = try PublicMemberScanner(sourceRoot: Self.modelsRoot).scan()
        let stale = handWritten.subtracting(allModelKeys)
        #expect(
            stale.isEmpty,
            """
            HandWrittenCoverage suites name members MachOSwiftSection/Models does not declare:
            \(stale.sorted().map { "  \($0)" }.joined(separator: "\n"))
            """
        )

        let unread = declarations.filter { !$0.unreadMemberNames.isEmpty }
        #expect(
            unread.isEmpty,
            """
            HandWrittenCoverage suites declare members their body never reads:
            \(unread.map { "  \($0.suiteName): \($0.unreadMemberNames.sorted().joined(separator: ", "))" }.joined(separator: "\n"))
            """
        )
    }
}
