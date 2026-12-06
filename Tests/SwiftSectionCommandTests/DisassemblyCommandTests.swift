import Foundation
import Testing
import ArgumentParser
import SwiftSectionKit
import CrossReferenceAnalysis
@testable import swift_section

/// `functions` (and, later, `disassemble`): the flags each reaches in the
/// request, and the combinations the command line refuses (evolution
/// proposal `function-catalog-and-annotated-disassembly`).
@Suite
struct DisassemblyCommandTests {
    @Test func functionsFlagsMapOntoTheRequest() throws {
        let request = try FunctionsCommand.parse([
            "--uses-system-dyld-shared-cache", "--in-image", "Foundation",
            "--matching", "NSCache", "--unnamed-only", "--limit", "20", "--mangled-names", "--json",
        ]).makeRequest()
        #expect(request == FunctionsRequest(
            input: .systemDyldSharedCache,
            imageNames: ["Foundation"],
            displayNameSubstring: "NSCache",
            listsOnlyUnnamedFunctions: true,
            limit: 20,
            swiftSymbolSpelling: .mangled,
            format: .json
        ))
    }

    @Test func functionsDefaultsListEveryFunctionAsText() throws {
        let request = try FunctionsCommand.parse(["/tmp/Foo", "/tmp/Bar.dylib", "-a", "arm64e"]).makeRequest()
        #expect(request == FunctionsRequest(input: .files(paths: ["/tmp/Foo", "/tmp/Bar.dylib"], architecture: .arm64e)))
        #expect(request.swiftSymbolSpelling == .demangled)
        #expect(request.format == .text)
        #expect(!request.listsOnlyUnnamedFunctions)
    }

    @Test("functions refuses what it cannot run", arguments: [
        [String](),
        ["/tmp/Foo", "--uses-system-dyld-shared-cache"],
        ["/tmp/Foo", "--limit", "0"],
    ])
    func functionsRefusesBadInput(arguments: [String]) {
        #expect(throws: (any Error).self) { try FunctionsCommand.parse(arguments) }
    }

    /// A shared cache listed without an image is a usage mistake: exit code
    /// 64, the flag named.
    @Test func imageRequiredBecomesAValidationError() {
        let translated = CommandLineErrorTranslation.translated(CrossReferenceRequestError.imageRequired)
        #expect((translated as? ValidationError)?.message.contains("--in-image") == true)
    }
}
