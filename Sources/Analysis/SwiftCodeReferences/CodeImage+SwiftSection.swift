import MachOKit
import MachOSwiftSection
@_spi(Internals) import MachOCodeReferences

// `CodeImage` is `@_spi(Internals)`, so what an extension of it declares is
// too: a file using `swiftSectionReader` imports this module with
// `@_spi(Internals)`, or the member reads as inaccessible.
extension CodeImage {
    /// The image's reader as MachOSwiftSection reads it: both kinds of
    /// reader an analyzer makes images of are one. Opened into a `some`
    /// parameter (SE-0352), the reads that need it stay generic.
    package var swiftSectionReader: (any MachOSwiftSectionRepresentableWithCache)? {
        reader as? any MachOSwiftSectionRepresentableWithCache
    }
}
