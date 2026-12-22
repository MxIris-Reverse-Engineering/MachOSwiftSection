import Foundation

/// The checked-in snapshots of the walk, one text file per record family,
/// shared by every Swift toolchain.
///
/// The base snapshot (`<family>.txt`) is recorded on the base toolchain — the
/// one CI builds with. When another toolchain lays out a record differently,
/// only that record is written to an override file of that toolchain
/// (`<family>.swift-<major>.<minor>.txt`); before comparing, the override's
/// records replace the base's records with the same heading, and a record
/// whose override body is `  <absent>` is dropped.
///
/// Recording follows the `SNAPSHOT_TESTING_RECORD` variable swift-snapshot-testing
/// reads too: `all` records every family, anything else (or nothing) records
/// a family only when its base snapshot is missing. On a toolchain other than
/// the base, recording writes only the records that differ from the base.
package struct ABIModelSnapshotStore {
    /// The toolchain the base snapshots are recorded on: Xcode 27.2, CI's
    /// and the development machines'.
    package static let baseCompilerVersion = "6.4"

    /// The toolchain that built the fixture being read — the one
    /// `SwiftFixtureBuild` compiled it with.
    package static var fixtureCompilerVersion: String {
        (try? SwiftFixtureBuild.standardProducts.get().compilerVersion) ?? baseCompilerVersion
    }

    package enum Outcome: Equatable {
        case matched
        case recorded(URL)
        case mismatched(expected: String, firstDifference: String)
    }

    private static let absentBody = "  <absent>"

    package let directory: URL

    package init(directory: URL) {
        self.directory = directory
    }

    package func baseURL(for family: ABIRecordFamily) -> URL {
        directory.appendingPathComponent("\(family.rawValue).txt")
    }

    package func overrideURL(for family: ABIRecordFamily, compilerVersion: String) -> URL {
        directory.appendingPathComponent("\(family.rawValue).swift-\(compilerVersion).txt")
    }

    /// Where a mismatching walk's text is left: `<family>.swift-<version>.actual.txt`.
    package func actualURL(for family: ABIRecordFamily, compilerVersion: String) -> URL {
        directory.appendingPathComponent("\(family.rawValue).swift-\(compilerVersion).actual.txt")
    }

    /// Compares `actual` with the stored snapshot of `family`, recording it
    /// when the environment asks for it or nothing is stored yet.
    package func check(
        _ actual: String,
        family: ABIRecordFamily,
        compilerVersion: String = ABIModelSnapshotStore.fixtureCompilerVersion,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> Outcome {
        let recordsEverything = environment["SNAPSHOT_TESTING_RECORD"] == "all"
        let baseURL = baseURL(for: family)
        let isBaseToolchain = compilerVersion == Self.baseCompilerVersion
        let baseText = try? String(contentsOf: baseURL, encoding: .utf8)

        guard let baseText else {
            guard isBaseToolchain else {
                return .mismatched(expected: "", firstDifference: "no base snapshot at \(baseURL.path); record it on Swift \(Self.baseCompilerVersion)")
            }
            try write(actual, to: baseURL)
            return .recorded(baseURL)
        }

        if recordsEverything {
            if isBaseToolchain {
                try write(actual, to: baseURL)
                return .recorded(baseURL)
            }
            let overrideURL = overrideURL(for: family, compilerVersion: compilerVersion)
            let overrideText = Self.differingBlocks(of: actual, from: baseText)
            if overrideText.isEmpty {
                try? FileManager.default.removeItem(at: overrideURL)
            } else {
                try write(overrideText, to: overrideURL)
            }
            return .recorded(overrideURL)
        }

        var expected = baseText
        if !isBaseToolchain,
           let overrideText = try? String(contentsOf: overrideURL(for: family, compilerVersion: compilerVersion), encoding: .utf8) {
            expected = Self.applying(overrideText, to: baseText)
        }
        if expected == actual {
            try? FileManager.default.removeItem(at: actualURL(for: family, compilerVersion: compilerVersion))
            return .matched
        }
        // What this toolchain read, beside the snapshot (not checked in): on
        // a machine without the base toolchain, CI uploads its copy, which is
        // the base to take over.
        try? write(actual, to: actualURL(for: family, compilerVersion: compilerVersion))
        return .mismatched(expected: expected, firstDifference: Self.firstDifference(between: expected, and: actual))
    }

    // MARK: - Blocks

    /// A rendered family split into top-level records, keyed by heading.
    private static func blocks(of text: String) -> [(heading: String, body: String)] {
        text.components(separatedBy: "\n\n").compactMap { block in
            let trimmed = block.trimmingCharacters(in: .newlines)
            guard !trimmed.isEmpty else { return nil }
            let heading = trimmed.prefix { $0 != "\n" }
            return (String(heading), trimmed)
        }
    }

    private static func joined(_ blocks: [(heading: String, body: String)]) -> String {
        blocks.map(\.body).joined(separator: "\n\n") + "\n"
    }

    static func applying(_ overrideText: String, to baseText: String) -> String {
        var result = blocks(of: baseText)
        for replacement in blocks(of: overrideText) {
            let isAbsence = replacement.body == replacement.heading + "\n" + absentBody
            if let index = result.firstIndex(where: { $0.heading == replacement.heading }) {
                if isAbsence { result.remove(at: index) } else { result[index] = replacement }
            } else if !isAbsence {
                result.append(replacement)
            }
        }
        result.sort { $0.heading < $1.heading }
        return joined(result)
    }

    static func differingBlocks(of actualText: String, from baseText: String) -> String {
        let base = blocks(of: baseText)
        let actual = blocks(of: actualText)
        let baseByHeading = Dictionary(base.map { ($0.heading, $0.body) }, uniquingKeysWith: { first, _ in first })
        let actualHeadings = Set(actual.map(\.heading))
        var differing = actual.filter { baseByHeading[$0.heading] != $0.body }
        for block in base where !actualHeadings.contains(block.heading) {
            differing.append((block.heading, block.heading + "\n" + absentBody))
        }
        differing.sort { $0.heading < $1.heading }
        return differing.isEmpty ? "" : joined(differing)
    }

    private static func firstDifference(between expected: String, and actual: String) -> String {
        let expectedLines = expected.components(separatedBy: "\n")
        let actualLines = actual.components(separatedBy: "\n")
        for index in 0 ..< max(expectedLines.count, actualLines.count) {
            let expectedLine = index < expectedLines.count ? expectedLines[index] : "<end>"
            let actualLine = index < actualLines.count ? actualLines[index] : "<end>"
            if expectedLine != actualLine {
                return "line \(index + 1):\n  expected: \(expectedLine)\n  actual:   \(actualLine)"
            }
        }
        return "texts differ only in line endings"
    }

    private func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }
}
