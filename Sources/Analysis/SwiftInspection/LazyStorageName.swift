/// The name of the stored property the compiler puts behind a `lazy var`. A
/// field record has it, and so has every symbol of the storage; the accessors
/// go by the name in the source.
///
/// Neither spelling is one a source has: an identifier has no dot in it, and
/// only the compiler begins one with a dollar sign. The exception is a raw
/// identifier of Swift 6.2, which could be `` `count.storage` ``, and nothing in
/// a field record tells one of these.
package enum LazyStorageName {
    /// Before the property's name since Swift 5.1.
    package static let prefix = "$__lazy_storage_$_"
    /// Behind it up to Swift 5.0: `count.storage`.
    package static let suffix = ".storage"

    /// The name of the `lazy var` whose storage is called `name`, or `nil` for
    /// the name of anything else.
    package static func propertyName(ofStorageNamed name: String) -> String? {
        let propertyName: Substring
        if name.hasPrefix(prefix) {
            propertyName = name.dropFirst(prefix.count)
        } else if name.hasSuffix(suffix) {
            propertyName = name.dropLast(suffix.count)
        } else {
            return nil
        }
        return propertyName.isEmpty ? nil : String(propertyName)
    }
}
