import Foundation
import LegacySwiftMetadata
import MachOBase
import MachOKit
import SnapshotTesting
import Testing

/// What the rewrite makes of every old file in the archive, so that a change
/// meant to leave its output alone can show that it does.
///
/// A line has the install path, the copy's `LC_UUID`, which is derived from
/// every byte of the copy, the facts the file does not record, and how many
/// records were skipped. After a change meant to alter the output, record the
/// lines again with `SNAPSHOT_TESTING_RECORD=all` and review the difference.
@Suite(.enabled(if: ArchivedSystem.isArchiveAvailable, "needs the archived macOS 10.12 to 10.15 files"))
struct ArchivedUpgradeSnapshotTests {
    @Test("Every old file is rewritten to the same bytes as before", arguments: [
        ("10.12.6", 29),
        ("10.13.6", 39),
        ("10.14.3", 57),
    ])
    func everyUpgradedFile(version: String, fileCount: Int) throws {
        var lines: [String] = []
        try ArchivedSystem(version: version).forEachMachOFile { installPath, machOFile in
            let upgradedFile = try machOFile.upgradingSwiftMetadata()
            guard let source = upgradedFile.upgradedSwiftMetadataSource else { return }
            let uuid = try #require(upgradedFile.loadCommands.info(of: LoadCommand.uuid)?.uuid, "the copy of \(installPath) has no UUID")
            lines.append("\(installPath) \(uuid.uuidString) facts=0x\(String(source.unrecordedFacts.rawValue, radix: 16)) skipped=\(source.skippedRecords.count)")
        }
        #expect(lines.count == fileCount)
        assertSnapshot(of: lines.sorted().joined(separator: "\n"), as: .lines, named: version)
    }
}
