/// A type in a tree of relationships, with the types one step further from
/// the tree's root underneath.
public struct RelationshipNode: Hashable, Sendable, Codable {
    public let type: RelatedType

    public let children: [RelationshipNode]

    /// A node of a tree a host puts together itself, out of lists or of parts
    /// of the trees a ``RelationshipGraph`` returns.
    public init(type: RelatedType, children: [RelationshipNode] = []) {
        self.type = type
        self.children = children
    }
}
