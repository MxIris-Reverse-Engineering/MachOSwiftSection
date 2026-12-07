import ArgumentParser
import Foundation
import SwiftSectionKit
import CrossReferenceAnalysis

struct FunctionsCommand: AsyncParsableCommand {
    static let configuration: CommandConfiguration = .init(
        commandName: "functions",
        abstract: "List the functions of an image of a dyld shared cache or of a set of arm64 Mach-O files: where each starts, its size and its name — or, for a function nothing names, who calls it and where its address is taken.",
        discussion: "Addresses are unslid, as IDA, ipsw and dyld_info show them. Each line is a function: its first instruction's address, its image's file name when several images are listed, its size in bytes, where its name came from (symbol: the symbol table or the export trie; objc: an Objective-C method list; swift: Swift metadata; -: nothing names it) and its name, a Swift name demangled. A function nothing names shows its callers and the functions taking its address instead, in parentheses; working them out scans the whole image. A dyld shared cache needs --in-image; a set of files is listed whole without it."
    )

    @Argument(help: "Mach-O files to list together, such as an app's executable and its frameworks.", completion: .file())
    var filePaths: [String] = []

    @OptionGroup var inputOptions: CrossReferenceInputOptionGroup

    @Option(help: "List only the named functions whose name, as printed, contains these characters (case-sensitive).")
    var matching: String?

    @Flag(help: "List only the functions nothing names, each with its callers and the functions taking its address.")
    var unnamedOnly: Bool = false

    @Option(help: "Report at most this many functions, the first in image and address order.")
    var limit: Int?

    @Flag(help: "Print Swift names mangled, as the symbol table spells them; --matching then matches the mangled spelling.")
    var mangledNames: Bool = false

    @Flag(help: "Print one JSON document; its addresses are hexadecimal strings.")
    var json: Bool = false

    func validate() throws {
        if let limit, limit < 1 { throw ValidationError("--limit takes a positive number.") }
        _ = try inputOptions.input(filePaths: filePaths)
    }

    /// The library request these flags describe.
    func makeRequest() throws -> FunctionsRequest {
        FunctionsRequest(
            input: try inputOptions.input(filePaths: filePaths),
            imageNames: inputOptions.imageNames,
            displayNameSubstring: matching,
            listsOnlyUnnamedFunctions: unnamedOnly,
            limit: limit,
            swiftSymbolSpelling: mangledNames ? .mangled : .demangled,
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
