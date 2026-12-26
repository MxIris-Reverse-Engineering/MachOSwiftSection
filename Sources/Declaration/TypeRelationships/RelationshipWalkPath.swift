/// The path from the type a walk starts at to the one it stands on.
///
/// A path rather than a set of everything visited: a protocol reached along two
/// paths, as `NSObject` below two protocols of one class, belongs under both,
/// while a type met again on its own path is a cycle, which only a damaged
/// image has.
struct RelationshipWalkPath {
    /// How many levels a walk goes below the type it starts at. A backstop for
    /// a damaged image; no real hierarchy comes near it.
    static let maximumDepth = 64

    /// What tells one type from another along a path. A class and a protocol of
    /// one name are two types. Swift protocols go by qualified name, the
    /// spelling their relationships are recorded under.
    private enum Identity: Hashable {
        case objcClass(name: String)
        case objcProtocol(name: String)
        case swiftType(name: String)
        case swiftProtocol(qualifiedName: String)

        init(_ type: RelatedType) {
            switch type.kind {
            case .objcClass: self = .objcClass(name: type.name)
            case .objcProtocol: self = .objcProtocol(name: type.name)
            case .swiftClass, .swiftStruct, .swiftEnum: self = .swiftType(name: type.name)
            case .swiftProtocol: self = .swiftProtocol(qualifiedName: type.qualifiedName)
            }
        }
    }

    private var identities: Set<Identity>

    private var depth = 0

    init(startingAt type: RelatedType) {
        identities = [Identity(type)]
    }

    /// The path one level further, onto `type`; `nil` when the type is on the
    /// path already or the path is as deep as a walk goes.
    ///
    /// Throws `CancellationError` when the task is cancelled, so a walk cut
    /// short is never handed out as the whole answer.
    func descending(into type: RelatedType) throws -> RelationshipWalkPath? {
        try Task.checkCancellation()
        let identity = Identity(type)
        guard depth < Self.maximumDepth, !identities.contains(identity) else { return nil }
        var path = self
        path.identities.insert(identity)
        path.depth += 1
        return path
    }
}
