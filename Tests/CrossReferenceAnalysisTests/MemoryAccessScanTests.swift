import Foundation
import Testing

/// Every read of image memory in this package's cross-reference modules —
/// `SwiftCodeReferences`, the Swift layer, `CrossReferenceAnalysis`, the
/// facade, and `AnnotatedDisassembly` — goes through `CrossReferenceMemory`,
/// so that
/// an analyzer can read images that were never loaded. The one reader that
/// turns an address into a pointer, `InProcessCrossReferenceMemory`, lives in
/// MachOKitExtensions with the core; it and MachOObjCSection's
/// `ObjCCodeReferences` keep scans of their own.
@Suite
struct MemoryAccessScanTests {
    @Test func crossReferenceAnalysisReadsMemoryOnlyThroughCrossReferenceMemory() throws {
        var offendingLines: [String] = []
        let files = try Self.moduleSourceFiles()
        for fileURL in files {
            let contents = try String(contentsOf: fileURL, encoding: .utf8)
            for (lineNumber, line) in contents.components(separatedBy: .newlines).enumerated() {
                let code = line.trimmingCharacters(in: .whitespaces)
                guard !code.hasPrefix("//"), Self.turnsAnAddressIntoAPointer(code) else { continue }
                offendingLines.append("\(fileURL.lastPathComponent):\(lineNumber + 1): \(code)")
            }
        }
        #expect(offendingLines.isEmpty, "read through `CrossReferenceMemory`:\n\(offendingLines.joined(separator: "\n"))")
    }

    /// The scan must see a pointer made from an address, and nothing else —
    /// its silence proves nothing otherwise.
    @Test func theScanDiscriminates() {
        #expect(Self.turnsAnAddressIntoAPointer("guard let slot = UnsafeRawPointer(bitPattern: address) else {"))
        #expect(Self.turnsAnAddressIntoAPointer("let name = UnsafePointer<CChar>(bitPattern: string)"))
        #expect(Self.turnsAnAddressIntoAPointer("UnsafeMutableRawPointer(bitPattern: 0x1000)"))
        #expect(!Self.turnsAnAddressIntoAPointer("let key = UInt(bitPattern: pointer)"))
        #expect(!Self.turnsAnAddressIntoAPointer("UInt(bitPattern: Int(bitPattern: UInt(address)) &+ slide)"))
        #expect(!Self.turnsAnAddressIntoAPointer("let raw = UnsafeRawPointer(bytes + index)"))
    }

    private static let pointerFromAddress = try! NSRegularExpression(pattern: #"Unsafe(Mutable)?(Raw)?Pointer(<[^>]*>)?\(bitPattern:"#)

    private static func turnsAnAddressIntoAPointer(_ code: String) -> Bool {
        pointerFromAddress.firstMatch(in: code, range: NSRange(code.startIndex..., in: code)) != nil
    }

    /// Every Swift file of the package's cross-reference modules.
    private static func moduleSourceFiles() throws -> [URL] {
        let analysisDirectory = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // CrossReferenceAnalysisTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // package root
            .appendingPathComponent("Sources/Analysis")
        var files: [URL] = []
        // Each module with the fewest files it has, so that a module that
        // moved away is noticed rather than scanned as empty.
        for (moduleName, minimumFileCount) in [("SwiftCodeReferences", 5), ("CrossReferenceAnalysis", 10), ("AnnotatedDisassembly", 3)] {
            let moduleDirectory = analysisDirectory.appendingPathComponent(moduleName)
            let enumerator = try #require(FileManager.default.enumerator(at: moduleDirectory, includingPropertiesForKeys: nil))
            let filesBefore = files.count
            for case let fileURL as URL in enumerator where fileURL.pathExtension == "swift" {
                files.append(fileURL)
            }
            #expect(files.count - filesBefore >= minimumFileCount, "found only \(files.count - filesBefore) sources in \(moduleName)")
        }
        #expect(files.count > 10, "found only \(files.count) sources under \(analysisDirectory.path)")
        return files
    }
}
