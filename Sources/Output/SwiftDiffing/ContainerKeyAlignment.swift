@_spi(Internals) import Demangling
import Foundation

/// Gives the containers of versions that do not record `where` clauses the
/// keys the same declarations have in the other versions (evolution proposal
/// `legacy-swift-metadata`).
///
/// A `where` clause is part of two keys: an extension container's own, and
/// that of a type declared in a constrained extension. Without the clause the
/// declaration would read as removed and added again in the first version that
/// records it. Two containers are taken for one when their keys differ in
/// nothing but the clause and neither version has another such container; what
/// is left is for ``ContainerVisibility`` to conceal.
///
/// Empty, and without cost, for versions that all record their clauses.
package struct ContainerKeyAlignment: Sendable {
    /// Per version, the keys to replace. Empty when every version records its
    /// `where` clauses.
    private let replacements: [[ABIKey: ABIKey]]
    /// Per version, its keys without their clauses.
    private let keysWithoutClausesByVersion: [Set<String>]
    /// Every key the versions have, without its clauses.
    private let keysWithoutClauses: [ABIKey: String]

    /// Whether some version does not record its `where` clauses.
    var isNeeded: Bool {
        !replacements.isEmpty
    }

    /// `versions` are the snapshots of each version's images, oldest first.
    package init(of versions: [[ABISnapshot]]) {
        let recordsClauses = versions.map { images in
            !images.contains { $0.unrecordedFacts.contains(.genericRequirements) }
        }
        guard recordsClauses.contains(false) else {
            replacements = []
            keysWithoutClausesByVersion = []
            keysWithoutClauses = [:]
            return
        }

        var clauselessKeys: [ABIKey: String] = [:]
        // Per version, the keys that are the same without their clauses.
        let keysByVersion = versions.map { images -> [String: Set<ABIKey>] in
            var keys: [String: Set<ABIKey>] = [:]
            for container in images.flatMap(\.containersWithClauses) {
                let keyWithoutClauses = clauselessKeys[container.key] ?? container.key.withoutClauses(ofContainerOf: container.kind)
                clauselessKeys[container.key] = keyWithoutClauses
                keys[keyWithoutClauses, default: []].insert(container.key)
            }
            return keys
        }

        replacements = keysByVersion.enumerated().map { versionIndex, keys in
            guard !recordsClauses[versionIndex] else { return [:] }
            var replacements: [ABIKey: ABIKey] = [:]
            for (keyWithoutClauses, candidates) in keys {
                guard candidates.count == 1, let key = candidates.first else { continue }
                // The closest version that records the clause knows it best.
                // Where none has the container, its last version names it.
                let laterVersions = Array(versions.indices[(versionIndex + 1)...])
                let earlierVersions = Array(versions.indices[..<versionIndex].reversed())
                let referenceVersion = (laterVersions + earlierVersions).first { recordsClauses[$0] && keysByVersion[$0][keyWithoutClauses] != nil }
                    ?? laterVersions.last { keysByVersion[$0][keyWithoutClauses] != nil }
                guard let referenceVersion, let references = keysByVersion[referenceVersion][keyWithoutClauses],
                      references.count == 1, let referenceKey = references.first, referenceKey != key
                else { continue }
                replacements[key] = referenceKey
            }
            return replacements
        }
        keysWithoutClausesByVersion = keysByVersion.map { Set($0.keys) }
        keysWithoutClauses = clauselessKeys
    }

    /// The key to match the container called `key` in the version at
    /// `versionIndex` by.
    package func key(for key: ABIKey, inVersionAt versionIndex: Int) -> ABIKey {
        guard isNeeded else { return key }
        return replacements[versionIndex][key] ?? key
    }

    /// `snapshot`, one of the images of the version at `versionIndex`, with
    /// its keys replaced.
    func aligned(_ snapshot: ABISnapshot, inVersionAt versionIndex: Int) -> ABISnapshot {
        guard isNeeded, !replacements[versionIndex].isEmpty else { return snapshot }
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

    /// Whether the version at `versionIndex` has a container whose key differs
    /// from `key` in a `where` clause alone.
    func hasContainer(likeKey key: ABIKey, inVersionAt versionIndex: Int) -> Bool {
        guard isNeeded, let keyWithoutClauses = keysWithoutClauses[key] else { return false }
        return keysWithoutClausesByVersion[versionIndex].contains(keyWithoutClauses)
    }
}

extension ABISnapshot {
    /// Every container with a key a `where` clause can be part of.
    fileprivate var containersWithClauses: [ContainerSnapshot] {
        types + typeExtensions + protocolExtensions + typeAliasExtensions + conformanceExtensions
    }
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

    /// A type's name without the clauses of the extensions it is declared in.
    private var nameWithoutClauses: String {
        // Only an extension's context can bring a clause into a type's name,
        // and its mangling has the letter for it.
        guard case .mangled(let mangledName) = self, mangledName.contains("E"), let nominalTypeNode else { return sortKey }
        return ABIKey.make(for: ExtensionClauseRemover().rewrite(nominalTypeNode)).sortKey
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
        isRetroactive = text[retroactiveRange.upperBound...] == "1"
    }

    /// The key of the extended type.
    var target: ABIKey {
        targetSortKey.hasPrefix("0:") ? .mangled(String(targetSortKey.dropFirst(2))) : .printed(String(targetSortKey.dropFirst(2)))
    }
}
