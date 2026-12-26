/// The images a `TypeRelationshipsRequest` looks for subclasses and conforming
/// types in. What any other image declares is not found: the images they link
/// are not searched along with them.
public enum RelationshipSearchScope: Sendable, Hashable {
    /// The request's own image, and these.
    ///
    /// When the request's image comes from a dyld shared cache, a `.file` whose
    /// path is the install path of an image of that cache is read from there:
    /// a system framework has no file of its own.
    ///
    /// An image goes by its path. Of two with one path, as two slices of a fat
    /// file or two caches' builds of a framework, the first is searched.
    case images(additional: [MachOSource] = [])
}
