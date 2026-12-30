@_spi(Internals) import Demangling
import Foundation

/// Gives the containers of versions that do not record everything the keys are
/// made of the keys the same declarations have in the other versions (evolution
/// proposal `legacy-swift-metadata`).
///
/// - A `where` clause is part of two keys: an extension container's own, and
///   that of a type declared in a constrained extension.
/// - Whether a conformance is retroactive is part of its key.
///
/// With the clause, some of its constraints or that mark missing, the
/// declaration would read as removed and added again in the first version that
/// records them.
///
/// The keys of two versions are compared among those that differ in nothing
/// else:
///
/// - A key both have is one container, and has nothing to do with the others.
/// - A container of a version without all clauses may be one of the other
///   version if its constraints are among that one's. It cannot be one that
///   lacks a constraint it has: that one is another declaration, or the clause
///   was changed.
/// - A retroactive conformance and one that is not may be one unless both
///   versions tell which are retroactive. The rest of the key decides.
/// - Where each may be the other and nothing else, they are taken for one, and
///   the container gets the key of the version that records more. Where it is
///   not clear which is which, ``ContainerVisibility`` conceals them
///   (``hasContainer(thatMayBe:ofVersionAt:inVersionAt:)``).
///
/// Whether a closure may escape is a part of names too
/// (``ABIUnrecordedFacts/escapingClosures``), and is not looked at here. Only
/// two keys of a container could spell it: a clause that asks a parameter to be
/// a function taking a closure, and a type local to a function that takes one.
/// No symbol of macOS 10.12.6, 10.13.6 or 10.14.3 is of either.
///
/// Empty, and without cost, for versions that all record both.
package struct ContainerKeyAlignment: Sendable {
    /// The facts a key is made of that a version can lack.
    private static let factsInKeys: ABIUnrecordedFacts = [.genericRequirements, .retroactiveConformances]

    private struct Version: Sendable {
        /// Which of ``factsInKeys`` it lacks.
        let unrecordedFacts: ABIUnrecordedFacts
        /// The keys its containers have, by what is left of the key without
        /// those facts.
        let keys: [String: [ABIKey]]
        /// The keys to replace.
        var replacements: [ABIKey: ABIKey] = [:]
        /// The keys that were replaced, by what replaced them.
        var replacedKeys: [ABIKey: ABIKey] = [:]
        /// ``keys`` once those are replaced.
        var alignedKeys: [String: Set<ABIKey>] = [:]
    }

    /// The container of another version that names one: its key there, which
    /// can be the same.
    private struct Replacement {
        let key: ABIKey
        let versionIndex: Int
    }

    /// Empty when every version records all of ``factsInKeys``.
    private var versions: [Version] = []
    /// What is left of every key the versions have without ``factsInKeys``.
    private var remainders: [ABIKey: String] = [:]
    /// The facts in every key there is another one for that differs in nothing
    /// else.
    private var keyFacts: [ABIKey: KeyFacts] = [:]
    /// The names of the containers with those keys.
    private var names: [ABIKey: String] = [:]

    /// Whether some version does not record all that the keys are made of.
    var isNeeded: Bool {
        !versions.isEmpty
    }

    /// `versions` are the snapshots of each version's images, oldest first.
    package init(of versions: [[ABISnapshot]]) {
        let unrecordedFactsByVersion = versions.map { images in
            images.reduce(into: ABIUnrecordedFacts()) { $0.formUnion($1.unrecordedFacts) }.intersection(Self.factsInKeys)
        }
        guard !unrecordedFactsByVersion.allSatisfy(\.isEmpty) else { return }

        // What differs in these facts alone, over all versions.
        var alternatives: [String: Set<ABIKey>] = [:]
        var namesOfAll: [ABIKey: String] = [:]
        for (images, unrecordedFacts) in zip(versions, unrecordedFactsByVersion) {
            var keys: [String: Set<ABIKey>] = [:]
            for container in images.flatMap(\.containersWithFactsInKeys) {
                let remainder = remainders[container.key] ?? container.key.remainder(ofContainerOf: container.kind)
                remainders[container.key] = remainder
                namesOfAll[container.key] = container.name
                keys[remainder, default: []].insert(container.key)
                alternatives[remainder, default: []].insert(container.key)
            }
            self.versions.append(Version(unrecordedFacts: unrecordedFacts, keys: keys.mapValues { $0.sorted { $0.sortKey < $1.sortKey } }))
        }
        alternatives = alternatives.filter { $0.value.count > 1 }
        for key in alternatives.values.joined() {
            keyFacts[key] = KeyFacts(of: key)
            names[key] = namesOfAll[key]
        }

        // Every replacement is found by the keys as they are recorded, so that
        // the order of the versions here makes no difference.
        var foundReplacementsByVersion = [[ABIKey: Replacement]](repeating: [:], count: versions.count)
        for (versionIndex, version) in self.versions.enumerated() where !version.unrecordedFacts.isEmpty {
            for remainder in version.keys.keys where alternatives[remainder] != nil {
                foundReplacementsByVersion[versionIndex].merge(replacements(forKeysLike: remainder, inVersionAt: versionIndex)) { first, _ in first }
            }
        }
        // The version a key was found in can lack a fact as well, and get the
        // key from a third.
        let replacementsByVersion = foundReplacementsByVersion.map { foundReplacements in
            foundReplacements.mapValues { foundReplacement -> ABIKey in
                var replacement = foundReplacement
                for _ in versions.indices {
                    guard let nextReplacement = foundReplacementsByVersion[replacement.versionIndex][replacement.key] else { break }
                    replacement = nextReplacement
                }
                return replacement.key
            }.filter { $0.key != $0.value }
        }
        for (versionIndex, replacements) in replacementsByVersion.enumerated() {
            self.versions[versionIndex].replacements = replacements
            self.versions[versionIndex].replacedKeys = Dictionary(replacements.map { ($0.value, $0.key) }, uniquingKeysWith: { first, _ in first })
            self.versions[versionIndex].alignedKeys = self.versions[versionIndex].keys.mapValues { keys in Set(keys.map { replacements[$0] ?? $0 }) }
        }
    }

    // MARK: - Matching

    /// What a version has for a container of another.
    private enum Counterpart {
        /// One with the same key.
        case same
        /// One that may be it, and nothing else on either side.
        case one(ABIKey)
        /// Several that may be, or one that may be several.
        case several
    }

    /// The keys to replace among those with this `remainder`, for a version
    /// that does not record all of ``factsInKeys``.
    private func replacements(forKeysLike remainder: String, inVersionAt versionIndex: Int) -> [ABIKey: Replacement] {
        var replacements: [ABIKey: Replacement] = [:]
        // Two containers of the version are not one in another.
        var takenKeys: Set<ABIKey> = []
        var remainingKeys = versions[versionIndex].keys[remainder] ?? []
        let unrecordedFacts = versions[versionIndex].unrecordedFacts

        // The closest version that records more knows it best, a later one
        // before an earlier.
        let closestIndices = Array(versions.indices[(versionIndex + 1)...]) + Array(versions.indices[..<versionIndex].reversed())
        for referenceIndex in closestIndices where versions[referenceIndex].unrecordedFacts.isStrictSubset(of: unrecordedFacts) {
            let matches = counterparts(ofKeysLike: remainder, inVersionAt: versionIndex, amongVersionAt: referenceIndex)
            for key in remainingKeys {
                let counterpart: ABIKey
                switch matches[key] {
                // That version can have to take the key from a third itself.
                case .same?: counterpart = key
                case .one(let candidate)?: counterpart = candidate
                case .several?, nil: continue
                }
                guard takenKeys.insert(counterpart).inserted else { continue }
                replacements[key] = Replacement(key: counterpart, versionIndex: referenceIndex)
            }
            remainingKeys.removeAll { matches[$0] != nil }
        }

        // Where none has the container, of those that record no more the one
        // that has the most of the clause names it, the last of several.
        var fullestReplacements: [ABIKey: (replacement: Replacement, constraintCount: Int)] = [:]
        for referenceIndex in versions.indices.reversed() where referenceIndex != versionIndex && !versions[referenceIndex].unrecordedFacts.isEmpty {
            let referenceFacts = versions[referenceIndex].unrecordedFacts
            // One that records less gets its keys from this version, if at all.
            guard !referenceFacts.isStrictSuperset(of: unrecordedFacts) else { continue }
            let matches = counterparts(ofKeysLike: remainder, inVersionAt: versionIndex, amongVersionAt: referenceIndex)
            for key in remainingKeys {
                guard case .one(let counterpart)? = matches[key] else { continue }
                let constraintCount = keyFacts[counterpart]?.constraints.count ?? 0
                let ownConstraintCount = keyFacts[key]?.constraints.count ?? 0
                // Either may be the one to be replaced, but not both.
                guard constraintCount > ownConstraintCount || constraintCount == ownConstraintCount && referenceIndex > versionIndex,
                      constraintCount > fullestReplacements[key]?.constraintCount ?? -1
                else { continue }
                fullestReplacements[key] = (Replacement(key: counterpart, versionIndex: referenceIndex), constraintCount)
            }
        }
        for key in remainingKeys {
            guard let replacement = fullestReplacements[key]?.replacement, takenKeys.insert(replacement.key).inserted else { continue }
            replacements[key] = replacement
        }
        return replacements
    }

    /// The counterparts of the version's keys that have any.
    private func counterparts(ofKeysLike remainder: String, inVersionAt versionIndex: Int, amongVersionAt referenceIndex: Int) -> [ABIKey: Counterpart] {
        let keys = versions[versionIndex].keys[remainder] ?? []
        let referenceKeys = versions[referenceIndex].keys[remainder] ?? []
        let commonKeys = Set(keys).intersection(referenceKeys)
        let unmatchedKeys = keys.filter { !commonKeys.contains($0) }
        let unmatchedReferenceKeys = referenceKeys.filter { !commonKeys.contains($0) }

        var counterparts: [ABIKey: Counterpart] = [:]
        for key in commonKeys {
            counterparts[key] = .same
        }
        for key in unmatchedKeys {
            let candidates = unmatchedReferenceKeys.filter { mayBeOne(key, ofVersionAt: versionIndex, $0, ofVersionAt: referenceIndex) }
            guard let candidate = candidates.first else { continue }
            let rivals = unmatchedKeys.filter { mayBeOne($0, ofVersionAt: versionIndex, candidate, ofVersionAt: referenceIndex) }
            counterparts[key] = candidates.count == 1 && rivals.count == 1 ? .one(candidate) : .several
        }
        return counterparts
    }

    /// Whether two keys with the same remainder may be those of one container.
    /// A version may lack constraints of the declaration, and never has one
    /// the declaration does not.
    private func mayBeOne(_ key: ABIKey, ofVersionAt versionIndex: Int, _ otherKey: ABIKey, ofVersionAt otherVersionIndex: Int) -> Bool {
        guard let facts = keyFacts[key], let otherFacts = keyFacts[otherKey] else { return false }
        let unrecordedFacts = versions[versionIndex].unrecordedFacts
        let otherUnrecordedFacts = versions[otherVersionIndex].unrecordedFacts
        if unrecordedFacts.union(otherUnrecordedFacts).contains(.retroactiveConformances) {
            if facts.keyWithoutRetroactiveConformances == otherFacts.keyWithoutRetroactiveConformances { return true }
        } else if facts.isRetroactive != otherFacts.isRetroactive {
            return false
        }
        return unrecordedFacts.contains(.genericRequirements) && facts.constraints.isSubset(of: otherFacts.constraints)
            || otherUnrecordedFacts.contains(.genericRequirements) && otherFacts.constraints.isSubset(of: facts.constraints)
    }

    // MARK: - Asking

    /// The key to match the container called `key` in the version at
    /// `versionIndex` by.
    package func key(for key: ABIKey, inVersionAt versionIndex: Int) -> ABIKey {
        guard isNeeded else { return key }
        return versions[versionIndex].replacements[key] ?? key
    }

    /// `snapshot`, one of the images of the version at `versionIndex`, with
    /// its keys replaced, and its names with them.
    func aligned(_ snapshot: ABISnapshot, inVersionAt versionIndex: Int) -> ABISnapshot {
        guard isNeeded, !versions[versionIndex].replacements.isEmpty else { return snapshot }
        func withAlignedKeys(_ containers: [ContainerSnapshot]) -> [ContainerSnapshot] {
            containers.map { container in
                let alignedKey = key(for: container.key, inVersionAt: versionIndex)
                guard alignedKey != container.key else { return container }
                var alignedContainer = container
                alignedContainer.key = alignedKey
                alignedContainer.name = names[alignedKey] ?? container.name
                return alignedContainer
            }
        }
        var alignedSnapshot = snapshot
        alignedSnapshot.types = withAlignedKeys(snapshot.types)
        alignedSnapshot.typeExtensions = withAlignedKeys(snapshot.typeExtensions)
        alignedSnapshot.protocolExtensions = withAlignedKeys(snapshot.protocolExtensions)
        alignedSnapshot.typeAliasExtensions = withAlignedKeys(snapshot.typeAliasExtensions)
        alignedSnapshot.conformanceExtensions = withAlignedKeys(snapshot.conformanceExtensions)
        return alignedSnapshot
    }

    /// Whether the version at `versionIndex` has a container that may be the
    /// one matched by `key` in the version at `neighbourIndex`. One that both
    /// have, by the keys they are matched by, is itself and no other.
    func hasContainer(thatMayBe key: ABIKey, ofVersionAt neighbourIndex: Int, inVersionAt versionIndex: Int) -> Bool {
        guard isNeeded, let remainder = remainders[key], let candidates = versions[versionIndex].keys[remainder] else { return false }
        let recordedKey = versions[neighbourIndex].replacedKeys[key] ?? key
        let neighbourKeys = versions[neighbourIndex].alignedKeys[remainder] ?? []
        return candidates.contains { candidate in
            !neighbourKeys.contains(self.key(for: candidate, inVersionAt: versionIndex))
                && mayBeOne(recordedKey, ofVersionAt: neighbourIndex, candidate, ofVersionAt: versionIndex)
        }
    }
}

