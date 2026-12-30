import ArgumentParser
import Foundation
import SwiftSectionKit

struct RelationshipsCommand: AsyncParsableCommand {
    static let configuration: CommandConfiguration = .init(
        commandName: "relationships",
        abstract: "Print what derives from a type: a class's subclasses, or the types conforming to a protocol.",
        discussion: """
        The name is an Objective-C runtime name (NSView), a Swift type's \
        qualified name (SwiftUI.View) or its own name (View), or a mangled \
        name; every type it names is printed. The type may be one the images \
        only refer to.

        Only the named image is searched, and the ones added with \
        --search-image: the images it links are not. The first line of the \
        output says which were, and finding nothing means nothing in those.
        --search-entire-cache searches every image of a dyld shared cache, \
        which takes minutes.

        An x86_64 file whose Swift metadata is in the layout of Swift 3.0 to \
        4.0 or 4.2 is read from a copy rewritten in memory. Of an image in any other \
        layout from before Swift 5.0 only the Objective-C side is searched, \
        and a warning on stderr says so.
        """
    )

    @Argument(help: "The name of the type.")
    var typeName: String

    // Not `MachOOptionGroup`: the answer takes nothing from a dependency, so its
    // `--dependency-search-path` would change nothing here. Opening a file of
    // Swift 4.2 looks for its dependencies where its own place on disk implies,
    // and a warning about a constraint it did not find is about no part of this.
    @OptionGroup var machOOptions: ObjCMachOOptionGroup

    @Flag(name: .long, help: "Print a tree: the subclasses of the subclasses, or the protocols refining the protocol, each with the types conforming to it. Without it only direct subclasses, or the types declaring a conformance to the protocol itself, are listed.")
    var recursive: Bool = false

    @Option(name: .customLong("search-image"), help: "Another image to search, repeatable. A name, spelled as for --cache-image-name, is looked up in the dyld shared cache the image comes from; anything with a slash in it is a path, of an image of that cache or else of a Mach-O file, whose slice --architecture picks.", completion: .file())
    var searchImages: [String] = []

    @Flag(name: .long, help: "Search every image of the dyld shared cache the image comes from; for a Mach-O file, the file and every image of the current system's cache. Takes minutes, with progress on stderr. An image that cannot be read, or not all of it, is reported there and does not end the search; the first line of the output counts those.")
    var searchEntireCache: Bool = false

    @Flag(name: .long, help: "Print the result as JSON.")
    var json: Bool = false

    @Option(name: .shortAndLong, help: "The output path. If not specified, the output is printed to stdout.", completion: .file())
    var outputPath: String?

    mutating func validate() throws {
        guard !searchEntireCache || searchImages.isEmpty else {
            throw ValidationError("--search-image cannot be used with --search-entire-cache: one adds single images to the one named, the other searches every image of the dyld shared cache instead.")
        }
        // Without an image at all the usual error says what is missing.
        guard machOOptions.filePath != nil, !machOOptions.isDyldSharedCache, !machOOptions.usesSystemDyldSharedCache else { return }
        for searchImage in searchImages where !Self.isPath(searchImage) {
            throw ValidationError("--search-image \(searchImage) names an image of a dyld shared cache, but the image searched is a file. Pass a path instead (./\(searchImage) for a file in the current directory).")
        }
    }

    /// The library request these flags describe.
    func makeRequest() throws -> TypeRelationshipsRequest {
        let source = try machOOptions.machOSource()
        return TypeRelationshipsRequest(
            typeName: typeName,
            source: source,
            searchScope: searchEntireCache
                ? .entireDyldSharedCache
                : .images(additional: searchImages.map { searchImageSource(for: $0, besides: source) }),
            isRecursive: recursive,
            report: json ? .json : .text,
            destination: outputPath.map { .file(path: $0) } ?? .output
        )
    }

    private func searchImageSource(for searchImage: String, besides source: MachOSource) -> MachOSource {
        let file = MachOSource.file(path: searchImage, architecture: machOOptions.architecture)
        guard !Self.isPath(searchImage) else { return file }
        return switch source {
        case .dyldSharedCache(let cachePath, _): .dyldSharedCache(cachePath: cachePath, image: .name(searchImage))
        case .systemDyldSharedCache: .systemDyldSharedCache(image: .name(searchImage))
        // Rejected by `validate()`.
        case .file: file
        }
    }

    private static func isPath(_ searchImage: String) -> Bool {
        searchImage.contains("/")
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
