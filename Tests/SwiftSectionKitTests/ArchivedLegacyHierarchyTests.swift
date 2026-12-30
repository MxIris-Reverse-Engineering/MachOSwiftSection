#if os(macOS)

import Foundation
import SwiftSectionFixtureSupport
import SwiftSectionKit
import Testing
import TypeRelationships

/// The archived Swift libraries of macOS 10.12 and 10.13. A type apart from
/// the suite: a `@Suite` whose condition names the suite itself does not
/// compile.
private enum ArchivedSwiftLibraries {
    static func path(of libraryName: String, version: String) -> String {
        "\(ExtractedSystemRoot.macOS(version).path)/System/Library/PrivateFrameworks/Swift/\(libraryName).dylib"
    }

    static let areAvailable = ["10.12.6", "10.13.6"].allSatisfy { version in
        FileManager.default.fileExists(atPath: ArchivedSwiftLibraries.path(of: "libswiftCore", version: version))
    }
}

/// `hierarchy` between the libraries of a system from before Swift 4.2, which
/// name one another's types the way their compilers mangled them.
@Suite(.enabled(if: ArchivedSwiftLibraries.areAvailable, "needs the archived macOS 10.12 and 10.13 files"))
struct ArchivedLegacyHierarchyTests {
    @Test("A protocol of the standard library is found in it, and followed to what it refines", arguments: [
        ("10.12.6", "Foundation.NSCocoaError", "Swift.Hashable", "Swift.Equatable"),
        ("10.13.6", "Foundation.CharacterSet", "Swift.SetAlgebra", "Swift.ExpressibleByArrayLiteral"),
    ] as [(String, String, String, String)])
    func protocolsOfStandardLibrary(version: String, typeName: String, protocolName: String, refinedProtocolName: String) async throws {
        let output = RecordingOutput()
        try await TypeHierarchyRequest(
            typeName: typeName,
            source: .file(path: ArchivedSwiftLibraries.path(of: "libswiftFoundation", version: version), architecture: nil),
            report: .json
        ).run(output: output)
        let report = try JSONDecoder().decode(DecodedRelationshipReport.self, from: Data(output.printedProduct.utf8))
        let result = try #require(report.results.first { $0.type.qualifiedName == typeName })

        let standardLibraryPath = ArchivedSwiftLibraries.path(of: "libswiftCore", version: version)
        let protocolNode = try #require(result.nodes.first { $0.type.qualifiedName == protocolName })
        #expect(protocolNode.type.imagePath == standardLibraryPath)
        let refinedProtocolNode = try #require(protocolNode.children.first { $0.type.qualifiedName == refinedProtocolName })
        #expect(refinedProtocolNode.type.imagePath == standardLibraryPath)
        #expect(!output.messages(of: .warning).contains { $0.hasPrefix("warning: no dependency found declares") })
    }
}

#endif