extension ABISnapshot {
    /// Every container with a key a `where` clause or the mark of a
    /// retroactive conformance can be part of.
    fileprivate var containersWithFactsInKeys: [ContainerSnapshot] {
        types + typeExtensions + protocolExtensions + typeAliasExtensions + conformanceExtensions
    }
}

// MARK: - Facts in keys

/// What a key says that not every version records.
private struct KeyFacts: Sendable {
    /// The constraints of the `where` clauses in it.
    let constraints: Set<ClauseConstraint>
    let isRetroactive: Bool
    /// The key as that of a conformance that is not retroactive, among types
    /// that spell none that are.
    let keyWithoutRetroactiveConformances: ABIKey

    init(of key: ABIKey) {
        let components = ExtensionContainerKeyComponents(key)
        isRetroactive = components?.isRetroactive ?? false
        if let components {
            keyWithoutRetroactiveConformances = ABIDiffer.extensionContainerKey(
                kindToken: components.kindToken,
                targetSortKey: components.target.without(.retroactiveConformances).sortKey,
                protocolSortKey: components.protocolSortKey,
                whereSortKey: components.whereClause?.without(.retroactiveConformances).sortKey,
                isRetroactive: false
            )
        } else {
            keyWithoutRetroactiveConformances = key.without(.retroactiveConformances)
        }
        constraints = keyWithoutRetroactiveConformances.clauseConstraints
    }
}

