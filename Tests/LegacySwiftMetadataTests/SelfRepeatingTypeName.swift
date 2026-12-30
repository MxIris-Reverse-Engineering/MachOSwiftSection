/// The mangled name of `[[A: B]: [A: B]]` and on like that: a dictionary with
/// the one of the level before for its keys and for its values.
///
/// The name says what it repeats by a number, so it is a few characters longer
/// with every level, and its tree has one node for both places. The ways
/// through the tree double each time. No compiler wrote such a name.
enum SelfRepeatingTypeName {
    /// More ways through the tree than anything gets done with.
    static let endlessLevelCount = 40

    /// `keyAndValue` are the innermost ones. `substitutionCount` is how many
    /// types a name has in front of this one that count as named before.
    static func text(levelCount: Int = endlessLevelCount, keyAndValue: String = "xq_", substitutionCount: Int = 0) -> String {
        let repetitions = (0 ..< levelCount - 1).map { "\(substitution(substitutionCount + $0))G" }
        return String(repeating: "SDy", count: levelCount) + keyAndValue + "G" + repetitions.joined()
    }

    private static func substitution(_ index: Int) -> String {
        let letterCount = 26
        return switch index {
        case ..<letterCount: "A\(Character(UnicodeScalar(UInt8(ascii: "A") + UInt8(index))))"
        case letterCount: "A_"
        default: "A\(index - letterCount - 1)_"
        }
    }
}
