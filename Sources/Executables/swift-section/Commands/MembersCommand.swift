import ArgumentParser
import Foundation
import SwiftSectionKit

struct MembersCommand: AsyncParsableCommand {
    static let configuration: CommandConfiguration = .init(
        commandName: "members",
        abstract: "List a type's members with the addresses of the code behind them.",
        discussion: """
        The name is an Objective-C runtime name (NSView), a Swift type's \
        qualified name (SwiftUI.NSHostingView) or its own name \
        (NSHostingView), or a mangled name; every type it names is listed. \
        Members are listed by the declaration holding them: the type itself, \
        then the image's extensions of it, then its Objective-C class and \
        categories. For a type of another image, those the named image adds.

        A member without code is left out: a protocol's requirement, or a \
        stored property the image keeps no accessor of. Addresses are \
        unslid; in a dyld shared cache they are the cache's.

        An x86_64 file whose Swift metadata is in the layout of Swift 3.0 to \
        4.0 or 4.2 is read from a copy rewritten in memory. In any other layout from \
        before Swift 5.0 only its Objective-C side is read, and a warning on \
        stderr says so.
        """
    )

    @Argument(help: "The name of the type.")
    var typeName: String

    // Not `MachOOptionGroup`: the answer takes nothing from a dependency, so its
    // `--dependency-search-path` would change nothing here. Opening a file of
    // Swift 4.2 looks for its dependencies where its own place on disk implies,
    // and a warning about a constraint it did not find is about no part of this.
    @OptionGroup var machOOptions: ObjCMachOOptionGroup

    @Option(name: .customLong("member"), help: "List only the members whose name contains this text, ignoring case. A Swift function's name includes its parameter labels, as in init(rootView:); an Objective-C method's is its selector.")
    var memberName: String?

    @Flag(name: .long, help: "Print the result as JSON.")
    var json: Bool = false

    @Option(name: .shortAndLong, help: "The output path. If not specified, the output is printed to stdout.", completion: .file())
    var outputPath: String?

    /// The library request these flags describe.
    func makeRequest() throws -> MembersRequest {
        MembersRequest(
            typeName: typeName,
            source: try machOOptions.machOSource(),
            memberName: memberName,
            report: json ? .json : .text,
            destination: outputPath.map { .file(path: $0) } ?? .output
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
