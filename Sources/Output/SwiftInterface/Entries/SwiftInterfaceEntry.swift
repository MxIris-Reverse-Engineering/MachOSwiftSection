import SwiftDeclaration

/// One item of the list a host shows for an image's Swift side: a type or
/// protocol the image declares, or what it adds to one of another image
/// (evolution proposal `member-addresses-and-type-interface`).
///
/// ``SwiftInterfaceEntryCatalog`` lists an image's entries and answers which
/// definitions each one prints.
public struct SwiftInterfaceEntry: Hashable, Sendable {
    /// What an entry is about.
    public enum Subject: Hashable, Sendable {
        case type(TypeName)
        case `protocol`(ProtocolName)
        /// An `@objc` protocol declared in Swift, which has no descriptor.
        case objcProtocol(ProtocolName)
        /// The image's extensions of a type that has no entry holding them:
        /// another image's, or one imported from C.
        case typeExtension(ExtensionName)
        /// The image's extensions of another image's protocol.
        case protocolExtension(ExtensionName)
        /// The image's extensions of a type known by a type alias alone.
        case typeAliasExtension(ExtensionName)
        /// The conformances the image declares of a type that has no entry
        /// holding them, the Objective-C protocols its categories adopt
        /// included.
        case conformance(ExtensionName)
    }

    public let subject: Subject

    /// The types and protocols nested in the subject, each an entry of its
    /// own. The specializations a host makes of a generic type are not among
    /// them.
    public let children: [SwiftInterfaceEntry]

    init(subject: Subject, children: [SwiftInterfaceEntry] = []) {
        self.subject = subject
        self.children = children
    }
}
