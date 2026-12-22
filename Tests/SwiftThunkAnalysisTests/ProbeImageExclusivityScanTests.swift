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
        // A type holding `@Test` functions is a suite without the attribute,
        // and a `@Test` function outside every type is a test of its own:
        // both read the image as surely as a declared suite.
        let test = "    @Test func reads() throws {\n        \(reading)\n    }"
        #expect(Self.suitesMissingTheTrait(in: "struct A {\n\(test)\n}") == [1], "an implicit suite")
        #expect(Self.suitesMissingTheTrait(in: "final class A: Base {\n    class func make() {}\n\(test)\n}") == [1], "`class func` declares no type")
        #expect(Self.suitesMissingTheTrait(in: "@Test func reads() throws {\n\(reading)\n}") == [1], "a test outside every type")
        #expect(Self.suitesMissingTheTrait(in: "@Test(\(Self.exclusivityTrait)) func reads() throws {\n\(reading)\n}").isEmpty, "the trait on the test itself")
        #expect(Self.suitesMissingTheTrait(in: "@Suite(\(Self.exclusivityTrait))\nstruct A {\n    struct B {\n\(test)\n    }\n}").isEmpty, "the trait is recursive")
        #expect(Self.suitesMissingTheTrait(in: "enum Helper {\n    static let name = \"{\"\n}\n@Suite(\(Self.exclusivityTrait))\nstruct A {\n\(test)\n}").isEmpty, "a type with no test is no suite, and a brace in a string opens nothing")
        #expect(Self.suitesMissingTheTrait(in: "@Suite(\(Self.exclusivityTrait))\nstruct A {}\nextension A {\n\(test)\n}").isEmpty, "an extension of a declared suite")
        #expect(Self.suitesMissingTheTrait(in: "struct A {}\nextension A {\n\(test)\n}") == [2], "an extension of an implicit suite")
    }

    /// The lines to put the trait on, when the file reads the probe's image
    /// at all: every `@Suite` attribute without it; the declaration of the
    /// outermost type holding `@Test` functions inside no declared suite —
    /// a suite all the same, the testing library makes one of it; and every
    /// `@Test` outside every type that does not carry the trait itself
    /// (`ExclusiveImageAccess` is a test trait too). A declared suite's
    /// trait reaches the types nested in it: the trait is recursive.
    ///
    /// Attributes are read one line each, the way these files write them;
    /// braces are counted outside string literals and line comments.
    private static func suitesMissingTheTrait(in contents: String) -> [Int] {
        let readsTheProbe = ["RuntimeBuiltProbe.machOFile(", "RuntimeBuiltProbe.libraryURL(", "RuntimeBuiltProbe.loadedImage("]
            .contains { contents.contains($0) }
        guard readsTheProbe else { return [] }
        let lines = contents.components(separatedBy: .newlines)
        // An extension is a declared suite when the type it extends is one.
        let declaredSuiteNames = Set(lines.indices.compactMap { lineIndex -> String? in
            guard let declaration = typeDeclaration(in: lines[lineIndex]), declaration.keyword != "extension",
                  isAttributedAsSuite(declarationAt: lineIndex, in: lines)
            else { return nil }
            return declaration.name
        })
        var lineNumbers: Set<Int> = []
        var openTypes: [OpenType] = []
        var depth = 0
        var isInsideMultilineString = false
        for (lineIndex, line) in lines.enumerated() {
            openTypes.removeAll { $0.hasOpened && depth < $0.bodyDepth }
            let code = line.trimmingCharacters(in: .whitespaces)
            if code.hasPrefix("@Suite"), !code.contains(exclusivityTrait) {
                lineNumbers.insert(lineIndex + 1)
            }
            if let declaration = typeDeclaration(in: line) {
                let isDeclaredSuite = declaration.keyword == "extension"
                    ? declaredSuiteNames.contains(declaration.name)
                    : isAttributedAsSuite(declarationAt: lineIndex, in: lines)
                openTypes.append(OpenType(lineNumber: lineIndex + 1, bodyDepth: depth + 1, isDeclaredSuite: isDeclaredSuite))
            }
            if code.hasPrefix("@Test"), !code.contains(exclusivityTrait), !openTypes.contains(where: \.isDeclaredSuite) {
                lineNumbers.insert(openTypes.first?.lineNumber ?? lineIndex + 1)
            }
            let braces = braceCount(of: line, isInsideMultilineString: &isInsideMultilineString)
            for openTypeIndex in openTypes.indices where depth + braces.peak >= openTypes[openTypeIndex].bodyDepth {
                openTypes[openTypeIndex].hasOpened = true
            }
            depth += braces.balance
        }
        return lineNumbers.sorted()
    }

    /// A type whose body the scan is inside, or is about to enter.
    private struct OpenType {
        let lineNumber: Int
        /// The brace depth inside its body.
        let bodyDepth: Int
        let isDeclaredSuite: Bool
        /// Whether its opening brace was seen: a declaration may put it on a
        /// later line, and before that the type has not been left.
        var hasOpened = false
    }

    private static let typeDeclarationPattern =
        #"^\s*(?:@\w+(?:\([^)]*\))?\s+)*(?:(?:public|private|fileprivate|internal|package|final|open|indirect|nonisolated)\s+)*(struct|class|actor|enum|extension)\s+([A-Za-z_][A-Za-z0-9_.]*)"#

    /// The keyword and name a line declares a type with; `nil` for any other
    /// line, `class func` and `class var` included.
    private static func typeDeclaration(in line: String) -> (keyword: String, name: String)? {
        guard let pattern = try? Regex(typeDeclarationPattern),
              let match = try? pattern.prefixMatch(in: line),
              let keyword = match.output[1].substring, let name = match.output[2].substring,
              !["func", "var", "let", "subscript", "init"].contains(name)
        else { return nil }
        return (String(keyword), String(name))
    }

    /// Whether a `@Suite` attribute stands on the declaration's line or on
    /// the attribute lines right above it.
    private static func isAttributedAsSuite(declarationAt lineIndex: Int, in lines: [String]) -> Bool {
        if lines[lineIndex].contains("@Suite") { return true }
        var attributeIndex = lineIndex - 1
        while attributeIndex >= 0 {
            let code = lines[attributeIndex].trimmingCharacters(in: .whitespaces)
            guard code.hasPrefix("@") else { return false }
            if code.hasPrefix("@Suite") { return true }
            attributeIndex -= 1
        }
        return false
    }

    /// How far the line moves the brace depth, and the furthest it goes
    /// above where the line starts, braces in strings and comments aside.
    private static func braceCount(of line: String, isInsideMultilineString: inout Bool) -> (balance: Int, peak: Int) {
        let characters = Array(line)
        var balance = 0
        var peak = 0
        var isInsideString = false
        var characterIndex = 0
        func startsTripleQuote(at index: Int) -> Bool {
            index + 2 < characters.count && characters[index] == "\"" && characters[index + 1] == "\"" && characters[index + 2] == "\""
        }
        while characterIndex < characters.count {
            let character = characters[characterIndex]
            if isInsideMultilineString {
                if startsTripleQuote(at: characterIndex) {
                    isInsideMultilineString = false
                    characterIndex += 3
                    continue
                }
            } else if isInsideString {
                if character == "\\" {
                    characterIndex += 2
                    continue
                }
                if character == "\"" { isInsideString = false }
            } else if startsTripleQuote(at: characterIndex) {
                isInsideMultilineString = true
                characterIndex += 3
                continue
            } else if character == "\"" {
                isInsideString = true
            } else if character == "/", characterIndex + 1 < characters.count, characters[characterIndex + 1] == "/" {
                break
            } else if character == "{" {
                balance += 1
                peak = max(peak, balance)
            } else if character == "}" {
                balance -= 1
            }
            characterIndex += 1
        }
        return (balance, peak)
    }

    private static func targetSourceFiles() throws -> [URL] {
        let targetDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()  // SwiftThunkAnalysisTests
        return try FileManager.default
            .contentsOfDirectory(at: targetDirectory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
    }
}
