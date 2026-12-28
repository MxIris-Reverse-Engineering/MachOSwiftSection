import Foundation
import TypeRelationships

/// How a `MembersRequest` writes what it found.
public enum MembersReport: Sendable, Hashable {
    /// A block per type, headed by its name and kind, and in it a block per
    /// declaration of its members: a line per function, with its address, what
    /// it is and the member it implements.
    case text
    /// One object, which decodes as `MembersReportDocument`.
    case json
}

/// Everything one `MembersRequest` found.
public struct MembersReportDocument: Hashable, Sendable, Codable {
    /// One type a name stood for, on one side of the language boundary: a
    /// Swift class Objective-C knows is two results.
    public struct Result: Hashable, Sendable, Codable {
        public var type: RelatedType
        public var groups: [Group]
    }

    /// The members one declaration holds.
    public struct Group: Hashable, Sendable, Codable {
        /// The declaration as source spells it: an extension's header, or a
        /// category's `@interface` line. `nil` for the type's own.
        public var title: String?
        public var members: [Member]
    }

    public struct Member: Hashable, Sendable, Codable {
        /// With parameter labels, `init(rootView:)`; an Objective-C method's
        /// selector or a property's name.
        public var name: String
        /// A `SwiftInterfaceMember.Kind` or an `ObjCInterfaceMember.Kind`.
        public var kind: String
        /// Whether it belongs to the type itself: `static`, `class` or `+`.
        public var isStatic: Bool
        public var implementations: [Implementation]
    }

    /// One function that implements a member.
    public struct Implementation: Hashable, Sendable, Codable {
        /// What it does for the member: `body`, `method`, `getter`, `setter`,
        /// `modify`, …; `storage` is where a `static` property's value lies.
        public var role: String
        /// The mangled name, or `-[Class selector]`.
        public var symbolName: String
        /// The unslid virtual address, `0x1A2B3C4D0`.
        public var address: String
    }

    /// Raised when a reader of the current format could not read the new one.
    public var formatVersion = 1

    /// The path of the image searched.
    public var searchedImagePaths: [String]

    public var results: [Result]
}

// MARK: - Rendering

extension MembersReportDocument {
    /// The document as `report` writes it, without a trailing newline.
    func rendered(as report: MembersReport) throws -> String {
        switch report {
        case .text:
            return text
        case .json:
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            return String(decoding: try encoder.encode(self), as: UTF8.self)
        }
    }

    private var text: String {
        results.map { result in
            let header = "\(result.type.qualifiedName) (\(result.type.kind.reportDescription))"
            // Lined up over the whole type: its blocks read as one table.
            let rows = result.groups.flatMap(\.members).flatMap(\.rows)
            let addressColumnWidth = rows.map(\.address.count).max() ?? 0
            let roleColumnWidth = rows.map(\.role.count).max() ?? 0
            let blocks = result.groups.map { group in
                let lines = group.members.flatMap(\.rows).map { row in
                    "  \(row.address.padded(to: addressColumnWidth))  \(row.role.padded(to: roleColumnWidth))  \(row.name)"
                }
                return (group.title.map { ["  \($0)"] } ?? []) + lines
            }
            return ([header] + blocks.enumerated().map { index, lines in
                (index == 0 ? "" : "\n") + lines.joined(separator: "\n")
            }).joined(separator: "\n")
        }.joined(separator: "\n\n")
    }
}

extension MembersReportDocument.Member {
    fileprivate var rows: [(address: String, role: String, name: String)] {
        implementations.map { implementation in
            (implementation.address, roleDescription(of: implementation), rowName(of: implementation))
        }
    }

    /// An implementation's role in a word: a function's own body goes by the
    /// keyword it is declared with.
    private func roleDescription(of implementation: MembersReportDocument.Implementation) -> String {
        let role = switch (implementation.role, kind) {
        case ("body", "function"): "func"
        case ("body", "allocator"): "init"
        case ("body", "initializer"): "initializer"
        case ("body", "deinitializer"): "deinit"
        default: implementation.role
        }
        // A method's `+` says it already.
        return isStatic && kind != "method" ? "static \(role)" : role
    }

    /// An Objective-C method goes by its class and selector.
    private func rowName(of implementation: MembersReportDocument.Implementation) -> String {
        kind == "method" ? implementation.symbolName : name
    }
}

extension String {
    fileprivate func padded(to width: Int) -> String {
        self + String(repeating: " ", count: max(0, width - count))
    }
}
