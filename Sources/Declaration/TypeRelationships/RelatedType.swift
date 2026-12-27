import Foundation
import SwiftDeclaration

/// A class, protocol, struct or enum as a relationship names it.
public struct RelatedType: Hashable, Sendable, Codable {
    public enum Kind: String, Hashable, Sendable, Codable, CaseIterable {
        case objcClass
        case objcProtocol
        case swiftClass
        case swiftStruct
        case swiftEnum
        case swiftProtocol
    }

    public let kind: Kind

    /// The runtime name of an Objective-C type, the mangled name of a Swift
    /// one. The mangled name has no `$s` prefix. It is the ``qualifiedName``
    /// for a Swift type whose name cannot be mangled.
    public let name: String

    /// The name as source spells it, qualified by its module (`SwiftUI.View`);
    /// the runtime name of an Objective-C type.
    public let qualifiedName: String

    /// The image declaring the type; `nil` when no image of the graph does.
    public let imagePath: String?

    /// A type as a host knows it, to ask a ``RelationshipGraph`` about.
    /// ``RelationshipGraph/types(named:)`` finds one by name instead.
    public init(kind: Kind, name: String, qualifiedName: String, imagePath: String?) {
        self.kind = kind
        self.name = name
        self.qualifiedName = qualifiedName
        self.imagePath = imagePath
    }
}

extension RelatedType {
    static func objcClass(named className: String, imagePath: String?) -> RelatedType {
        RelatedType(kind: .objcClass, name: className, qualifiedName: className, imagePath: imagePath)
    }

    static func objcProtocol(named protocolName: String, imagePath: String?) -> RelatedType {
        RelatedType(kind: .objcProtocol, name: protocolName, qualifiedName: protocolName, imagePath: imagePath)
    }
}

extension RelatedType.Kind {
    init(_ typeKind: TypeKind) {
        switch typeKind {
        case .enum: self = .swiftEnum
        case .struct: self = .swiftStruct
        case .class: self = .swiftClass
        }
    }
}

extension Sequence<RelatedType> {
    /// The types by qualified name, ignoring case first and exactly where that
    /// ties. The remaining fields break a tie between two types of one name, so
    /// the order never depends on the one the types were found in.
    func sortedByQualifiedName() -> [RelatedType] {
        sorted { left, right in
            switch left.qualifiedName.caseInsensitiveCompare(right.qualifiedName) {
            case .orderedAscending:
                return true
            case .orderedDescending:
                return false
            case .orderedSame:
                return (left.qualifiedName, left.kind.rawValue, left.name, left.imagePath ?? "")
                    < (right.qualifiedName, right.kind.rawValue, right.name, right.imagePath ?? "")
            }
        }
    }
}
