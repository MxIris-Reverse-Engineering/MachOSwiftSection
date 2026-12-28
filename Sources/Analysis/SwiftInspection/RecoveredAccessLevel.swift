/// How far a declaration can be seen, as far as the binary tells.
///
/// The compiler turns access levels into symbol linkage and records nothing
/// else of them, so several source spellings come back as one level
/// (evolution proposal `access-level-recovery`).
public enum RecoveredAccessLevel: Sendable, Hashable {
    /// Visible outside its module. An upper bound: `open`, `package` and
    /// `@usableFromInline internal` leave the same traces as `public`, and
    /// `@_spi` leaves none at all.
    case `public`

    /// Visible inside its module — or a public function that is only ever
    /// compiled into its callers (`@_alwaysEmitIntoClient`), whose own symbol
    /// the compiler hides like an internal one's.
    case `internal`

    /// Visible inside its file. `private` reads the same: the compiler
    /// treats it as `fileprivate` before it generates any code.
    case `fileprivate`

    /// Not public, and nothing in the image tells which level it is.
    case nonpublic

    /// Not visible outside the declaration it is in, a private or a local
    /// one: the binary records no level of its own.
    case limitedByEnclosingDeclaration

    /// The source can spell a level here, and nothing in the image tells
    /// which one it is.
    case undetermined
}

/// What an access level was read from.
package enum AccessLevelEvidence: Sendable, Hashable {
    /// The declaration's own name carries the discriminator of its file, or
    /// an anonymous context wraps its descriptor.
    case privateDiscriminator

    /// The compiler emitted a property descriptor, which it does only for a
    /// property a key path outside the module can name.
    case propertyDescriptor

    /// The member's method descriptor is exported, or the member has a
    /// dispatch thunk.
    case methodDescriptor

    /// A symbol of the declaration's own is exported.
    case exportedSymbol

    /// The declaration has symbols and none is exported.
    case symbolNotExported

    /// A stored property without a getter symbol; a public one always has
    /// an exported getter.
    case noAccessorSymbol
}
