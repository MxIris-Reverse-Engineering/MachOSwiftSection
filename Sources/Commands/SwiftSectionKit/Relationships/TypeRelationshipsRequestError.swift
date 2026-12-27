import Foundation

/// Why a request about how types relate produced nothing.
public enum TypeRelationshipsRequestError: Error, LocalizedError, Sendable, Equatable {
    /// None of the images searched declares a type by this name or refers to
    /// one.
    case typeNotFound(name: String, searchedImagePaths: [String])
    /// An image to search besides the request's own could not be read. The
    /// others are not searched without it: a report would look complete.
    case searchImageNotReadable(MachOSource, reason: String)

    public var errorDescription: String? {
        switch self {
        case .typeNotFound(let name, let searchedImagePaths):
            "No class, protocol, struct or enum named '\(name)' in \(searchedImagePaths.count == 1 ? "the image" : "the \(searchedImagePaths.count) images") searched"
                // Not an entire dyld shared cache's thousands.
                + (searchedImagePaths.count > 20 ? "." : ": \(searchedImagePaths.joined(separator: ", "))")
        case .searchImageNotReadable(let source, let reason):
            "The image to search '\(source.imageDescription)' could not be read: \(reason)"
        }
    }
}
