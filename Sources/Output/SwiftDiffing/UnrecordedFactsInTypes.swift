@_spi(Internals) import Demangling

// What a mangled name spells of the types in it, and not every version does
// (``ABIUnrecordedFacts/spelledInTypes``; evolution proposal
// `legacy-swift-metadata`):
//
// - The name of a generic type spells the retroactive conformances of its
//   arguments: those declared neither in the type's module nor in the
//   protocol's. Which ones count differs before Swift 5.0.
// - A function type among the parameters of another spells whether it may
//   escape. Before Swift 4.2 all are spelled as if they might.
//
// Next to such a version, two names of one type differ in nothing but that.
// They print the same, but so do types that are different, so the names are
// compared without it, not as printed.

extension ABIKey {
    /// The key without what its types spell of `facts`: itself when that is
    /// nothing. Only for the mangling of a declaration, a type or a generic
    /// signature; a composed key goes through its parts.
    func without(_ facts: ABIUnrecordedFacts) -> ABIKey {
        guard maySpell(facts), case .mangled(let mangledName) = self,
              // Only the mangling of a declaration has a prefix.
              let node = try? demangleAsNodeTransient(mangledName, isType: !mangledName.hasPrefix("_$") && !mangledName.hasPrefix("$"))
        else { return self }
        return .makeUnwrappingType(for: UnrecordedFactRemover(facts).rewrite(node))
    }

    /// Whether the types in the key may spell something of `facts`. `HC` ends
    /// a conformance and `g` makes it retroactive; `XE` is a function type that
    /// may not escape and `XA` an autoclosure that may. An identifier can have
    /// the letters too, so only demangling the name tells for sure.
    func maySpell(_ facts: ABIUnrecordedFacts) -> Bool {
        guard !facts.isDisjoint(with: .spelledInTypes), case .mangled(let mangledName) = self else { return false }
        let mayHaveRetroactiveConformances = facts.contains(.retroactiveConformances)
        let mayHaveEscapingClosures = facts.contains(.escapingClosures)
        var secondLastLetter: UInt8 = 0
        var lastLetter: UInt8 = 0
        for letter in mangledName.utf8 {
            switch (secondLastLetter, lastLetter, letter) {
            case (UInt8(ascii: "H"), UInt8(ascii: "C"), UInt8(ascii: "g")) where mayHaveRetroactiveConformances: return true
            case (_, UInt8(ascii: "X"), UInt8(ascii: "E")) where mayHaveEscapingClosures: return true
            case (_, UInt8(ascii: "X"), UInt8(ascii: "A")) where mayHaveEscapingClosures: return true
            default: break
            }
            secondLastLetter = lastLetter
            lastLetter = letter
        }
        return false
    }
}

/// Takes what a version does not record off every type, in the way such a
/// version spells the type.
private final class UnrecordedFactRemover: Node.Rewriter {
    private let removesRetroactiveConformances: Bool
    private let removesEscaping: Bool

    init(_ facts: ABIUnrecordedFacts) {
        removesRetroactiveConformances = facts.contains(.retroactiveConformances)
        removesEscaping = facts.contains(.escapingClosures)
        super.init()
    }

    override func visit(_ node: Node) -> Node {
        if removesEscaping, let kind = node.kind.withoutEscaping {
            return .createTransient(kind: kind, children: Array(node.children))
        }
        guard removesRetroactiveConformances, node.children.contains(where: { $0.isListOfRetroactiveConformances }) else { return node }
        return .createTransient(kind: node.kind, children: Array(node.children).filter { !$0.isListOfRetroactiveConformances })
    }
}

extension Node.Kind {
    /// What the compilers before Swift 4.2 made of a function type of this
    /// kind, for the two kinds they did not have.
    fileprivate var withoutEscaping: Node.Kind? {
        switch self {
        case .noEscapeFunctionType: .functionType
        case .escapingAutoClosureType: .autoClosureType
        default: nil
        }
    }
}

extension Node {
    fileprivate var isListOfRetroactiveConformances: Bool {
        kind == .typeList && !children.isEmpty && children.allSatisfy { $0.kind == .retroactiveConformance }
    }
}
