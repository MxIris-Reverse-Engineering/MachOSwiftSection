import Foundation
import TypeRelationships

/// How a request about how types relate writes what it found.
public enum RelationshipReport: Sendable, Hashable {
    /// One line per type: its name, indented by its distance from the type
    /// asked about, then the image declaring it.
    case text
    /// One object: `formatVersion`, `searchedImagePaths`, and `results` with a
    /// `type` and its `nodes` each, which decode as `TypeRelationships`'
    /// `RelatedType` and `RelationshipNode`.
    case json
}

/// Everything one report says, before it is written as text or as JSON.
struct RelationshipReportDocument: Encodable {
    /// One type a name stood for, and what was found about it.
    struct Result: Encodable {
        var type: RelatedType
        var nodes: [Node]
    }

    /// Encodes as a `RelationshipNode` does. A type of its own because a
    /// report also has levels no walk returns as nodes: a list of types, a
    /// chain of superclasses.
    struct Node: Encodable {
        var type: RelatedType
        var children: [Node]

        init(type: RelatedType, children: [Node] = []) {
            self.type = type
            self.children = children
        }

        init(_ node: RelationshipNode) {
            self.init(type: node.type, children: node.children.map(Node.init))
        }
    }

    /// Raised when a reader of the current format could not read the new one.
    let formatVersion = 1

    var searchedImagePaths: [String]

    var results: [Result]
}

extension RelationshipReportDocument {
    /// The document as `report` writes it, without a trailing newline.
    func rendered(as report: RelationshipReport) throws -> String {
        switch report {
        case .text:
            return results.map(\.text).joined(separator: "\n\n")
        case .json:
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            return String(decoding: try encoder.encode(self), as: UTF8.self)
        }
    }
}

// MARK: - Text

extension RelationshipReportDocument.Result {
    /// The type on the first line, then its nodes, two spaces further in per
    /// level, with the images lined up in a second column.
    var text: String {
        var rows: [(name: String, image: String)] = []
        func appendRow(for type: RelatedType, atDepth depth: Int) {
            rows.append((String(repeating: "  ", count: depth) + type.reportName, type.reportImageName))
        }
        func appendRows(for nodes: [RelationshipReportDocument.Node], atDepth depth: Int) {
            for node in nodes {
                appendRow(for: node.type, atDepth: depth)
                appendRows(for: node.children, atDepth: depth + 1)
            }
        }
        appendRow(for: type, atDepth: 0)
        appendRows(for: nodes, atDepth: 1)

        let nameColumnWidth = rows.map(\.name.count).max() ?? 0
        return rows
            .map { $0.name + String(repeating: " ", count: nameColumnWidth + 2 - $0.name.count) + $0.image }
            .joined(separator: "\n")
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

    fileprivate var reportImageName: String {
        imagePath?.lastPathComponent ?? "- (declaring image not found)"
    }
}

extension String {
    /// The file name at the end of an image path.
    var lastPathComponent: String {
        (self as NSString).lastPathComponent
    }
}
