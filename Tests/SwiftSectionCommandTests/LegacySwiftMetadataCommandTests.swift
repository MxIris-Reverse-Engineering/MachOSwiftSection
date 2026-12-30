#if os(macOS)

import ArgumentParser
import Foundation
import SwiftSectionFixtureSupport
@testable import swift_section
import Testing

/// What a command makes of Swift metadata in a layout it cannot read. What the
/// requests do with one they can is `LegacySwiftMetadataRequestTests`'
/// business.
@Suite
struct LegacySwiftMetadataCommandTests {
    @Test("A command about the Swift side fails for metadata of Swift 2, in words that say so and name the file", arguments: [
        ["dump"],
        ["interface"],
        ["snapshot"],
        ["diff"],
        ["diff", "--interface"],
        ["evolution"],
        ["evolution", "--interface"],
    ])
    func unsupportedLayout(commandWords: [String]) async throws {
        let path = try LegacyMetadataFixture(name: "UnsupportedLayout", sectionName: "__TEXT,__swift2_proto", compilerABIVersion: 3).libraryURL().path
        let inputCount = ["diff", "evolution"].contains(commandWords[0]) ? 2 : 1
        let command = try SwiftSectionCommand.parseAsRoot(commandWords + Array(repeating: path, count: inputCount))
        var asyncCommand = try #require(command as? any AsyncParsableCommand)
        do {
            try await asyncCommand.run()
            Issue.record("\(commandWords.joined(separator: " ")) succeeded")
        } catch {
            #expect(SwiftSectionCommand.exitCode(for: error) == .failure)
            #expect(SwiftSectionCommand.message(for: error) == "\(path): The Swift metadata is in the layout of Swift 1.x or 2.x, which is not supported.")
        }
    }
}

#endif