/// One constraint of a `where` clause that is part of a key.
private struct ClauseConstraint: Hashable, Sendable {
    /// Which of the key's clauses has it. Keys that differ in their clauses
    /// alone have the same number of places for one.
    let clauseIndex: Int
    let requirement: Node
}

extension ABIKey {
    /// The key as text without the `where` clauses in it and the mark of a
    /// retroactive conformance, the same for two containers of one axis that
    /// differ in nothing else.
    fileprivate func remainder(ofContainerOf kind: ContainerKind) -> String {
        switch kind {
        case .type, .protocol:
            return "\(kind)|" + nameWithoutClauses
        case .typeExtension, .protocolExtension, .typeAliasExtension, .conformanceExtension:
            guard let components = ExtensionContainerKeyComponents(self) else { return "\(kind)|" + sortKey }
            return "\(kind)|" + ABIDiffer.extensionContainerKey(
                kindToken: components.kindToken,
                targetSortKey: components.target.nameWithoutClauses,
                protocolSortKey: components.protocolSortKey,
                whereSortKey: nil,
                isRetroactive: false
            ).sortKey
        }
    }

    /// Every constraint of the `where` clauses in the key.
    fileprivate var clauseConstraints: Set<ClauseConstraint> {
        let clauses: [[Node]] = if let components = ExtensionContainerKeyComponents(self) {
            [components.whereClause?.constraintsOfClause ?? []] + components.target.constraintsInTypeName
        } else {
            constraintsInTypeName
        }
        var clauseConstraints: Set<ClauseConstraint> = []
        for (clauseIndex, requirements) in clauses.enumerated() {
            clauseConstraints.formUnion(requirements.map { ClauseConstraint(clauseIndex: clauseIndex, requirement: $0) })
        }
        return clauseConstraints
    }

