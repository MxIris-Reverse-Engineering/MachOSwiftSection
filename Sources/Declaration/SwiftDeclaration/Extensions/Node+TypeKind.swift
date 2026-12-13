import Demangling
extension Node {
    /// The declaration kind a type tree spells, or `nil` for a tree that
    /// names no nominal type.
    ///
    /// The kind is the outermost nominal's — the one the tree names — never
    /// that of a type in its context or among its generic arguments. A search
    /// of the whole tree took the first `enum` it met: a struct nested in an
    /// enum read as an enum, and so did `MutableBox<Swift.Optional<…>>`.
    ///
    /// A `typeAlias` counts as a value type: in a type tree it is how the
    /// compiler spells a C typedef the importer promoted to its own nominal
    /// type (`__C.NSNotificationName`, `__C.CGColorRef`; evolution proposal
    /// `type-import-info-identity`). Whether the descriptor behind it is a
    /// struct or a CF class is not recoverable from the tree, and nothing
    /// prints a declaration keyword for such a type — the kind only has to
    /// exist so the name can be built and keyed.
    public var typeKind: TypeKind? {
        var node = self
        switch kind {
        case .type, .enum, .boundGenericEnum, .structure, .boundGenericStructure, .class, .boundGenericClass, .typeAlias, .boundGenericTypeAlias:
            // A bare nominal is the type itself; searched for a `Type`, a
            // bound context (`Outer<A>.Inner`) would answer with `Outer`.
            break
        default:
            node = first(of: .type) ?? self
        }
        while node.kind == .type, let child = node.firstChild {
            node = child
        }
        switch node.kind {
        case .enum, .boundGenericEnum:
            return .enum
        case .structure, .boundGenericStructure:
            return .struct
        case .class, .boundGenericClass:
            return .class
        case .typeAlias, .boundGenericTypeAlias:
            return .struct
        default:
            return nil
        }
    }
}
