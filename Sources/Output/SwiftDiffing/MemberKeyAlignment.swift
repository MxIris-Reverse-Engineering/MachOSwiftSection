/// The keys to match the members of one container by, or the globals, where a
/// version does not record all that their names spell
/// (``ABIUnrecordedFacts/spelledInTypes``; evolution proposal
/// `legacy-swift-metadata`).
///
/// - Two members of two versions may be one when their names differ in nothing
///   but what either version does not record. What both record tells them apart.
/// - Where each may be the other and nothing else, they are one, and the member
///   gets the name it has in the version that records more, the closest of
///   several.
/// - Where one may be several, nothing tells which it is: `f(_:)` of Swift 4.0
///   beside an `f(_:)` whose closure may escape and another whose closure may
///   not. Then it has no key, and the version cannot show any of the several
///   (``concealment(of:ofVersionAt:inVersionAt:)``). A name both versions have
///   does not settle it: the one without the fact spells it for either.
///
/// Empty, and without cost, for versions that all record everything.
package struct MemberKeyAlignment: Sendable {
    /// What the members of another version make of one.
    private enum Counterpart {
        /// The key of the only one it may be, itself the only one that may be
        /// that. The two can be the same.
        case one(ABIKey, versionIndex: Int)
        case several
    }

    /// What each version does not record. This and what follows is empty when no
    /// name spells anything that some version does not record.
    private var unrecordedFactsByVersion: [ABIUnrecordedFacts] = []
    /// The keys to replace.
    private var replacementsByVersion: [[ABIKey: ABIKey]] = []
    /// The keys of members that may be several of another version.
    private var ambiguousKeysByVersion: [Set<ABIKey>] = []

    /// `perVersionMembers[index]` is `nil` for a version without the container.
    package init<Member>(
        of perVersionMembers: [[Member]?],
        identityKey: (Member) -> ABIKey,
        unrecordedFactsByVersion allUnrecordedFactsByVersion: [ABIUnrecordedFacts]
    ) {
        let factsSomeVersionLacks = allUnrecordedFactsByVersion.reduce(into: ABIUnrecordedFacts()) { $0.formUnion($1) }.intersection(.spelledInTypes)
        guard !factsSomeVersionLacks.isEmpty else { return }
        let unrecordedFactsByVersion = allUnrecordedFactsByVersion.map { $0.intersection(.spelledInTypes) }

        let keysByVersion = perVersionMembers.map { members in (members ?? []).map { identityKey($0) } }
        var comparableKeys = ComparableKeys()
        // What is left of a name another one may be the same as.
        var affectedKeys: Set<ABIKey> = []
        for key in keysByVersion.joined() where key.maySpell(factsSomeVersionLacks) {
            let comparableKey = comparableKeys.key(key, without: factsSomeVersionLacks)
            if comparableKey != key {
                affectedKeys.insert(comparableKey)
            }
        }
        guard !affectedKeys.isEmpty else { return }

        // Per version, the names that may be the same as another, by what is
        // left of them.
        var groupsByVersion: [[ABIKey: [ABIKey]]] = []
        for keys in keysByVersion {
            var groups: [ABIKey: [ABIKey]] = [:]
            for key in Set(keys) {
                let comparableKey = comparableKeys.key(key, without: factsSomeVersionLacks)
                guard affectedKeys.contains(comparableKey) else { continue }
                groups[comparableKey, default: []].append(key)
            }
            groupsByVersion.append(groups)
        }

        // Every counterpart is found by the names as they are recorded, so that
        // the order of the versions here makes no difference.
        var counterpartsByVersion: [[ABIKey: Counterpart]] = []
        for (versionIndex, groups) in groupsByVersion.enumerated() {
            var counterparts: [ABIKey: Counterpart] = [:]
            let referenceIndices = Self.referenceIndices(forVersionAt: versionIndex, unrecordedFactsByVersion)
            for (groupKey, keys) in groups {
                for referenceIndex in referenceIndices {
                    guard let referenceKeys = groupsByVersion[referenceIndex][groupKey] else { continue }
                    let unrecordedFacts = unrecordedFactsByVersion[versionIndex].union(unrecordedFactsByVersion[referenceIndex])
                    for key in keys where counterparts[key] == nil {
                        let comparableKey = comparableKeys.key(key, without: unrecordedFacts)
                        let candidates = referenceKeys.filter { comparableKeys.key($0, without: unrecordedFacts) == comparableKey }
                        guard let candidate = candidates.first else { continue }
                        let rivals = keys.filter { comparableKeys.key($0, without: unrecordedFacts) == comparableKey }
                        if candidates.count == 1, rivals.count == 1 {
                            counterparts[key] = .one(candidate, versionIndex: referenceIndex)
                        } else if Set(candidates) == Set(rivals) {
                            // Several, and each is there under its own name.
                            counterparts[key] = .one(key, versionIndex: referenceIndex)
                        } else {
                            counterparts[key] = .several
                        }
                    }
                }
            }
            counterpartsByVersion.append(counterparts)
        }

        var replacementsByVersion = [[ABIKey: ABIKey]](repeating: [:], count: groupsByVersion.count)
        var ambiguousKeysByVersion = [Set<ABIKey>](repeating: [], count: groupsByVersion.count)
        for (versionIndex, counterparts) in counterpartsByVersion.enumerated() {
            for key in counterparts.keys {
                guard let replacement = Self.name(of: key, inVersionAt: versionIndex, counterpartsByVersion) else {
                    ambiguousKeysByVersion[versionIndex].insert(key)
                    continue
                }
                guard replacement != key else { continue }
                replacementsByVersion[versionIndex][key] = replacement
            }
        }
        self.unrecordedFactsByVersion = unrecordedFactsByVersion
        self.replacementsByVersion = replacementsByVersion
        self.ambiguousKeysByVersion = ambiguousKeysByVersion
    }

    /// The versions whose names those of the one at `versionIndex` may take,
    /// the first to have the member first: the ones that record more, the
    /// closest first and a later one before an earlier, as for the containers;
    /// then, from the last, the later ones that record no more and no less, or
    /// something else.
    private static func referenceIndices(forVersionAt versionIndex: Int, _ unrecordedFactsByVersion: [ABIUnrecordedFacts]) -> [Int] {
        let unrecordedFacts = unrecordedFactsByVersion[versionIndex]
        guard !unrecordedFacts.isEmpty else { return [] }
        let laterIndices = Array(versionIndex + 1 ..< unrecordedFactsByVersion.count)
        let earlierIndices = Array(0 ..< versionIndex)
        let closestIndices: [Int] = laterIndices + earlierIndices.reversed()
        let indicesRecordingMore = closestIndices.filter { unrecordedFactsByVersion[$0].isStrictSubset(of: unrecordedFacts) }
        let otherIndices = laterIndices.filter { laterIndex in
            let laterFacts = unrecordedFactsByVersion[laterIndex]
            return !laterFacts.isStrictSubset(of: unrecordedFacts) && !laterFacts.isStrictSuperset(of: unrecordedFacts)
        }
        return indicesRecordingMore + otherIndices.reversed()
    }

    /// The name `key` goes by: the version it was found in can lack a fact as
    /// well, and have the name from a third. `nil` when one of these names may
    /// be several.
    private static func name(of key: ABIKey, inVersionAt versionIndex: Int, _ counterpartsByVersion: [[ABIKey: Counterpart]]) -> ABIKey? {
        var name = key
        var nameVersionIndex = versionIndex
        for _ in counterpartsByVersion.indices {
            switch counterpartsByVersion[nameVersionIndex][name] {
            case .one(let nextName, versionIndex: let nextVersionIndex)?:
                name = nextName
                nameVersionIndex = nextVersionIndex
            case .several?:
                return nil
            case nil:
                return name
            }
        }
        return name
    }

    // MARK: - Asking

    /// The key to match the member called `key` in the version at
    /// `versionIndex` by; `nil` for one that may be several of another version,
    /// which takes no part in the comparison.
    package func key(for key: ABIKey, inVersionAt versionIndex: Int) -> ABIKey? {
        guard !replacementsByVersion.isEmpty else { return key }
        guard !ambiguousKeysByVersion[versionIndex].contains(key) else { return nil }
        return replacementsByVersion[versionIndex][key] ?? key
    }

    /// Whether the version has members ``key(for:inVersionAt:)`` has no key
    /// for.
    func hasAmbiguousKeys(inVersionAt versionIndex: Int) -> Bool {
        !ambiguousKeysByVersion.isEmpty && !ambiguousKeysByVersion[versionIndex].isEmpty
    }

    /// Why the version at `versionIndex` could have the member called `key` in
    /// the one at `neighbourIndex` and not show it: it has one that may be this
    /// or another. `nil` when it has none.
    func concealment(of key: ABIKey, ofVersionAt neighbourIndex: Int, inVersionAt versionIndex: Int) -> ConcealmentReason? {
        guard hasAmbiguousKeys(inVersionAt: versionIndex) else { return nil }
        let unrecordedFacts = unrecordedFactsByVersion[versionIndex].union(unrecordedFactsByVersion[neighbourIndex])
        let comparableKey = key.without(unrecordedFacts)
        guard ambiguousKeysByVersion[versionIndex].contains(where: { $0.without(unrecordedFacts) == comparableKey }) else { return nil }
        return .unrecorded(unrecordedFactsByVersion[versionIndex])
    }
}

/// Names without some facts, each worked out once.
private struct ComparableKeys {
    private var keysByFacts: [ABIUnrecordedFacts: [ABIKey: ABIKey]] = [:]

    mutating func key(_ key: ABIKey, without facts: ABIUnrecordedFacts) -> ABIKey {
        // Most names spell none.
        guard key.maySpell(facts) else { return key }
        if let comparableKey = keysByFacts[facts]?[key] { return comparableKey }
        let comparableKey = key.without(facts)
        keysByFacts[facts, default: [:]][key] = comparableKey
        return comparableKey
    }
}
