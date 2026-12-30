import ArgumentParser
import Foundation
import SwiftSectionKit

struct HierarchyCommand: AsyncParsableCommand {
    static let configuration: CommandConfiguration = .init(
        commandName: "hierarchy",
        abstract: "Print what a type derives from: a class's superclasses, the protocols a protocol refines, or the protocols a struct or enum conforms to.",
        discussion: """
        The name is an Objective-C runtime name (NSButton), a Swift type's \
        qualified name (SwiftUI.NSHostingView) or its own name \
        (NSHostingView), or a mangled name; every type it names is printed. \
        The type is looked up in the named image, and the chain is followed \
        into the images it links: only the ones declaring a level are indexed.

        Each line names the image declaring the type. '-' in its place means no \
        such image was found. Of an image whose Swift metadata cannot be read, \
        only the Objective-C side is, and a warning on stderr says so.
        """
    )

    @Argument(help: "The name of the type.")
    var typeName: String

    @OptionGroup var machOOptions: MachOOptionGroup

    @Flag(name: .customLong("protocols"), help: "Also list the protocols each class of a superclass chain adopts, on lines starting with 'protocol'. Can index more of the linked images. The other kinds of type list their protocols either way.")
    var includesAdoptedProtocols: Bool = false

    @Flag(name: .long, help: "Print the result as JSON.")
    var json: Bool = false

    @Option(name: .shortAndLong, help: "The output path. If not specified, the output is printed to stdout.", completion: .file())
    var outputPath: String?

    /// The library request these flags describe.
    func makeRequest() throws -> TypeHierarchyRequest {
        TypeHierarchyRequest(
            typeName: typeName,
            source: try machOOptions.machOSource(),
            dependencySearchPaths: machOOptions.dependencySearchPathValues,
            includesAdoptedProtocols: includesAdoptedProtocols,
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
