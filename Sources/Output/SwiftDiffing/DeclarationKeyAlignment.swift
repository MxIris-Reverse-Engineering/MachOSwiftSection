/// How a comparison matches the declarations of versions of which some do not
/// record everything (``ABIUnrecordedFacts``), for whoever walks the versions'
/// models instead of their snapshots: the interfaces that show a comparison
/// have to pair the same declarations as the comparison does (evolution
/// proposal `legacy-swift-metadata`).
package struct DeclarationKeyAlignment: Sendable {
    private let containers: ContainerKeyAlignment
    private let unrecordedFactsByVersion: [ABIUnrecordedFacts]

    /// `versions` are the snapshots of each version's images, oldest first.
    /// `nil` when they record everything: then every declaration goes by its
    /// own key.
    package init?(of versions: [[ABISnapshot]]) {
        let unrecordedFactsByVersion = versions.map { images in
            images.reduce(into: ABIUnrecordedFacts()) { $0.formUnion($1.unrecordedFacts) }
        }
        guard !unrecordedFactsByVersion.allSatisfy(\.isEmpty) else { return nil }
        self.unrecordedFactsByVersion = unrecordedFactsByVersion
        containers = ContainerKeyAlignment(of: versions)
    }

    /// What the images of the version at `versionIndex` do not record, all
    /// together.
    package func unrecordedFacts(ofVersionAt versionIndex: Int) -> ABIUnrecordedFacts {
        unrecordedFactsByVersion[versionIndex]
    }

    /// The key to match the container called `key` in the version at
    /// `versionIndex` by.
    package func containerKey(for key: ABIKey, inVersionAt versionIndex: Int) -> ABIKey {
        containers.key(for: key, inVersionAt: versionIndex)
    }

    /// The keys to match the members of one container by, or some of them, or
    /// the globals: `perVersionMembers` has those of each version.
    package func ofMembers<Member>(_ perVersionMembers: [[Member]], identityKey: (Member) -> ABIKey) -> MemberKeyAlignment {
        MemberKeyAlignment(of: perVersionMembers, identityKey: identityKey, unrecordedFactsByVersion: unrecordedFactsByVersion)
    }
}
