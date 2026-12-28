import Semantic

extension AnnotationRegion.Kind {
    private static let memberPrefix = "member."

    /// One member of a definition: its declaration and the comments above it,
    /// marked when `SwiftDeclarationPrintConfiguration.marksMembers` is on
    /// (evolution proposal `member-addresses-and-type-interface`).
    ///
    /// One kind per member (`member.$s4Demo3BoxV5valueSivg`), so a host goes
    /// from a member (`SwiftInterfaceMember.identifier`) to its text by
    /// comparing kinds, and back through ``memberIdentifier``. Not a comment:
    /// a host drawing annotation regions as comments leaves these out.
    ///
    /// `identifier` must not contain control characters.
    public static func member(_ identifier: String) -> Self {
        Self(memberPrefix + identifier)
    }

    /// The identifier of a ``member(_:)`` kind; `nil` for any other kind.
    public var memberIdentifier: String? {
        rawValue.hasPrefix(Self.memberPrefix) ? String(rawValue.dropFirst(Self.memberPrefix.count)) : nil
    }
}
