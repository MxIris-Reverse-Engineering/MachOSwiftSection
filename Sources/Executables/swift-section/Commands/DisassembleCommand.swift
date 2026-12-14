import ArgumentParser
import Foundation
import SwiftSectionKit
import CrossReferenceAnalysis
import AnnotatedDisassembly

struct DisassembleCommand: AsyncParsableCommand {
    static let configuration: CommandConfiguration = .init(
        commandName: "disassemble",
        abstract: "Disassemble functions of a dyld shared cache or of a set of arm64 Mach-O files, with names in a comment at the end of each line: what a call or a branch reaches, and every other address an instruction makes; the operands stay as Capstone prints them.",
        discussion: "Addresses in and out are unslid, as IDA, ipsw and dyld_info show them. Each function is headed by its name, its image's file name, its first instruction's address, its size and where its name came from — or, for a function nothing names, its callers and the functions taking its address, which takes a scan of the whole image. Then one line an instruction, its operands as Capstone prints them, addresses included; a comment after ';' names the function a branch or a call reaches, through any stub — a branch inside the function needs none — then a class, a slot, a selector, a string (whole up to 120 characters, else its first 80 and last 40), a message send and what else the instruction makes. After those come what the line's position says, read from the function's exception tables and branches: 'landing pad for A..<B: catch NSException' on a landing pad, naming the ranges landing there and what it does (cleanup, catch all, catch <type>, exception specification); 'try until B -> landing pad P' on a range's first instruction; 'from X, Y' on an instruction branches inside the function reach. Functions print in the order given, every --function before every --name, a blank line between two. A name picks a function only when it equals the name as the image spells it (_CFRelease, $s…, -[NSOperation start]) or as it prints demangled (Foundation.Engine.reset()); in a dyld shared cache it needs --in-image. With --compact each line starts with the instruction's offset into the function (+0x1c), and a branch inside the function and every address those notes name in it go to that offset: to hand one to --function, add it to the heading's start. --json carries each function's exception ranges as well."
    )

    @Argument(help: "Mach-O files to analyze together, such as an app's executable and its frameworks.", completion: .file())
    var filePaths: [String] = []

    @OptionGroup var inputOptions: CrossReferenceInputOptionGroup

    @Option(name: .customLong("function"), help: "Disassemble the function holding this unslid address (0x… or decimal), its first instruction or any later one. Repeatable.")
    var functionAddresses: [String] = []

    @Option(name: .customLong("name"), parsing: .unconditionalSingleValue, help: "Disassemble the function with exactly this name, as the image spells it or demangled. Repeatable; printed after every --function.")
    var functionNames: [String] = []

    @Flag(help: "Print Swift names mangled, as the symbol table spells them.")
    var mangledNames: Bool = false

    @Flag(help: "Print one JSON document; its addresses are hexadecimal strings.")
    var json: Bool = false

    @Flag(help: "Print each line compactly: its instruction's offset into the function (+0x1c) first, one space between the fields, a branch inside the function to its offset, and a message send's comment naming the method alone. Not with --json, whose text is always the aligned line.")
    var compact: Bool = false

    func validate() throws {
        guard !functionAddresses.isEmpty || !functionNames.isEmpty else {
            throw ValidationError("Name the functions to disassemble with --function <address> or --name <name>.")
        }
        guard !(compact && json) else {
            throw ValidationError("--compact lays out the text; --json's text is always the aligned line. Give one of them.")
        }
        for address in functionAddresses {
            _ = try parseAddress(address)
        }
        _ = try inputOptions.input(filePaths: filePaths)
    }

    /// The library request these flags describe. The parser does not keep
    /// the order of two options, so every `--function` comes first.
    func makeRequest() throws -> DisassembleRequest {
        let byAddress: [FunctionSelector] = try functionAddresses.map { .address(try parseAddress($0)) }
        let byName: [FunctionSelector] = functionNames.map { .name($0) }
        return DisassembleRequest(
            input: try inputOptions.input(filePaths: filePaths),
            functions: byAddress + byName,
            imageNames: inputOptions.imageNames,
            swiftSymbolSpelling: mangledNames ? .mangled : .demangled,
            textStyle: compact ? .compact : .aligned,
            format: json ? .json : .text
        )
    }

    func run() async throws {
        let request = try makeRequest()
        do {
            try await request.run(output: StandardStreamOutput())
        } catch {
            throw CommandLineErrorTranslation.translated(error)
        }
    }
}
