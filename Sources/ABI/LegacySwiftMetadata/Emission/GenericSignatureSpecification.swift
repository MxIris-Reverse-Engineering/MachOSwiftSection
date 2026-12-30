import MachOSwiftSection

/// The generic parameters and the `where` clause of a context.
struct GenericSignatureSpecification {
    struct Parameter: Hashable {
        /// Whether the parameter's metadata is among the type's generic
        /// arguments; not so for one a same-type constraint fixes.
        let hasKeyArgument: Bool

        /// As `GenericParamDescriptor` reads it. The old compilers know type
        /// parameters only.
        var rawValue: UInt8 {
            GenericParamKind.type.rawValue | (hasKeyArgument ? 0x80 : 0)
        }
    }

    /// Every parameter in scope, those of the enclosing contexts first.
    var parameters: [Parameter]
    /// Every constraint in scope, those of the enclosing contexts first.
    var requirements: [GenericRequirementSpecification]
    /// How many words of generic arguments the type's metadata has: key
    /// parameters and witness tables.
    var keyArgumentCount: UInt16
}

/// One constraint of a `where` clause.
struct GenericRequirementSpecification: Hashable {
    enum Constraint: Hashable {
        case conformance(ProtocolReference)
        /// The address of the other type's mangled name.
        case sameType(nameAddress: UInt64)
        /// The address of the superclass's mangled name.
        case superclass(nameAddress: UInt64)
        case layout(GenericRequirementLayoutKind)
    }

    /// The constrained parameter as a type mangling without a prefix: `x`,
    /// `q_`, `7ElementSTQz` (see ``GenericParameterMangling``).
    let subject: String
    let constraint: Constraint
    /// Whether a witness table for it is among the type's generic arguments.
    let hasKeyArgument: Bool
}
