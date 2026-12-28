import Foundation

/// Why an `InterfaceRequest` for one type printed nothing.
public enum InterfaceRequestError: Error, LocalizedError, Sendable, Equatable {
    /// The image knows the type and says nothing about it in Swift: it is
    /// written in Objective-C, or another image's and only referred to.
    /// `objcDeclarationNames` are the names `ObjCInterfaceRequest` prints the
    /// image's Objective-C declarations of it by; empty when it has none.
    case noSwiftDeclaration(typeName: String, imagePath: String, objcDeclarationNames: [String])

    public var errorDescription: String? {
        switch self {
        case .noSwiftDeclaration(let typeName, let imagePath, let objcDeclarationNames):
            "\(imagePath) has no Swift declaration of \(typeName)"
                + (objcDeclarationNames.isEmpty ? "." : ", only the Objective-C \(objcDeclarationNames.joined(separator: ", ")).")
        }
    }
}
