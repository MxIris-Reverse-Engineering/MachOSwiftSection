import Foundation
import Testing
import ArgumentParser
import SwiftSectionKit
import CrossReferenceAnalysis
import AnnotatedDisassembly
@testable import swift_section

/// `functions` and `disassemble`: the flags each reaches in the request, and
/// the combinations the command line refuses (evolution proposal
/// `function-catalog-and-annotated-disassembly`).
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

    /// A library caller's limit below 1 reads as the flag's own check
    /// does: exit code 64, `--limit` named.
    @Test func nonPositiveLimitBecomesAValidationError() {
        let translated = CommandLineErrorTranslation.translated(CrossReferenceRequestError.limitNotPositive(limit: 0))
        #expect((translated as? ValidationError)?.message == "--limit takes a positive number.")
    }

    /// A library caller's request picking no function reads as the flags'
    /// own check does: exit code 64, in `validate()`'s words.
    @Test func noFunctionSelectedBecomesAValidationError() throws {
        let translated = CommandLineErrorTranslation.translated(CrossReferenceRequestError.noFunctionSelected)
        #expect((translated as? ValidationError)?.message == "Name the functions to disassemble with --function <address> or --name <name>.")
    }

    // MARK: - disassemble

    /// Every `--function` comes before every `--name`, each kind in the
    /// order given: the parser does not keep the order of two options. A
    /// name starting with `-`, as an Objective-C instance method's does, is
    /// still `--name`'s value.
    @Test func disassembleFlagsMapOntoTheRequest() throws {
        let request = try DisassembleCommand.parse([
            "--uses-system-dyld-shared-cache", "--in-image", "Foundation",
            "--name", "-[NSOperation start]", "--function", "0x1a2b", "--name", "_CFRelease", "--function", "4096",
            "--mangled-names", "--json",
        ]).makeRequest()
        #expect(request == DisassembleRequest(
            input: .systemDyldSharedCache,
            functions: [.address(0x1A2B), .address(4096), .name("-[NSOperation start]"), .name("_CFRelease")],
            imageNames: ["Foundation"],
            swiftSymbolSpelling: .mangled,
            format: .json
        ))
    }

    @Test func disassembleDefaultsPrintDemangledText() throws {
        let request = try DisassembleCommand.parse(["/tmp/Foo", "--function", "0x100003f00"]).makeRequest()
        #expect(request == DisassembleRequest(input: .files(paths: ["/tmp/Foo"], architecture: nil), functions: [.address(0x1_0000_3F00)]))
        #expect(request.swiftSymbolSpelling == .demangled)
        #expect(request.format == .text)
        #expect(request.imageNames.isEmpty)
    }

    /// `--compact` asks the text for its compact style; without it the
    /// text keeps its aligned columns.
    @Test func compactFlagMapsOntoTheRequest() throws {
        let request = try DisassembleCommand.parse(["/tmp/Foo", "--function", "0x100003f00", "--compact"]).makeRequest()
        #expect(request == DisassembleRequest(
            input: .files(paths: ["/tmp/Foo"], architecture: nil),
            functions: [.address(0x1_0000_3F00)],
            textStyle: .compact
        ))
        #expect(try DisassembleCommand.parse(["/tmp/Foo", "--function", "0x100003f00"]).makeRequest().textStyle == .aligned)
    }

    /// JSON carries every instruction field by field, its `text` always the
    /// aligned line, so asking it for the compact style is a usage mistake:
    /// exit code 64.
    @Test func compactWithJSONIsAUsageError() {
        #expect(
            performing: {
                _ = try DisassembleCommand.parse(["/tmp/Foo", "--function", "0x1000", "--compact", "--json"])
            },
            throws: { error in
                DisassembleCommand.message(for: error).contains("--compact") && DisassembleCommand.exitCode(for: error) == ExitCode(64)
            }
        )
    }

    @Test("disassemble refuses what it cannot run", arguments: [
        ["/tmp/Foo"],
        ["--function", "0x1000"],
        ["/tmp/Foo", "--function", "0xzz"],
        ["/tmp/Foo", "--uses-system-dyld-shared-cache", "--function", "0x1000"],
    ])
    func disassembleRefusesBadInput(arguments: [String]) {
        #expect(throws: (any Error).self) { try DisassembleCommand.parse(arguments) }
    }

    /// A name several functions answer to is a usage mistake: exit code 64,
    /// the candidates listed and the way out named.
    @Test func ambiguousFunctionNameBecomesAValidationError() throws {
        let translated = CommandLineErrorTranslation.translated(CrossReferenceRequestError.ambiguousFunctionName(
            name: "_twin",
            candidates: [
                .init(address: 0x3F00, imagePath: "/tmp/libA.dylib"),
                .init(address: 0x3F80, imagePath: "/tmp/libA.dylib"),
            ]
        ))
        let message = try #require((translated as? ValidationError)?.message)
        #expect(message.contains("0x3f00"))
        #expect(message.contains("0x3f80"))
        #expect(message.contains("--function"))
    }

    /// A name nothing answers to is no usage mistake, as an address in no
    /// function is not: it passes through.
    @Test func functionNameNotFoundPassesThrough() {
        let error = CrossReferenceRequestError.functionNameNotFound(name: "_missing")
        let translated = CommandLineErrorTranslation.translated(error)
        #expect(!(translated is ValidationError))
        #expect(translated as? CrossReferenceRequestError == error)
    }

    /// Several files holding a function at the address: `disassemble` names
    /// the image with `--in-image`, having no `--function-image` (that is
    /// `refs`'s).
    @Test func ambiguousFunctionNamesTheImageOptionDisassembleHas() throws {
        let translated = CommandLineErrorTranslation.translated(CrossReferenceRequestError.ambiguousFunction(address: 0x10, imagePaths: ["/tmp/A", "/tmp/B"]))
        let message = try #require((translated as? ValidationError)?.message)
        #expect(message.contains("--in-image"))
        #expect(!message.contains("--function-image"))
    }

    /// An image nothing is named: `functions`, `symbolicate` and
    /// `disassemble` take only `--in-image`.
    @Test func imageNotFoundNamesOnlyTheImageOptionTheCommandHas() throws {
        let translated = CommandLineErrorTranslation.translated(CrossReferenceRequestError.imageNotFound(name: "Nowhere"))
        let message = try #require((translated as? ValidationError)?.message)
        #expect(message.contains("--in-image"))
        #expect(!message.contains("--function-image"))
    }

    /// `--compact` prints offsets where the help promises addresses to hand
    /// back to `--function`; the help must say how to turn one into an
    /// address.
    @Test func helpSaysACompactOffsetIsAddedToTheHeadingsStart() {
        let discussion = DisassembleCommand.configuration.discussion
        #expect(discussion.contains("--compact"))
        #expect(discussion.contains("add it to the heading's start"))
    }
}