    /// The constraints of the clause this is the key of. One that is no
    /// mangling is a single constraint as a whole.
    private var constraintsOfClause: [Node] {
        guard case .mangled(let mangledSignature) = self,
              let signatureNode = try? demangleAsNodeTransient(mangledSignature, isType: true), signatureNode.kind == .dependentGenericSignature
        else { return [.createTransient(kind: .identifier, text: sortKey)] }
        return signatureNode.constraintsOfSignature
    }

    /// The constraints of each extension a type is declared in, for the key of
    /// a type; none for one without a clause.
    private var constraintsInTypeName: [[Node]] {
        guard let nominalTypeNode = nominalTypeNodeInExtension else { return [] }
        var constraints: [[Node]] = []
        var pendingNodes = [nominalTypeNode]
        while let node = pendingNodes.popLast() {
            guard node.kind == .extension else {
                pendingNodes.append(contentsOf: node.children)
                continue
            }
            constraints.append(node.children.at(2)?.constraintsOfSignature ?? [])
            // Types in the clause have none of the places: without the clause
            // they are not there.
            pendingNodes.append(contentsOf: node.children.prefix(2))
        }
        return constraints
    }

    /// A type's name without the clauses of the extensions it is declared in.
    private var nameWithoutClauses: String {
        guard let nominalTypeNode = nominalTypeNodeInExtension else { return sortKey }
        return ABIKey.make(for: ExtensionClauseRemover().rewrite(nominalTypeNode)).sortKey
    }

