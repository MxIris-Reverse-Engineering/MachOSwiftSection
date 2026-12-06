import Foundation
import Testing
import MachOKit
import MachOFoundation
@testable import MachOSwiftSection
@testable import SwiftSectionTestingSupport
import SwiftSectionFixtureSupport

/// Every record of the SwiftFixture fixture the ABI layer reads, walked
/// through the file and through the loaded image, compared with each other
/// and with the checked-in snapshot of its family.
///
/// A difference between the two readers is a reader bug. A difference from
/// the snapshot is a change in what the ABI layer reads: review it, then
/// record with `SNAPSHOT_TESTING_RECORD=all` (see `ABIModelSnapshotStore`).
@Suite
final class ABIModelSnapshotTests: MachOSwiftSectionFixtureTests, @unchecked Sendable {
    private static let store = ABIModelSnapshotStore(
        directory: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("__Snapshots__/ABIModelSnapshotTests")
    )

    @Test(arguments: ABIRecordFamily.readableFromEveryReader)
    func family(_ family: ABIRecordFamily) throws {
        let fileWalker = ABIRecordWalker(machO: machOFile)
        let fileRecords = fileWalker.walk(family)
        let imageRecords = ABIRecordWalker(machO: machOImage).walk(family)

        let symbolizer = try FixturePositionSymbolizer(machOFile: machOFile, recordStarts: fileWalker.recordStarts)
        let renderer = ABIRecordRenderer(symbolizer: symbolizer)
        let fileText = renderer.render(fileRecords)
        let imageText = renderer.render(imageRecords)

        #expect(fileText == imageText, "MachOFile and MachOImage read \(family.rawValue) differently, \(Self.firstDifference(fileText, imageText))")
        try expectSnapshot(fileText, family: family)
    }

    /// The runtime metadata of every non-generic fixture type, which only the
    /// loaded image can ask its accessor for. Walked twice: a value that
    /// differs between two walks of one process — an address that leaked
    /// into the record — fails here before it reaches the snapshot.
    @Test func runtimeMetadata() throws {
        let symbolizer = try FixturePositionSymbolizer(machOFile: machOFile, recordStarts: [:])
        let renderer = ABIRecordRenderer(symbolizer: symbolizer)
        let firstText = renderer.render(ABIRecordWalker(machO: machOImage).walk(.runtimeMetadata))
        let secondText = renderer.render(ABIRecordWalker(machO: machOImage).walk(.runtimeMetadata))

        #expect(firstText == secondText, "Two walks of the runtime metadata differ, \(Self.firstDifference(firstText, secondText))")

        // The values come from this process's Swift runtime, which ships with
        // the OS, so they belong to the macOS release the snapshot was
        // recorded on; on another major or minor version (CI's image may run
        // an older one) only the checks above and the well-formedness checks
        // run.
        let hostVersionURL = Self.store.directory.appendingPathComponent("runtimeMetadata.host-macos.txt")
        let operatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion
        let hostVersion = "\(operatingSystemVersion.majorVersion).\(operatingSystemVersion.minorVersion)"
        let recordsEverything = ProcessInfo.processInfo.environment["SNAPSHOT_TESTING_RECORD"] == "all"
        if recordsEverything, ABIModelSnapshotStore.fixtureCompilerVersion == ABIModelSnapshotStore.baseCompilerVersion {
            try hostVersion.write(to: hostVersionURL, atomically: true, encoding: .utf8)
        }
        let recordedHostVersion = try? String(contentsOf: hostVersionURL, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        try expectSnapshot(firstText, family: .runtimeMetadata, comparesWithSnapshot: recordedHostVersion == nil || recordedHostVersion == hostVersion)
    }

    private func expectSnapshot(_ text: String, family: ABIRecordFamily, comparesWithSnapshot: Bool = true, sourceLocation: SourceLocation = #_sourceLocation) throws {
        // A member that throws is recorded so the walk goes on, but a
        // snapshot must never hold one: recording it again would accept a
        // reader that started failing.
        let failures = text.components(separatedBy: "\n").filter { $0.contains("<error:") }
        #expect(failures.isEmpty, "the \(family.rawValue) walk read members that threw:\n\(failures.prefix(10).joined(separator: "\n"))", sourceLocation: sourceLocation)
        // A toolchain override replaces records by heading, so two records
        // sharing one could not be told apart.
        let headings = text.components(separatedBy: "\n").filter { !$0.isEmpty && !$0.hasPrefix(" ") }
        let repeatedHeadings = Dictionary(grouping: headings, by: { $0 }).filter { $0.value.count > 1 }.keys.sorted()
        #expect(repeatedHeadings.isEmpty, "the \(family.rawValue) walk has records sharing a heading:\n\(repeatedHeadings.prefix(10).joined(separator: "\n"))", sourceLocation: sourceLocation)
        guard comparesWithSnapshot else { return }

        switch try Self.store.check(text, family: family) {
        case .matched:
            break
        case .recorded(let url):
            Issue.record("Recorded the \(family.rawValue) snapshot at \(url.path); review it and run again.", sourceLocation: sourceLocation)
        case .mismatched(_, let firstDifference):
            Issue.record("The \(family.rawValue) walk differs from its snapshot, \(firstDifference)", sourceLocation: sourceLocation)
        }
    }

    private static func firstDifference(_ left: String, _ right: String) -> String {
        let leftLines = left.components(separatedBy: "\n")
        let rightLines = right.components(separatedBy: "\n")
        for index in 0 ..< max(leftLines.count, rightLines.count) {
            let leftLine = index < leftLines.count ? leftLines[index] : "<end>"
            let rightLine = index < rightLines.count ? rightLines[index] : "<end>"
            if leftLine != rightLine {
                return "first at line \(index + 1):\n  file:  \(leftLine)\n  image: \(rightLine)"
            }
        }
        return "only in line endings"
    }
}
