import Foundation

/// Why a request about how types relate produced nothing.
public enum TypeRelationshipsRequestError: Error, LocalizedError, Sendable, Equatable {
    /// None of the images searched declares a type by this name or refers to
    /// one.
    case typeNotFound(name: String, searchedImagePaths: [String])

    public var errorDescription: String? {
        switch self {
        case .typeNotFound(let name, let searchedImagePaths):
            "No class, protocol, struct or enum named '\(name)' in \(searchedImagePaths.count == 1 ? "the image" : "the \(searchedImagePaths.count) images") searched: \(searchedImagePaths.joined(separator: ", "))"
        }
    }
}
