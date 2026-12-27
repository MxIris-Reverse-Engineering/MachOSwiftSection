import Foundation
import TypeRelationships

/// How a request about how types relate writes what it found.
public enum RelationshipReport: Sendable, Hashable {
    /// One line per type: its name, indented by its distance from the type
    /// asked about, then the image declaring it. A `TypeRelationshipsRequest`
    /// begins with a line naming the images searched, or the dyld shared cache
    /// and the number of its images.
    case text
    /// One object: `formatVersion`, `searchedImagePaths`, and `results` with a
    /// `type` and its `nodes` each, which decode as `TypeRelationships`'
    /// `RelatedType` and `RelationshipNode`.
    ///
    /// When an entire dyld shared cache was searched there is a
    /// `searchedDyldSharedCache` as well, with its `path` and the
    /// `incompletelyReadImagePaths`: the images that could not be read, or not
    /// all of them. Those are not among `searchedImagePaths`.
    case json
}

/// Everything one report says, before it is written as text or as JSON.
struct RelationshipReportDocument: Encodable {
    /// One type a name stood for, and what was found about it.
    struct Result: Encodable {
        var type: RelatedType
        var nodes: [RelationshipNode]
    }

    /// The cache a search went through all images of.
    struct SearchedDyldSharedCache: Encodable {
        var path: String
        /// The images that could not be read, or not all of them. A type of
        /// theirs can be missing from the results.
        var incompletelyReadImagePaths: [String]
        /// The request's own image when it is a file beside the cache and was
        /// read in full.
        var standaloneFilePath: String?

        // The file is among the paths searched already.
        private enum CodingKeys: CodingKey {
            case path
            case incompletelyReadImagePaths
        }
    }

    /// Raised when a reader of the current format could not read the new one.
    let formatVersion = 1

    /// Those read in full.
    var searchedImagePaths: [String]

    /// `nil` when the images searched were named one by one.
    var searchedDyldSharedCache: SearchedDyldSharedCache?

    var results: [Result]
}

extension RelationshipReportDocument {
    /// The document as `report` writes it, without a trailing newline. The two
    /// requests share the JSON and differ in their text, which `text` makes.
    func rendered(as report: RelationshipReport, text: (RelationshipReportDocument) -> String) throws -> String {
        switch report {
        case .text:
            return text(self)
        case .json:
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            return String(decoding: try encoder.encode(self), as: UTF8.self)
        }
    }
}

// MARK: - Text

extension RelationshipReportDocument {
    /// What the types derive from: each on the first line of a block, its
    /// nodes underneath.
    var hierarchyText: String {
        results
            .map { [RelationshipNode(type: $0.type, children: $0.nodes)].text(startingAtDepth: 0, undeclaredTypeImage: "- (declaring image not found)") }
            .joined(separator: "\n\n")
    }

    /// What derives from the types: the images searched, then a block per type,
    /// headed by its kind and image. A block without nodes says so, and where:
    /// an image that was not searched may well have some.
    func relationshipsText(isRecursive: Bool) -> String {
        let searchedImages = searchedImagePaths.count == 1 ? "the image searched" : "the images searched"
        let blocks = results.map { result in
            let image = result.type.imagePath?.lastPathComponent ?? "not declared in \(searchedImages)"
            let header = "\(result.type.qualifiedName) (\(result.type.kind.reportDescription), \(image))"
            let body = result.nodes.isEmpty
                ? "  // \(result.type.kind.emptinessDescription(isRecursive: isRecursive, searchedImages: searchedImages))"
                : result.nodes.text(startingAtDepth: 1, undeclaredTypeImage: "- (not declared in \(searchedImages))")
            return header + "\n" + body
        }
        return "// \(searchDescription)\n" + blocks.joined(separator: "\n\n")
    }

    /// Which images were searched: each by its name, but a cache's by their
    /// number.
    private var searchDescription: String {
        let imageCount = searchedImagePaths.count
        let images = "Searched \(imageCount) \(imageCount == 1 ? "image" : "images"): "
        guard let searchedDyldSharedCache else {
            return images + searchedImagePaths.map(\.lastPathComponent).joined(separator: ", ")
        }
        let standaloneFile = searchedDyldSharedCache.standaloneFilePath.map { "\($0.lastPathComponent) and " } ?? ""
        let incompletelyReadImageCount = searchedDyldSharedCache.incompletelyReadImagePaths.count
        let incompletelyReadImages = incompletelyReadImageCount == 0 ? "" : "; \(incompletelyReadImageCount) more could not be read in full"
        return images + standaloneFile + searchedDyldSharedCache.path + incompletelyReadImages
    }
}

extension [RelationshipNode] {
    /// A line per node, two spaces further in per level, with the images lined
    /// up in a second column. `undeclaredTypeImage` stands there for a type
    /// without one.
    fileprivate func text(startingAtDepth startingDepth: Int, undeclaredTypeImage: String) -> String {
        var rows: [(name: String, image: String)] = []
        func appendRows(for nodes: [RelationshipNode], atDepth depth: Int) {
            for node in nodes {
                rows.append((String(repeating: "  ", count: depth) + node.type.reportName, node.type.imagePath?.lastPathComponent ?? undeclaredTypeImage))
                appendRows(for: node.children, atDepth: depth + 1)
            }
        }
        appendRows(for: self, atDepth: startingDepth)

        let nameColumnWidth = rows.map(\.name.count).max() ?? 0
        return rows
            .map { $0.name + String(repeating: " ", count: nameColumnWidth + 2 - $0.name.count) + $0.image }
            .joined(separator: "\n")
    }
}

extension RelatedType.Kind {
    fileprivate var reportDescription: String {
        switch self {
        case .objcClass: "Objective-C class"
        case .objcProtocol: "Objective-C protocol"
        case .swiftClass: "Swift class"
        case .swiftStruct: "Swift struct"
        case .swiftEnum: "Swift enum"
        case .swiftProtocol: "Swift protocol"
        }
    }

    /// Why a type of this kind has nothing listed under it.
    fileprivate func emptinessDescription(isRecursive: Bool, searchedImages: String) -> String {
        switch self {
        case .objcClass, .swiftClass: "No subclasses in \(searchedImages)"
        case .objcProtocol, .swiftProtocol: "No conforming types\(isRecursive ? " or refining protocols" : "") in \(searchedImages)"
        case .swiftStruct: "A struct has neither subclasses nor conforming types"
        case .swiftEnum: "An enum has neither subclasses nor conforming types"
        }
    }
}

extension RelatedType {
    /// The qualified name, a protocol's marked as one: a class's superclass
    /// and the protocols it adopts are listed side by side, and a class and a
    /// protocol can share a name, as `NSObject` does.
    fileprivate var reportName: String {
        switch kind {
        case .objcProtocol, .swiftProtocol: "protocol \(qualifiedName)"
        case .objcClass, .swiftClass, .swiftStruct, .swiftEnum: qualifiedName
        }
    }
}

extension String {
    /// The file name at the end of an image path.
    var lastPathComponent: String {
        (self as NSString).lastPathComponent
    }
}
