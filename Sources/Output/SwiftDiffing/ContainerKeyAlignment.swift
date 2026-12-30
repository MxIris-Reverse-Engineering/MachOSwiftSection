@_spi(Internals) import Demangling
import Foundation

/// Gives the containers of versions that do not record every `where` clause
/// the keys the same declarations have in the other versions (evolution
/// proposal `legacy-swift-metadata`).
///
/// A `where` clause is part of two keys: an extension container's own, and
/// that of a type declared in a constrained extension. With the clause or some
/// of its constraints missing, the declaration would read as removed and added
/// again in the first version that records them.
///
/// The keys of two versions are compared among those that differ in nothing
/// but the clause:
///
/// - A key both have is one container, and has nothing to do with the others.
/// - A container of a version without all clauses may be one of the other
///   version if its constraints are among that one's. It cannot be one that
///   lacks a constraint it has: that one is another declaration, or the clause
///   was changed.
/// - Where each may be the other and nothing else, they are taken for one, and
///   the container gets the key with more constraints. Where it is not clear
///   which is which, ``ContainerVisibility`` conceals them
///   (``hasContainer(thatMayBe:ofVersionAt:inVersionAt:)``).
///
/// Empty, and without cost, for versions that all record their clauses.
package struct ContainerKeyAlignment: Sendable {
    private struct Version: Sendable {
        let recordsClauses: Bool
        /// The keys its containers have, by the key without its clauses.
        let keys: [String: [ABIKey]]
        /// The keys to replace.
        var replacements: [ABIKey: ABIKey] = [:]
        /// The keys that were replaced, by what replaced them.
        var replacedKeys: [ABIKey: ABIKey] = [:]
        /// ``keys`` once those are replaced.
        var alignedKeys: [String: Set<ABIKey>] = [:]
    }

    /// Empty when every version records its `where` clauses.
    private var versions: [Version] = []
    /// Every key the versions have, without its clauses.
    private var keysWithoutClauses: [ABIKey: String] = [:]
    /// The constraints in every key there is another one for that differs in
    /// nothing else.
    private var constraints: [ABIKey: Set<ClauseConstraint>] = [:]

    /// Whether some version does not record its `where` clauses.
    var isNeeded: Bool {
        !versions.isEmpty
    }

    /// `versions` are the snapshots of each version's images, oldest first.
    package init(of versions: [[ABISnapshot]]) {
        let recordsClauses = versions.map { images in
            !images.contains { $0.unrecordedFacts.contains(.genericRequirements) }
        }
        guard recordsClauses.contains(false) else { return }

        // What differs in its clauses alone, over all versions.
        var alternatives: [String: Set<ABIKey>] = [:]
        for (images, recordsClauses) in zip(versions, recordsClauses) {
            var keys: [String: Set<ABIKey>] = [:]
            for container in images.flatMap(\.containersWithClauses) {
                let keyWithoutClauses = keysWithoutClauses[container.key] ?? container.key.withoutClauses(ofContainerOf: container.kind)
                keysWithoutClauses[container.key] = keyWithoutClauses
                keys[keyWithoutClauses, default: []].insert(container.key)
                alternatives[keyWithoutClauses, default: []].insert(container.key)
            }
            self.versions.append(Version(recordsClauses: recordsClauses, keys: keys.mapValues { $0.sorted { $0.sortKey < $1.sortKey } }))
        }
        alternatives = alternatives.filter { $0.value.count > 1 }
        for key in alternatives.values.joined() {
            constraints[key] = key.clauseConstraints
        }

        // Every replacement is found by the keys as they are recorded, so that
        // the order of the versions here makes no difference.
        var replacementsByVersion = [[ABIKey: ABIKey]](repeating: [:], count: versions.count)
        for (versionIndex, version) in self.versions.enumerated() where !version.recordsClauses {
            for keyWithoutClauses in version.keys.keys where alternatives[keyWithoutClauses] != nil {
                replacementsByVersion[versionIndex].merge(replacements(forKeysLike: keyWithoutClauses, inVersionAt: versionIndex)) { first, _ in first }
            }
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

    /// The keys to replace among those that are `keyWithoutClauses` without
    /// their clauses, for a version that does not record all of these.
    private func replacements(forKeysLike keyWithoutClauses: String, inVersionAt versionIndex: Int) -> [ABIKey: ABIKey] {
        var replacements: [ABIKey: ABIKey] = [:]
        // Two containers of the version are not one in another.
        var takenKeys: Set<ABIKey> = []
        var remainingKeys = versions[versionIndex].keys[keyWithoutClauses] ?? []

        // The closest version that records the clause knows it best, a later
        // one before an earlier.
        let closestIndices = Array(versions.indices[(versionIndex + 1)...]) + Array(versions.indices[..<versionIndex].reversed())
        for referenceIndex in closestIndices where versions[referenceIndex].recordsClauses {
            let matches = counterparts(ofKeysLike: keyWithoutClauses, inVersionAt: versionIndex, amongVersionAt: referenceIndex)
            for key in remainingKeys {
                guard case .one(let counterpart)? = matches[key], takenKeys.insert(counterpart).inserted else { continue }
                replacements[key] = counterpart
            }
            remainingKeys.removeAll { matches[$0] != nil }
        }

        // Where none has the container, the one that has the most of the
        // clause names it, the last of several.
        var fullestKeys: [ABIKey: (key: ABIKey, constraintCount: Int)] = [:]
        for referenceIndex in versions.indices.reversed() where referenceIndex != versionIndex && !versions[referenceIndex].recordsClauses {
            let matches = counterparts(ofKeysLike: keyWithoutClauses, inVersionAt: versionIndex, amongVersionAt: referenceIndex)
            for key in remainingKeys {
                guard case .one(let counterpart)? = matches[key] else { continue }
                let constraintCount = constraints[counterpart]?.count ?? 0
                let ownConstraintCount = constraints[key]?.count ?? 0
                // Either may be the one to be replaced, but not both.
                guard constraintCount > ownConstraintCount || constraintCount == ownConstraintCount && referenceIndex > versionIndex,
                      constraintCount > fullestKeys[key]?.constraintCount ?? -1
                else { continue }
                fullestKeys[key] = (counterpart, constraintCount)
            }
        }
        for key in remainingKeys {
            guard let fullestKey = fullestKeys[key]?.key, takenKeys.insert(fullestKey).inserted else { continue }
            replacements[key] = fullestKey
        }
        return replacements
    }

    /// The counterparts of the version's keys that have any.
    private func counterparts(ofKeysLike keyWithoutClauses: String, inVersionAt versionIndex: Int, amongVersionAt referenceIndex: Int) -> [ABIKey: Counterpart] {
        let keys = versions[versionIndex].keys[keyWithoutClauses] ?? []
        let referenceKeys = versions[referenceIndex].keys[keyWithoutClauses] ?? []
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

    /// Whether two keys that differ in their clauses alone may be those of one
    /// container: a version may lack constraints of the declaration, and never
    /// has one the declaration does not.
    private func mayBeOne(_ key: ABIKey, ofVersionAt versionIndex: Int, _ otherKey: ABIKey, ofVersionAt otherVersionIndex: Int) -> Bool {
        let keyConstraints = constraints[key] ?? []
        let otherKeyConstraints = constraints[otherKey] ?? []
        return !versions[versionIndex].recordsClauses && keyConstraints.isSubset(of: otherKeyConstraints)
            || !versions[otherVersionIndex].recordsClauses && otherKeyConstraints.isSubset(of: keyConstraints)
    }

    // MARK: - Asking

    /// The key to match the container called `key` in the version at
    /// `versionIndex` by.
    package func key(for key: ABIKey, inVersionAt versionIndex: Int) -> ABIKey {
        guard isNeeded else { return key }
        return versions[versionIndex].replacements[key] ?? key
    }

    /// `snapshot`, one of the images of the version at `versionIndex`, with
    /// its keys replaced.
    func aligned(_ snapshot: ABISnapshot, inVersionAt versionIndex: Int) -> ABISnapshot {
        guard isNeeded, !versions[versionIndex].replacements.isEmpty else { return snapshot }
        func withAlignedKeys(_ containers: [ContainerSnapshot]) -> [ContainerSnapshot] {
            containers.map { container in
                var container = container
                container.key = key(for: container.key, inVersionAt: versionIndex)
                return container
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
        guard isNeeded, let keyWithoutClauses = keysWithoutClauses[key], let candidates = versions[versionIndex].keys[keyWithoutClauses] else { return false }
        let recordedKey = versions[neighbourIndex].replacedKeys[key] ?? key
        let neighbourKeys = versions[neighbourIndex].alignedKeys[keyWithoutClauses] ?? []
        return candidates.contains { candidate in
            !neighbourKeys.contains(self.key(for: candidate, inVersionAt: versionIndex))
                && mayBeOne(recordedKey, ofVersionAt: neighbourIndex, candidate, ofVersionAt: versionIndex)
        }
    }
}

extension ABISnapshot {
    /// Every container with a key a `where` clause can be part of.
    fileprivate var containersWithClauses: [ContainerSnapshot] {
        types + typeExtensions + protocolExtensions + typeAliasExtensions + conformanceExtensions
    }
}

// MARK: - Clauses in keys

/// One constraint of a `where` clause that is part of a key.
private struct ClauseConstraint: Hashable, Sendable {
    /// Which of the key's clauses has it. Keys that differ in their clauses
    /// alone have the same number of places for one.
    let clauseIndex: Int
    let requirement: Node
}

extension ABIKey {
    /// The key as text without the `where` clauses in it, the same for two
    /// containers of one axis that differ in nothing else.
    fileprivate func withoutClauses(ofContainerOf kind: ContainerKind) -> String {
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
                isRetroactive: components.isRetroactive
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
        Self.key(withSortKey: targetSortKey)
    }

    /// The key of the extension's `where` clause.
    var whereClause: ABIKey? {
        whereSortKey.map(Self.key(withSortKey:))
    }

    /// The key ``ABIKey/sortKey`` is `sortKey` of.
    private static func key(withSortKey sortKey: String) -> ABIKey {
        sortKey.hasPrefix("0:") ? .mangled(String(sortKey.dropFirst(2))) : .printed(String(sortKey.dropFirst(2)))
    }
}
