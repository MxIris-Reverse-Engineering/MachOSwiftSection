@_spi(Internals) import Demangling

// The mangled name of a generic type spells the retroactive conformances of its
// arguments: those declared neither in the type's module nor in the
// protocol's. Which ones count differs before Swift 5.0
// (``ABIUnrecordedFacts/retroactiveConformances``), so next to such a version
// two spellings of one type differ in nothing but them. They print the same,
// but so do types that are different, so the names are compared without the
// conformances, not as printed (evolution proposal `legacy-swift-metadata`).

extension ABIKey {
    /// The key without the retroactive conformances its types spell: itself
    /// when it has none. Only for the mangling of a declaration, a type or a
    /// generic signature; a composed key goes through its parts.
    var withoutRetroactiveConformances: ABIKey {
        guard spellsRetroactiveConformance, case .mangled(let mangledName) = self,
              // Only the mangling of a declaration has a prefix.
              let node = try? demangleAsNodeTransient(mangledName, isType: !mangledName.hasPrefix("_$") && !mangledName.hasPrefix("$"))
        else { return self }
        return .makeUnwrappingType(for: RetroactiveConformanceRemover().rewrite(node))
    }

    /// Whether the key may spell a retroactive conformance: `HC` ends a
    /// conformance and `g` makes it retroactive. An identifier can have the
    /// letters too, so only demangling the name tells for sure.
    var spellsRetroactiveConformance: Bool {
        guard case .mangled(let mangledName) = self else { return false }
        var matchedLetterCount = 0
        for letter in mangledName.utf8 {
            switch (matchedLetterCount, letter) {
            case (2, UInt8(ascii: "g")): return true
            case (1, UInt8(ascii: "C")): matchedLetterCount = 2
            case (_, UInt8(ascii: "H")): matchedLetterCount = 1
            default: matchedLetterCount = 0
            }
        }
        return false
    }
}

/// Takes the retroactive conformances off every type that lists some.
private final class RetroactiveConformanceRemover: Node.Rewriter {
    override func visit(_ node: Node) -> Node {
        guard node.children.contains(where: { $0.isListOfRetroactiveConformances }) else { return node }
        return .createTransient(kind: node.kind, children: Array(node.children).filter { !$0.isListOfRetroactiveConformances })
    }
}

extension Node {
    fileprivate var isListOfRetroactiveConformances: Bool {
        kind == .typeList && !children.isEmpty && children.allSatisfy { $0.kind == .retroactiveConformance }
    }
}

/// The keys to match the members of one container by, or the globals, where a
/// version does not say which conformances are retroactive: such a version's
/// member has the key of the member that is the same in the closest version
/// that does say.
///
/// Empty, and without cost, for versions that all say.
struct MemberKeyAlignment {
    /// Per version, the keys to replace; empty when there are none at all.
    private var replacementsByVersion: [[ABIKey: ABIKey]] = []

    /// `perVersionMembers[index]` is `nil` for a version without the container.
    init(of perVersionMembers: [[MemberRecord]?], recordsRetroactiveConformances: [Bool]) {
        guard recordsRetroactiveConformances.contains(false) else { return }
        var comparableKeys: [ABIKey: ABIKey] = [:]
        for case let members? in perVersionMembers {
            for member in members where member.identityKey.spellsRetroactiveConformance && comparableKeys[member.identityKey] == nil {
                comparableKeys[member.identityKey] = member.identityKey.withoutRetroactiveConformances
            }
        }
        guard !comparableKeys.isEmpty else { return }

        // Per version, the keys of the members some version spells with a
        // retroactive conformance, by the key without it.
        let affectedKeys = Set(comparableKeys.values)
        let keysByVersion = perVersionMembers.map { members in
            var keys: [ABIKey: ABIKey] = [:]
            for member in members ?? [] {
                let comparableKey = comparableKeys[member.identityKey] ?? member.identityKey
                guard affectedKeys.contains(comparableKey), keys[comparableKey] == nil else { continue }
                keys[comparableKey] = member.identityKey
            }
            return keys
        }
        replacementsByVersion = keysByVersion.enumerated().map { versionIndex, keys in
            guard !recordsRetroactiveConformances[versionIndex] else { return [:] }
            // A later version before an earlier one, as for the containers.
            let closestIndices = Array(keysByVersion.indices[(versionIndex + 1)...]) + Array(keysByVersion.indices[..<versionIndex].reversed())
            let recordingIndices = closestIndices.filter { recordsRetroactiveConformances[$0] }
            var replacements: [ABIKey: ABIKey] = [:]
            for (comparableKey, key) in keys {
                // Without a version that says, all take the key of the last.
                let replacement = recordingIndices.lazy.compactMap { keysByVersion[$0][comparableKey] }.first
                    ?? keysByVersion.reversed().lazy.compactMap { $0[comparableKey] }.first
                guard let replacement, replacement != key else { continue }
                replacements[key] = replacement
            }
            return replacements
        }
    }

    /// The key to match the member called `key` in the version at
    /// `versionIndex` by.
    func key(for key: ABIKey, inVersionAt versionIndex: Int) -> ABIKey {
        guard !replacementsByVersion.isEmpty else { return key }
        return replacementsByVersion[versionIndex][key] ?? key
    }
}
