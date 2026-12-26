/// A type in a tree of relationships, with the types one step further from
/// the tree's root underneath.
public struct RelationshipNode: Hashable, Sendable, Codable {
    public let type: RelatedType

    public let children: [RelationshipNode]

    init(type: RelatedType, children: [RelationshipNode] = []) {
        self.type = type
        self.children = children
    }
}
