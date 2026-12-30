@_spi(Internals) import Demangling

/// Writes references to generic parameters as type manglings.
///
/// An old record names a parameter by its place among all parameters in
/// scope, a mangling by its depth and its place at that depth.
struct GenericParameterMangling {
    /// One step of a path of associated types.
    ///
    /// Swift 5 has the declaring protocol behind the name of every associated
    /// type in a constraint, `7ElementSTQz` and not `7ElementQz`, whether or
    /// not the name alone would do (`IRGenMangler::withSymbolicReferences`
    /// turns `OptimizeProtocolNames` off). Readers tell constraints apart by
    /// it, and compare those of two builds.
    struct AssociatedType {
        let name: String
        /// The protocol declaring it, `Type > Protocol`.
        let protocolNode: Node
    }

    /// How many parameters are in scope at each depth, outermost first: 1 and 3
    /// for `Outer<A>.Inner<B, C>`. A context that declares no parameter of its
    /// own opens no depth.
    let cumulativeParameterCounts: [Int]

    /// Takes the counts of the contexts in any order, repetitions included.
    init(cumulativeParameterCounts: some Sequence<Int>) {
        self.cumulativeParameterCounts = Set(cumulativeParameterCounts).filter { $0 > 0 }.sorted()
    }

    /// The mangling of the parameter at `parameterIndex`, or of the associated
    /// type reached from it by `associatedTypes`. `nil` when there is no such
    /// parameter, or for a name that has no spelling.
    ///
    /// A protocol is always spelled out. Swift 5 has a symbolic reference in
    /// its place where the constraint is written in the file declaring the
    /// protocol, which an old record does not tell; a reader makes the same of
    /// both.
    func mangledName(ofParameterAt parameterIndex: Int, associatedTypes: [AssociatedType] = []) -> String? {
        guard parameterIndex >= 0,
              let depth = cumulativeParameterCounts.firstIndex(where: { parameterIndex < $0 })
        else { return nil }
        let indexAtDepth = parameterIndex - (depth == 0 ? 0 : cumulativeParameterCounts[depth - 1])
        var typeNode = Node.createTransient(kind: .type, child: .createTransient(kind: .dependentGenericParamType, children: [
            .createTransient(kind: .index, index: UInt64(depth)),
            .createTransient(kind: .index, index: UInt64(indexAtDepth)),
        ]))
        for associatedType in associatedTypes {
            guard Self.canBeginIdentifier(associatedType.name) else { return nil }
            typeNode = .createTransient(kind: .type, child: .createTransient(kind: .dependentMemberType, children: [
                typeNode,
                .createTransient(kind: .dependentAssociatedTypeRef, children: [
                    .createTransient(kind: .identifier, text: associatedType.name),
                    associatedType.protocolNode,
                ]),
            ]))
        }
        // A control character in a damaged name would be taken for a symbolic
        // reference.
        guard let mangledName = try? mangleAsString(typeNode), mangledName.utf8.allSatisfy(Self.isPrintable) else { return nil }
        return mangledName
    }

    /// The name with its length in front, or `nil` for one that would need
    /// Punycode or is no identifier.
    static func mangledIdentifier(_ name: String) -> String? {
        guard canBeginIdentifier(name), name.utf8.allSatisfy(isPrintable) else { return nil }
        return "\(name.utf8.count)\(name)"
    }

    /// A digit would run on from the length in front of the name.
    private static func canBeginIdentifier(_ name: String) -> Bool {
        guard let firstByte = name.utf8.first else { return false }
        return !(UInt8(ascii: "0") ... UInt8(ascii: "9")).contains(firstByte)
    }

    private static func isPrintable(_ byte: UInt8) -> Bool {
        byte > 0x20 && byte < 0x7F
    }
}
