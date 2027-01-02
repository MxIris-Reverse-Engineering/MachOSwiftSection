import Foundation
import Testing

/// What an old file says is read as records, through `LegacyImageContext`: a
/// layout of its own for each, whose fields and methods tell what a reference
/// leads to. `RecordFields` gives no more than the address of a field. It is
/// for the code that writes a record, which has none to read yet.
///
/// Read with it, a reference is a number again, and what the number means is
/// spread over whoever needs it, as it was before the records had types.
@Suite
struct LegacyRecordReadingScanTests {
    /// How often code outside `Emission/` uses it, all of it to write. To be
    /// lowered with the uses, and never raised for a reader.
    private static let usesByWriters = [
        "Swift3/Swift3AssociatedTypeRecords.swift": 5,
        "Swift4_2/Swift4_2ReflectionRecords.swift": 2,
    ]

    @Test("only code that writes a record works out where its fields are")
    func onlyWritersUseRecordFields() throws {
        var linesByFile: [String: [Int]] = [:]
        var scannedFileCount = 0
        for (path, contents) in try Self.sourceFiles() {
            scannedFileCount += 1
            guard !path.hasPrefix("Emission/"), path != "Image/RecordFields.swift" else { continue }
            let lines = Self.linesUsingRecordFields(in: contents)
            if !lines.isEmpty {
                linesByFile[path] = lines
            }
        }
        #expect(scannedFileCount > 50)
        for path in Set(linesByFile.keys).union(Self.usesByWriters.keys).sorted() {
            let lines = linesByFile[path] ?? []
            #expect(
                lines.count == Self.usesByWriters[path, default: 0],
                "\(path) uses RecordFields on the lines \(lines). Read a record with `image.record(at:)`; for one use less by a writer, lower the number here."
            )
        }
    }

    /// The scan must be able to see a use, and must not invent one: its silence
    /// proves nothing otherwise.
    @Test("the scan sees a use of RecordFields and nothing else")
    func theScanDiscriminates() {
        #expect(Self.linesUsingRecordFields(in: """
        let fields = RecordFields<FieldDescriptor.Layout>(at: address)
        // RecordFields is for writing.
        let size = RecordFields<Header>.size + RecordFields<Entry>.size
        func end(of fields: RecordFields<Header>) {}
        var next: RecordFields = RecordFields(at: fields.end) // RecordFields
        """) == [1, 3, 3, 4, 5, 5])
        #expect(Self.linesUsingRecordFields(in: """
        /// Like ``RecordFields``.
        let recordFields = descriptor.fieldRecords
        let fields = SwiftRecordFieldsReader(at: address)
        """).isEmpty)
    }

    private static let recordFieldsExpression = try! NSRegularExpression(pattern: #"\bRecordFields\b"#)

    /// The line of each use, once for every use on it.
    private static func linesUsingRecordFields(in contents: String) -> [Int] {
        contents.components(separatedBy: .newlines).enumerated().flatMap { lineIndex, line in
            let code = line.range(of: "//").map { String(line[..<$0.lowerBound]) } ?? line
            let useCount = recordFieldsExpression.numberOfMatches(in: code, range: NSRange(code.startIndex..., in: code))
            return Array(repeating: lineIndex + 1, count: useCount)
        }
    }

    /// Every file of the module, by its path in there.
    private static func sourceFiles() throws -> [(path: String, contents: String)] {
        let moduleDirectory = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // LegacySwiftMetadataTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // package root
            .appendingPathComponent("Sources/ABI/LegacySwiftMetadata")
        let enumerator = try #require(FileManager.default.enumerator(at: moduleDirectory, includingPropertiesForKeys: nil))
        var files: [(path: String, contents: String)] = []
        for case let fileURL as URL in enumerator where fileURL.pathExtension == "swift" {
            let path = fileURL.path.replacingOccurrences(of: moduleDirectory.path + "/", with: "")
            files.append((path: path, contents: try String(contentsOf: fileURL, encoding: .utf8)))
        }
        return files
    }
}
