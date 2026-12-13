import Foundation
import Testing

/// `SwiftSectionUtilities` is for this package's own modules: nothing in it is
/// `public` or `open`, and no module re-exports it.
///
/// It is not a product, but a target's module still sits in the build
/// directory beside the products that depend on it, so a downstream can write
/// `import SwiftSectionUtilities` all the same — and until it was scoped, the
/// ABI model re-exported it to every `import MachOSwiftSection`. What keeps it
/// private is that such an import finds nothing to use. One `public` added
/// later would quietly become API again (the throwing `init(bitPattern:)`
/// shadowed the standard library's failable one in every downstream module
/// while it was public in MachOKitExtensions), hence a scan rather than a
/// review note.
@Suite
struct PackageScopedUtilitiesScanTests {
    @Test("nothing in SwiftSectionUtilities is public or open")
    func noPublicDeclarations() throws {
        let files = try Self.swiftFiles(under: Self.utilitiesDirectory)
        #expect(files.count >= 5, "found only \(files.count) sources under \(Self.utilitiesDirectory.path)")
        var offendingLines: [String] = []
        for fileURL in files {
            let contents = try String(contentsOf: fileURL, encoding: .utf8)
            for (lineNumber, line) in contents.components(separatedBy: .newlines).enumerated() {
                let code = line.trimmingCharacters(in: .whitespaces)
                guard !code.hasPrefix("//"), Self.declaresPublicly(code) else { continue }
                offendingLines.append("\(fileURL.lastPathComponent):\(lineNumber + 1): \(code)")
            }
        }
        #expect(
            offendingLines.isEmpty,
            """
            declare it `package`: SwiftSectionUtilities is for this package's own modules
            \(offendingLines.joined(separator: "\n"))
            """
        )
    }

    @Test("no module re-exports SwiftSectionUtilities")
    func noReexport() throws {
        let files = try Self.swiftFiles(under: Self.sourcesDirectory)
        #expect(files.count > 100, "found only \(files.count) sources under \(Self.sourcesDirectory.path)")
        var offendingLines: [String] = []
        for fileURL in files {
            let contents = try String(contentsOf: fileURL, encoding: .utf8)
            for (lineNumber, line) in contents.components(separatedBy: .newlines).enumerated() {
                let code = line.trimmingCharacters(in: .whitespaces)
                guard !code.hasPrefix("//"), Self.reexportsUtilities(code) else { continue }
                offendingLines.append("\(fileURL.lastPathComponent):\(lineNumber + 1): \(code)")
            }
        }
        #expect(
            offendingLines.isEmpty,
            """
            import SwiftSectionUtilities in the file that uses it instead of re-exporting it:
            \(offendingLines.joined(separator: "\n"))
            """
        )
    }

    /// The scans must be able to see what they look for, and must not invent
    /// it — their silence proves nothing otherwise.
    @Test("the scans see a public declaration and a re-export, and nothing else")
    func theScansDiscriminate() {
        #expect(Self.declaresPublicly("public func or<Value>(_ optional: Value?) -> Value?"))
        #expect(Self.declaresPublicly("public struct OffsetEnumeratedSequence<Base: Collection>: Sequence {"))
        #expect(Self.declaresPublicly("@inlinable public func aligned(to alignment: Self) -> Self {"))
        #expect(Self.declaresPublicly("@_transparent @_alwaysEmitIntoClient public func or<Value>("))
        #expect(Self.declaresPublicly("static public let shared = Registry()"))
        #expect(Self.declaresPublicly("public(set) var count = 0"))
        #expect(Self.declaresPublicly("open class Base {"))
        #expect(Self.declaresPublicly("public macro Layout() = #externalMacro(module: \"SwiftSectionMacros\", type: \"LayoutMacro\")"))

        #expect(!Self.declaresPublicly("package func or<Value>(_ optional: Value?) -> Value?"))
        #expect(!Self.declaresPublicly("#log(.error, \"cycle detected at \\(next, privacy: .public)\")"))
        #expect(!Self.declaresPublicly("let openFiles = descriptors.filter(\\.isOpen)"))
        #expect(!Self.declaresPublicly("package var publicName: String"))

        #expect(Self.reexportsUtilities("@_exported import SwiftSectionUtilities"))
        #expect(Self.reexportsUtilities("@_exported public import SwiftSectionUtilities"))
        #expect(!Self.reexportsUtilities("import SwiftSectionUtilities"))
        #expect(!Self.reexportsUtilities("@_exported import MachOBase"))
        #expect(!Self.reexportsUtilities("@_exported import SwiftSectionUtilitiesExtras"))
    }

    /// Attributes, then any other modifiers, then the access level: where a
    /// declaration spells it.
    private static let publicDeclaration = try! NSRegularExpression(
        pattern: #"^(@\S+\s+)*((static|class|final|nonisolated|override|mutating|nonmutating|convenience|required|indirect|lazy|dynamic|consuming|borrowing)\s+)*(public|open)(\s|\()"#
    )

    private static let utilitiesReexport = try! NSRegularExpression(
        pattern: #"@_exported\s+(\w+\s+)?import\s+SwiftSectionUtilities(?![A-Za-z0-9_])"#
    )

    private static func declaresPublicly(_ code: String) -> Bool {
        publicDeclaration.firstMatch(in: code, range: NSRange(code.startIndex..., in: code)) != nil
    }

    private static func reexportsUtilities(_ code: String) -> Bool {
        utilitiesReexport.firstMatch(in: code, range: NSRange(code.startIndex..., in: code)) != nil
    }

    private static var sourcesDirectory: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // SwiftInterfaceTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // package root
            .appendingPathComponent("Sources")
    }

    private static var utilitiesDirectory: URL {
        sourcesDirectory
            .appendingPathComponent("Support")
            .appendingPathComponent("SwiftSectionUtilities")
    }

    private static func swiftFiles(under directory: URL) throws -> [URL] {
        let enumerator = try #require(FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil))
        var files: [URL] = []
        for case let fileURL as URL in enumerator where fileURL.pathExtension == "swift" {
            files.append(fileURL)
        }
        return files
    }
}
