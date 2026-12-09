import Foundation
import Testing

/// Every suite that reads ``RuntimeBuiltProbe``'s image declares
/// `ExclusiveImageAccess(RuntimeBuiltProbe.moduleName)`: a one-sided
/// declaration excludes nothing, so one suite that forgets it runs beside
/// the suites asserting on what the process derived from the image.
@Suite
struct ProbeImageExclusivityScanTests {
    private static let exclusivityTrait = "ExclusiveImageAccess(RuntimeBuiltProbe.moduleName)"

    @Test func everySuiteReadingTheProbeDeclaresExclusiveAccess() throws {
        let fileURLs = try Self.targetSourceFiles()
        try #require(fileURLs.contains { $0.lastPathComponent == "RuntimeBuiltThunkFixtureTests.swift" }, "not this target's directory")
        var offendingSuites: [String] = []
        for fileURL in fileURLs where fileURL.lastPathComponent != "ProbeImageExclusivityScanTests.swift" {
            let contents = try String(contentsOf: fileURL, encoding: .utf8)
            offendingSuites += Self.suitesMissingTheTrait(in: contents).map { "\(fileURL.lastPathComponent):\($0)" }
        }
        #expect(offendingSuites.isEmpty, "declare `\(Self.exclusivityTrait)` on:\n\(offendingSuites.joined(separator: "\n"))")
    }

    /// The scan must see a suite without the trait in a file reading the
    /// probe, and nothing else — its silence proves nothing otherwise.
    @Test func theScanDiscriminates() {
        let reading = "let machOFile = try RuntimeBuiltProbe.machOFile(.stripped)"
        #expect(Self.suitesMissingTheTrait(in: "@Suite\nstruct A {\n\(reading)\n}") == [1])
        #expect(Self.suitesMissingTheTrait(in: "@Suite(.serialized)\nstruct A {\n\(reading)\n}") == [1])
        #expect(Self.suitesMissingTheTrait(in: "@Suite(\(Self.exclusivityTrait))\nstruct A {\n\(reading)\n}").isEmpty)
        #expect(Self.suitesMissingTheTrait(in: "@Suite\nstruct A {\nlet name = \"_$s17RuntimeBuiltProbe13ClosureHolderCN\"\n}").isEmpty, "a name alone reads no image")
    }

    /// The line numbers of the `@Suite` attributes without the trait, when
    /// the file reads the probe's image at all.
    private static func suitesMissingTheTrait(in contents: String) -> [Int] {
        let readsTheProbe = ["RuntimeBuiltProbe.machOFile(", "RuntimeBuiltProbe.libraryURL(", "RuntimeBuiltProbe.loadedImage("]
            .contains { contents.contains($0) }
        guard readsTheProbe else { return [] }
        var lineNumbers: [Int] = []
        for (index, line) in contents.components(separatedBy: .newlines).enumerated() {
            let code = line.trimmingCharacters(in: .whitespaces)
            guard code.hasPrefix("@Suite"), !code.contains(exclusivityTrait) else { continue }
            lineNumbers.append(index + 1)
        }
        return lineNumbers
    }

    private static func targetSourceFiles() throws -> [URL] {
        let targetDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()  // SwiftThunkAnalysisTests
        return try FileManager.default
            .contentsOfDirectory(at: targetDirectory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
    }
}
