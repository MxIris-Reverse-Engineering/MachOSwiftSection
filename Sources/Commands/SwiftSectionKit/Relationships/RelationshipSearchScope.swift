/// The images a `TypeRelationshipsRequest` looks for subclasses and conforming
/// types in. What any other image declares is not found: the images they link
/// are not searched along with them.
public enum RelationshipSearchScope: Sendable, Hashable {
    /// The request's own image, and these.
    ///
    /// One of which only a part can be read is searched all the same. Only a
    /// diagnostic says so, and none does for most of its Swift metadata.
    ///
    /// When the request's image comes from a dyld shared cache, a `.file` whose
    /// path is the install path of an image of that cache is read from there:
    /// a system framework has no file of its own.
    ///
    /// An image goes by its path. Of two with one path, as two slices of a fat
    /// file or two caches' builds of a framework, the first is searched.
    case images(additional: [MachOSource] = [])
    /// Every image of the dyld shared cache the request's image comes from; for
    /// a file, the file and every image of the running system's cache.
    ///
    /// Takes minutes: there are thousands. One that cannot be read, or not all
    /// of it, is reported instead of ending the search. What could be read of it
    /// is searched, and the report says how many there were.
    case entireDyldSharedCache
}
