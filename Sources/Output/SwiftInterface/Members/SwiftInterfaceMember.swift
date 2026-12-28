import SwiftDeclaration
import SwiftSymbols

/// A member an entry's interface declares, with the code behind it (evolution
/// proposal `member-addresses-and-type-interface`).
///
/// ``SwiftInterfaceDefinition/members(in:)`` lists a block's members.
public struct SwiftInterfaceMember: Hashable, Sendable {
    public enum Kind: String, Hashable, Sendable, Codable, CaseIterable {
        case function
        /// The part of a class's `init` that fills in an allocated instance,
        /// which a subclass calls. The declaration model keeps none as of now:
        /// a class's `init` is listed as its ``allocator``.
        case initializer
        /// `init` as a caller reaches it: it allocates the instance of a
        /// class, and makes the value of any other type.
        case allocator
        /// A property, stored ones included when the image keeps an accessor
        /// of theirs.
        case variable
        case `subscript`
        case deinitializer
    }

    /// One function that implements a member, or the memory it is stored in.
    public struct Implementation: Hashable, Sendable {
        public enum Role: Hashable, Sendable {
            /// The function itself; for a `deinit`, what frees the instance,
            /// which is the source's own `deinit` for a `~Copyable` type.
            case body
            case accessor(AccessorKind)
            /// Where the value of a stored `static` property lies: data, not
            /// code.
            case storage
            /// The body of a class's `deinit`, which its ``body`` calls.
            case destructor
        }

        public let role: Role

        /// Mangled, as the image's symbol table spells it.
        public let symbolName: String

        /// The unslid virtual address, the one the interface's address
        /// comments print; for an image in a dyld shared cache, the shared
        /// region's start is part of it.
        public let address: UInt64
    }

    /// The key the `AnnotationRegion` of kind `member(_:)` around this
    /// member's text carries. Unique within its block, but not among the
    /// blocks of an entry: two conformances a protocol's default
    /// implementation satisfies both list it.
    public let identifier: String

    /// Without parameter labels: `insert`, `init`, `subscript`, `deinit`.
    public let name: String

    /// With parameter labels where the member takes parameters:
    /// `insert(_:at:)`, `init(rootView:)`, `subscript(_:)`. ``name`` for a
    /// property and a `deinit`.
    public let fullName: String

    public let kind: Kind

    /// Whether the member belongs to the type itself, declared `static` or
    /// `class`. `false` for an initializer.
    public let isStatic: Bool

    /// Whether the member is a requirement of a protocol. Its addresses are
    /// then those of the requirement's records in the protocol's descriptor,
    /// where no code lies.
    public let isRequirement: Bool

    /// One for a function, one per accessor for a property or subscript, the
    /// storage of a `static` one beside them, and two for a class's `deinit`.
    /// Never empty: a member the image keeps no symbol of is not listed.
    public let implementations: [Implementation]
}
