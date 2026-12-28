import Foundation
import Testing
import ArgumentParser
@testable import swift_section

/// The subcommands `swift-section` offers. The cross-reference and
/// disassembly commands moved out of this repository: the public command line
/// neither lists them nor accepts the witness-implementation flag of `dump`
/// that read code through them.
@Suite
struct SubcommandTableTests {
    private static let removedSubcommandNames = ["refs", "symbolicate", "functions", "disassemble"]

    @Test func swiftSectionListsNoCrossReferenceSubcommand() {
        let subcommandNames = SwiftSectionCommand.configuration.subcommands.map { $0._commandName }
        #expect(subcommandNames.contains("dump"))
        #expect(subcommandNames.contains("hierarchy"))
        #expect(subcommandNames.contains("relationships"))
        #expect(subcommandNames.contains("members"))
        for removedSubcommandName in Self.removedSubcommandNames {
            #expect(!subcommandNames.contains(removedSubcommandName))
        }

        let helpLines = SwiftSectionCommand.helpMessage(columns: 200).split(separator: "\n")
        for removedSubcommandName in Self.removedSubcommandNames {
            let listingLines = helpLines.filter { line in
                line.trimmingCharacters(in: .whitespaces).split(separator: " ").first.map(String.init) == removedSubcommandName
            }
            #expect(listingLines.isEmpty, "the help lists \(removedSubcommandName): \(listingLines)")
        }
    }

    @Test func dumpRejectsTheWitnessImplementationsFlag() {
        #expect(throws: (any Error).self) {
            try DumpCommand.parse(["/tmp/Sample", "--emit-witness-implementations"])
        }
    }
}
