import TypeRelationships

/// What a consumer of the JSON a relationship request writes has to declare to
/// read it.
struct DecodedRelationshipReport: Decodable {
    struct Result: Decodable {
        let type: RelatedType
        let nodes: [RelationshipNode]
    }

    let formatVersion: Int
    let searchedImagePaths: [String]
    let results: [Result]
}
