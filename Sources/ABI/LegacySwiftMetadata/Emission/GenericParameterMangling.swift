/// Writes references to generic parameters as type manglings.
///
/// An old record names a parameter by its place among all parameters in
/// scope, a mangling by its depth and its place at that depth.
struct GenericParameterMangling {
    /// How many parameters are in scope at each depth, outermost first: 1 and 3
    /// for `Outer<A>.Inner<B, C>`. A context that declares no parameter of its
    /// own opens no depth.
    let cumulativeParameterCounts: [Int]

    /// Takes the counts of the contexts in any order, repetitions included.
    init(cumulativeParameterCounts: some Sequence<Int>) {
        self.cumulativeParameterCounts = Set(cumulativeParameterCounts).filter { $0 > 0 }.sorted()
    }

    /// The mangling of the parameter at `parameterIndex`, or of the associated
    /// type reached from it by `associatedTypeNames`. `nil` when there is no
    /// such parameter, or for a name this cannot spell.
    func mangledName(ofParameterAt parameterIndex: Int, associatedTypeNames: [String] = []) -> String? {
        guard parameterIndex >= 0,
              let depth = cumulativeParameterCounts.firstIndex(where: { parameterIndex < $0 })
        else { return nil }
        let indexAtDepth = parameterIndex - (depth == 0 ? 0 : cumulativeParameterCounts[depth - 1])
        let isFirstParameter = depth == 0 && indexAtDepth == 0
        // The first parameter has a spelling of its own in every form.
        let position = if isFirstParameter {
            ""
        } else if depth == 0 {
            Self.mangledIndex(indexAtDepth - 1)
        } else {
            "d" + Self.mangledIndex(depth - 1) + Self.mangledIndex(indexAtDepth)
        }

        var identifiers: [String] = []
        for name in associatedTypeNames {
            guard let identifier = Self.mangledIdentifier(name) else { return nil }
            identifiers.append(identifier)
        }
        guard let firstIdentifier = identifiers.first else {
            return isFirstParameter ? "x" : "q" + position
        }
        if identifiers.count == 1 {
            return firstIdentifier + (isFirstParameter ? "Qz" : "Qy" + position)
        }
        return firstIdentifier + "_" + identifiers.dropFirst().joined() + (isFirstParameter ? "QZ" : "QY" + position)
    }

    /// `_` for 0, `0_` for 1 and so on.
    private static func mangledIndex(_ index: Int) -> String {
        index == 0 ? "_" : "\(index - 1)_"
    }

    /// The name with its length in front, or `nil` for one that would need
    /// Punycode or is no identifier.
    static func mangledIdentifier(_ name: String) -> String? {
        guard let firstByte = name.utf8.first, name.utf8.allSatisfy({ $0 > 0x20 && $0 < 0x7F }),
              !(UInt8(ascii: "0") ... UInt8(ascii: "9")).contains(firstByte)
        else { return nil }
        return "\(name.utf8.count)\(name)"
    }
}
