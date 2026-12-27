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

    /// What tells one type from another along a path, and on one level of a
    /// tree. A class and a protocol of one runtime name are two types, while
    /// the copies of an Objective-C protocol are one. Swift types go by mangled
    /// name: two private ones of one qualified name are two. So are the types
    /// two images declare under one name.
    enum Identity: Hashable {
        case objcClass(name: String, imagePath: String?)
        case objcProtocol(name: String)
        case swiftType(name: String, imagePath: String?)
        case swiftProtocol(name: String, imagePath: String?)

        init(_ type: RelatedType) {
            switch type.kind {
            case .objcClass: self = .objcClass(name: type.name, imagePath: type.imagePath)
            case .objcProtocol: self = .objcProtocol(name: type.name)
            case .swiftClass, .swiftStruct, .swiftEnum: self = .swiftType(name: type.name, imagePath: type.imagePath)
            case .swiftProtocol: self = .swiftProtocol(name: type.name, imagePath: type.imagePath)
            }
        }

        /// By name alone: a walk hashes every type it meets several times, an
        /// image path is longer than most names, and few names have two images.
        func hash(into hasher: inout Hasher) {
            switch self {
            case .objcClass(let name, _),
                 .objcProtocol(let name),
                 .swiftType(let name, _),
                 .swiftProtocol(let name, _):
                hasher.combine(name)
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