    /// The type this is the key of, when it may be declared in an extension:
    /// only an extension's context can bring a clause into a type's name, and
    /// its mangling has the letter for it.
    private var nominalTypeNodeInExtension: Node? {
        guard case .mangled(let mangledName) = self, mangledName.contains("E") else { return nil }
        return nominalTypeNode
    }
}

extension Node {
    /// The constraints among the children of a generic signature, which has
    /// the numbers of parameters beside them.
    fileprivate var constraintsOfSignature: [Node] {
        let constraintKinds: [Node.Kind] = .requirementKinds
        return Array(children).filter { constraintKinds.contains($0.kind) }
    }
}

/// Takes the generic signature off every extension context.
private final class ExtensionClauseRemover: Node.Rewriter {
    override func visit(_ node: Node) -> Node {
        guard node.kind == .extension, node.children.count == 3 else { return node }
        return .createTransient(kind: .extension, children: Array(node.children.prefix(2)))
    }
}

extension ABIKey {
    /// The key of the type or protocol an extension container extends, when
    /// this is the key of one; `nil` for that of any other container and of a
    /// member.
    package var extendedTypeKey: ABIKey? {
        ExtensionContainerKeyComponents(self)?.target
    }
}

/// The parts of an extension container's key, as
/// ``ABIDiffer/extensionContainerKey(kindToken:targetSortKey:protocolSortKey:whereSortKey:isRetroactive:)``
/// puts them together.
struct ExtensionContainerKeyComponents {
    let kindToken: String
    let targetSortKey: String
    let protocolSortKey: String?
    let whereSortKey: String?
    let isRetroactive: Bool

    /// `nil` for the key of anything but an extension container.
    init?(_ key: ABIKey) {
        guard case .printed(let text) = key, text.hasPrefix("extbucket:"),
              let kindEnd = text.firstIndex(of: "|"),
              let protocolRange = text.range(of: "|proto:", range: kindEnd ..< text.endIndex),
              let whereRange = text.range(of: "|where:", range: protocolRange.upperBound ..< text.endIndex),
              let retroactiveRange = text.range(of: "|retro:", options: .backwards, range: whereRange.upperBound ..< text.endIndex)
        else { return nil }
        kindToken = String(text[..<kindEnd].dropFirst("extbucket:".count))
        targetSortKey = String(text[text.index(after: kindEnd) ..< protocolRange.lowerBound])
        let protocolText = String(text[protocolRange.upperBound ..< whereRange.lowerBound])
        protocolSortKey = protocolText == "-" ? nil : protocolText
        let whereText = String(text[whereRange.upperBound ..< retroactiveRange.lowerBound])
        whereSortKey = whereText == "-" ? nil : whereText
        isRetroactive = text[retroactiveRange.upperBound...] == "1"
    }

    /// The key of the extended type.
    var target: ABIKey {
        ABIKey(sortKey: targetSortKey)
    }

    /// The key of the extension's `where` clause.
    var whereClause: ABIKey? {
        whereSortKey.map { ABIKey(sortKey: $0) }
    }
}
