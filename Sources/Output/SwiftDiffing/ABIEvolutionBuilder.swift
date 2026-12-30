/// Builds an `ABIEvolution` from N ≥ 2 ordered snapshots by computing a
/// key → per-version presence/payload matrix directly — not by joining N−1
/// pairwise diffs. The matrix makes cross-version stories ("removed in v2,
/// re-added in v4") natural products rather than join special-cases, while
/// every per-transition comparison uses exactly the two-sided differ's
/// semantics (identity match on `identityKey`, change detection on
/// `payloadKey`, first-wins key collisions), so for N == 2 the events are the
/// two-sided `ABIDiff` verbatim.
public struct ABIEvolutionBuilder: Sendable {
    public init() {}

    /// Track a module's ABI across ordered persisted baselines (oldest first).
    ///
    /// Label resolution per version: the explicit `labels` entry if provided,
    /// else the document's `provenance.label`, else a positional `"v<n>"`.
    public func evolution(of documents: [ABISnapshotDocument], labels: [String]? = nil) throws -> ABIEvolution {
        if let labels, labels.count != documents.count {
            throw ABIEvolutionError.labelCountMismatch(labelCount: labels.count, versionCount: documents.count)
        }
        let versions = documents.enumerated().map { index, document in
            ABIVersionDescriptor(
                label: labels?[index] ?? document.provenance?.label ?? "v\(index + 1)",
                provenance: document.provenance
            )
        }
        return try evolution(of: documents.map(\.snapshot), versions: versions)
    }

    /// Track a module's ABI across ordered snapshots (oldest first) under an
    /// explicit version axis.
    public func evolution(of snapshots: [ABISnapshot], versions: [ABIVersionDescriptor]) throws -> ABIEvolution {
        try Self.validate(versionCount: snapshots.count, descriptorCount: versions.count)
        let keyAlignment = ContainerKeyAlignment(of: snapshots.map { [$0] })
        return evolution(
            of: snapshots.enumerated().map { versionIndex, snapshot in keyAlignment.aligned(snapshot, inVersionAt: versionIndex) },
            keyAlignment: keyAlignment,
            versions: versions,
            keyCollisionsByVersion: snapshots.map { $0.keyCollisions() },
            imageGroups: nil
        )
    }

    /// Track a module's ABI across ordered versions (oldest first), each
    /// made up of a group of images (evolution proposal
    /// `image-group-evolution`) — a module Apple split across images, such
    /// as SwiftUI and SwiftUICore.
    ///
    /// A version's images merge into one API surface (see
    /// `MergedImageGroup`), so a declaration that moved between them stays
    /// present instead of reading as removed and added; its lineage records
    /// the move in `imageMoves`, and every descriptor names its images in
    /// `imageNames`. An empty group is a version holding nothing.
    public func evolution(ofImageGroups imageGroups: [[ABIImageSnapshot]], versions: [ABIVersionDescriptor]) throws -> ABIEvolution {
        try Self.validate(versionCount: imageGroups.count, descriptorCount: versions.count)
        let keyAlignment = ContainerKeyAlignment(of: imageGroups.map { $0.map(\.snapshot) })
        let mergedGroups = imageGroups.enumerated().map { versionIndex, images in
            MergedImageGroup(images.map { image in
                ABIImageSnapshot(imageName: image.imageName, snapshot: keyAlignment.aligned(image.snapshot, inVersionAt: versionIndex))
            })
        }
        return evolution(
            of: mergedGroups.map(\.snapshot),
            keyAlignment: keyAlignment,
            versions: zip(versions, mergedGroups).map { version, mergedGroup in
                ABIVersionDescriptor(label: version.label, provenance: version.provenance, imageNames: mergedGroup.imageNames)
            },
            keyCollisionsByVersion: mergedGroups.map(\.keyCollisions),
            imageGroups: mergedGroups
        )
    }

    private static func validate(versionCount: Int, descriptorCount: Int) throws {
        guard versionCount >= 2 else {
            throw ABIEvolutionError.fewerThanTwoVersions(versionCount: versionCount)
        }
        guard versionCount == descriptorCount else {
            throw ABIEvolutionError.labelCountMismatch(labelCount: descriptorCount, versionCount: versionCount)
        }
    }

    /// The matrix over validated input, whose keys `keyAlignment` aligned.
    /// `imageGroups`, one per version, says which images hold what when the
    /// versions are groups of images.
    private func evolution(
        of snapshots: [ABISnapshot],
        keyAlignment: ContainerKeyAlignment,
        versions: [ABIVersionDescriptor],
        keyCollisionsByVersion: [[ABIKeyCollision]],
        imageGroups: [MergedImageGroup]?
    ) -> ABIEvolution {
        let remangleFallbacksByVersion = snapshots.map { $0.remangleFallbacks() }
        let versionIndicesWithoutLocalSwiftSymbols = snapshots.indices.filter { !snapshots[$0].hasLocalSwiftSymbols }
        let unrecordedFactsByVersion = snapshots.map(\.unrecordedFacts)
        let visibility = ContainerVisibility(of: snapshots, keyAlignment: keyAlignment)
        // Globals have no container: every version can hold them.
        let everyVersionPresent = [PresenceObservation](repeating: .present, count: snapshots.count)
        return ABIEvolution(
            versions: versions,
            types: containerLineages(snapshots.map(\.types), visibility, imageGroups?.map(\.types)),
            protocols: containerLineages(snapshots.map(\.protocols), visibility, imageGroups?.map(\.protocols)),
            typeExtensions: containerLineages(snapshots.map(\.typeExtensions), visibility, imageGroups?.map(\.typeExtensions)),
            protocolExtensions: containerLineages(snapshots.map(\.protocolExtensions), visibility, imageGroups?.map(\.protocolExtensions)),
            typeAliasExtensions: containerLineages(snapshots.map(\.typeAliasExtensions), visibility, imageGroups?.map(\.typeAliasExtensions)),
            conformanceExtensions: containerLineages(snapshots.map(\.conformanceExtensions), visibility, imageGroups?.map(\.conformanceExtensions)),
            globalVariables: memberLineages(
                perVersionMembers: snapshots.map(\.globalVariables),
                containerObservations: everyVersionPresent,
                visibility.ofMembers(),
                perVersionImageNames: imageGroups?.map(\.globalVariableImageNames),
                containerImageNames: nil
            ),
            globalFunctions: memberLineages(
                perVersionMembers: snapshots.map(\.globalFunctions),
                containerObservations: everyVersionPresent,
                visibility.ofMembers(),
                perVersionImageNames: imageGroups?.map(\.globalFunctionImageNames),
                containerImageNames: nil
            ),
            keyCollisionsByVersion: keyCollisionsByVersion.allSatisfy(\.isEmpty) ? nil : keyCollisionsByVersion,
            remangleFallbacksByVersion: remangleFallbacksByVersion.allSatisfy(\.isEmpty) ? nil : remangleFallbacksByVersion,
            versionIndicesWithoutLocalSwiftSymbols: versionIndicesWithoutLocalSwiftSymbols.isEmpty ? nil : versionIndicesWithoutLocalSwiftSymbols,
            unrecordedFactsByVersion: unrecordedFactsByVersion.allSatisfy(\.isEmpty) ? nil : unrecordedFactsByVersion
        )
    }

    // MARK: - Container axis

    /// One container bucket (types, protocols, or an extension bucket) across
    /// all versions: `perVersionContainers[i]` is that bucket in version `i`.
    /// `visibility` says what each version could not show (see
    /// `UnobservablePresence.swift`). `perVersionImages`, when the versions are
    /// groups of images, says which images hold the bucket's containers and
    /// members in each version.
    private func containerLineages(
        _ perVersionContainers: [[ContainerSnapshot]],
        _ visibility: ContainerVisibility,
        _ perVersionImages: [BucketImageAttribution]?
    ) -> [ContainerLineage] {
        let keyedPerVersion = perVersionContainers.map { keyedFirstWins($0) { container in container.key } }
        let orderedKeys = unionOfKeys(keyedPerVersion)

        var lineages: [ContainerLineage] = []
        for containerKey in orderedKeys {
            let perVersion = keyedPerVersion.map { $0[containerKey] }
            let observations = PresenceObservation.observations(
                of: perVersion,
                hidesSomething: { visibility.hidesContainers(inVersionAt: $0) },
                concealment: { container, neighbourIndex, versionIndex in
                    visibility.concealment(of: container, inVersionAt: neighbourIndex, fromVersionAt: versionIndex)
                }
            )
            let resolution = PresenceResolution(observations)
            let containerEvents = resolution.presenceEvents()
            let containerImageNames = perVersionImages?.map { $0.containerImageNames[containerKey] }
            let members = memberLineages(
                perVersionMembers: perVersion.map { $0?.members },
                containerObservations: observations,
                visibility.ofMembers(in: perVersion),
                perVersionImageNames: perVersionImages?.map { $0.memberImageNames[containerKey] ?? [:] },
                containerImageNames: containerImageNames
            )
            let presenceStates = resolution.presenceStatesIfAnyUnobserved
            let imageMoves = containerImageNames.map { ImageMove.moves(observations: observations, imageNames: $0) } ?? []
            // An extension unseen only because its type is leaves the telling
            // to the type's lineage. The evolution interface, which prints the
            // extension all the same, takes it from there.
            let isUnseenOnItsOwn = observations.contains { $0.isHidden && $0 != .hidden(.extendsConcealedType) }
            guard !containerEvents.isEmpty || !members.isEmpty || isUnseenOnItsOwn || !imageMoves.isEmpty else { continue }
            // Name/kind from the latest appearance, so a report shows the most
            // recent spelling of the container.
            let latest = perVersion.reversed().compactMap { $0 }.first!
            lineages.append(ContainerLineage(
                key: containerKey,
                name: latest.name,
                containerKind: latest.kind,
                presence: resolution.presence,
                events: containerEvents,
                memberLineages: members,
                presenceStates: presenceStates,
                imageMoves: imageMoves.isEmpty ? nil : imageMoves
            ))
        }
        return lineages.sorted { $0.key.sortKey < $1.key.sortKey }
    }

    // MARK: - Member axis

    /// Member lifelines across versions. `perVersionMembers[i] == nil` means
    /// the owning container is absent from version `i` or hidden there, as
    /// `containerObservations[i]` tells (globals pass every version present).
    /// Member events are computed only for transitions where the container
    /// is observed present on both sides — a container-level
    /// appearance/disappearance is the container's own event, and enumerating
    /// members across the gap would diverge from the two-sided differ (which
    /// leaves an added/removed container's `memberChanges` empty). A member
    /// cannot be seen where its container cannot. `visibilities[i]` says what
    /// version `i` could not show of the container's members.
    ///
    /// When the versions are groups of images, `perVersionImageNames[i]`
    /// maps each member identity to the images holding it in version `i`,
    /// and `containerImageNames[i]` names the container's images there (`nil`
    /// for the globals, which have no container): a member that moved along
    /// with its container is the container's move.
    private func memberLineages(
        perVersionMembers: [[MemberRecord]?],
        containerObservations: [PresenceObservation],
        _ visibilities: [MemberVisibility],
        perVersionImageNames: [[ABIKey: [String]]]? = nil,
        containerImageNames: [[String]?]? = nil
    ) -> [MemberLineage] {
        let keyAlignment = MemberKeyAlignment(of: perVersionMembers, identityKey: { $0.identityKey }, unrecordedFactsByVersion: visibilities.map(\.unrecordedFactsInTypes))
        let keyedPerVersion = perVersionMembers.enumerated().map { versionIndex, members in
            members.map { members in
                keyedFirstWins(members) { record in keyAlignment.key(for: record.identityKey, inVersionAt: versionIndex) }
            }
        }
        /// What the types of two versions spell and is no change, since one of
        /// them does not record it.
        func ignoredFacts(between versionIndex: Int, and otherVersionIndex: Int) -> ABIUnrecordedFacts {
            visibilities[versionIndex].unrecordedFactsInTypes.union(visibilities[otherVersionIndex].unrecordedFactsInTypes)
        }
        let orderedKeys = unionOfKeys(keyedPerVersion.map { $0 ?? [:] })
        let versionCount = perVersionMembers.count

        var lineages: [MemberLineage] = []
        for memberKey in orderedKeys {
            let perVersion = keyedPerVersion.map { $0?[memberKey] }
            let memberObservations = PresenceObservation.observations(
                of: perVersion,
                hidesSomething: { visibilities[$0].hidesSomething || keyAlignment.hasAmbiguousKeys(inVersionAt: $0) },
                concealment: { record, neighbourIndex, versionIndex in
                    visibilities[versionIndex].concealment(of: record, shownBy: visibilities[neighbourIndex])
                        ?? keyAlignment.concealment(of: record.identityKey, ofVersionAt: neighbourIndex, inVersionAt: versionIndex)
                }
            )
            let observations = (0 ..< versionCount).map { versionIndex -> PresenceObservation in
                switch containerObservations[versionIndex] {
                case .present: memberObservations[versionIndex]
                case .absent: .absent
                case .hidden(let reason): .hidden(reason)
                }
            }
            let resolution = PresenceResolution(observations)

            var events: [LineageEvent] = []
            for versionIndex in 1 ..< versionCount {
                guard containerObservations[versionIndex - 1] == .present, containerObservations[versionIndex] == .present,
                      !observations[versionIndex - 1].isHidden, !observations[versionIndex].isHidden
                else { continue }
                if let event = Self.memberEvent(
                    old: perVersion[versionIndex - 1],
                    new: perVersion[versionIndex],
                    ignoring: ignoredFacts(between: versionIndex - 1, and: versionIndex),
                    at: versionIndex,
                    earliestVersionIndex: nil
                ) {
                    events.append(event)
                }
            }
            for hiddenSpan in resolution.boundedHiddenSpans {
                let observedIndexBefore = hiddenSpan.lowerBound - 1
                let observedIndexAfter = hiddenSpan.upperBound + 1
                guard containerObservations[observedIndexBefore] == .present, containerObservations[observedIndexAfter] == .present else { continue }
                if let event = Self.memberEvent(
                    old: perVersion[observedIndexBefore],
                    new: perVersion[observedIndexAfter],
                    ignoring: ignoredFacts(between: observedIndexBefore, and: observedIndexAfter),
                    at: observedIndexAfter,
                    earliestVersionIndex: hiddenSpan.lowerBound
                ) {
                    events.append(event)
                }
            }
            for event in Self.typeChangeEvents(perVersion: perVersion, observations: observations, ignoredFacts: ignoredFacts(between:and:))
                where !events.contains(where: { $0.versionIndex == event.versionIndex }) {
                events.append(event)
            }
            events.sort { $0.versionIndex < $1.versionIndex }

            // Kept for its unobservable versions only where the member itself
            // went unseen and that says something: present on both sides, or
            // a bound left unknown. Where its container is unseen too, the
            // container's lineage tells that story, as an added or removed
            // container's does for its members; between two absences there
            // is nothing to tell.
            let hasTellingSpanOfItsOwn = resolution.states.unobservedSpans.contains { span in
                (span.state == .inferredPresent || !span.leavesTheBoundsKnown)
                    && span.versionIndices.contains { containerObservations[$0] == .present }
            }
            let imageMoves = perVersionImageNames.map { perVersionImageNames in
                ImageMove.moves(
                    observations: observations,
                    // By the key the member has in the version itself.
                    imageNames: zip(perVersionImageNames, perVersion).map { imageNames, record in record.flatMap { imageNames[$0.identityKey] } },
                    containerImageNames: containerImageNames
                )
            } ?? []
            guard !events.isEmpty || hasTellingSpanOfItsOwn || !imageMoves.isEmpty else { continue }
            let presenceStates = resolution.presenceStatesIfAnyUnobserved
            // The record exists somewhere on the axis for the key to be in the
            // union, so the latest appearance always resolves a kind.
            let latestRecord = perVersion.reversed().compactMap { $0 }.first!
            lineages.append(MemberLineage(
                key: memberKey,
                kind: latestRecord.kind,
                presence: resolution.presence,
                events: events,
                presenceStates: presenceStates,
                latestSignature: events.isEmpty ? latestRecord.signature : nil,
                imageMoves: imageMoves.isEmpty ? nil : imageMoves
            ))
        }
        return lineages.sorted { $0.key.sortKey < $1.key.sortKey }
    }

    // MARK: - Primitives

    /// The member-level change between two observed records, if any: added,
    /// removed, or modified on a payload change. `earliestVersionIndex` marks
    /// a change placed only between two observations around a hidden span.
    private static func memberEvent(
        old oldRecord: MemberRecord?,
        new newRecord: MemberRecord?,
        ignoring unrecordedFacts: ABIUnrecordedFacts,
        at versionIndex: Int,
        earliestVersionIndex: Int?
    ) -> LineageEvent? {
        switch (oldRecord, newRecord) {
        case (nil, let newRecord?):
            return LineageEvent(
                versionIndex: versionIndex,
                status: .added,
                newSignature: newRecord.signature,
                compatibilityOverride: MemberRecord.compatibilityOverride(old: nil, new: newRecord),
                earliestVersionIndex: earliestVersionIndex
            )
        case (let oldRecord?, nil):
            return LineageEvent(
                versionIndex: versionIndex,
                status: .removed,
                oldSignature: oldRecord.signature,
                compatibilityOverride: MemberRecord.compatibilityOverride(old: oldRecord, new: nil),
                earliestVersionIndex: earliestVersionIndex
            )
        case (let oldRecord?, let newRecord?) where MemberRecord.isChange(from: oldRecord, to: newRecord, ignoring: unrecordedFacts):
            return LineageEvent(
                versionIndex: versionIndex,
                status: .modified,
                oldSignature: oldRecord.signature,
                newSignature: newRecord.signature,
                compatibilityOverride: MemberRecord.compatibilityOverride(old: oldRecord, new: newRecord),
                earliestVersionIndex: earliestVersionIndex
            )
        default:
            return nil
        }
    }

    /// The changes of a member's type across versions that have the member
    /// and do not record its type: no two neighbours tell such a change, only
    /// the versions around the span do. Placed as a change across versions
    /// that cannot show the member is.
    private static func typeChangeEvents(
        perVersion: [MemberRecord?],
        observations: [PresenceObservation],
        ignoredFacts: (_ versionIndex: Int, _ otherVersionIndex: Int) -> ABIUnrecordedFacts
    ) -> [LineageEvent] {
        guard perVersion.contains(where: { $0?.hasUnrecordedType == true }) else { return [] }
        var events: [LineageEvent] = []
        var lastTyped: (versionIndex: Int, record: MemberRecord)?
        var hasPassedUnrecordedType = false
        for (versionIndex, observation) in observations.enumerated() {
            switch observation {
            case .hidden:
                continue
            case .absent:
                lastTyped = nil
                hasPassedUnrecordedType = false
            case .present:
                guard let record = perVersion[versionIndex] else { continue }
                if record.hasUnrecordedType == true {
                    hasPassedUnrecordedType = true
                    continue
                }
                if hasPassedUnrecordedType, let lastTyped, MemberRecord.isTypeChange(
                    from: lastTyped.record,
                    to: record,
                    ignoring: ignoredFacts(lastTyped.versionIndex, versionIndex)
                ) {
                    events.append(LineageEvent(
                        versionIndex: versionIndex,
                        status: .modified,
                        oldSignature: lastTyped.record.signature,
                        newSignature: record.signature,
                        earliestVersionIndex: lastTyped.versionIndex + 1
                    ))
                }
                lastTyped = (versionIndex, record)
                hasPassedUnrecordedType = false
            }
        }
        return events
    }

    /// The union of every version's keys, in stable sorted order.
    private func unionOfKeys<Value>(_ keyedPerVersion: [[ABIKey: Value]]) -> [ABIKey] {
        var seen: Set<ABIKey> = []
        var union: [ABIKey] = []
        for keyed in keyedPerVersion {
            for key in keyed.keys where !seen.contains(key) {
                seen.insert(key)
                union.append(key)
            }
        }
        return union.sorted { $0.sortKey < $1.sortKey }
    }
}

/// Input-shape failures of `ABIEvolutionBuilder`.
public enum ABIEvolutionError: Error, Equatable, CustomStringConvertible {
    case fewerThanTwoVersions(versionCount: Int)
    case labelCountMismatch(labelCount: Int, versionCount: Int)

    public var description: String {
        switch self {
        case .fewerThanTwoVersions(let versionCount):
            return "ABI evolution needs at least 2 versions, got \(versionCount)."
        case .labelCountMismatch(let labelCount, let versionCount):
            return "Got \(labelCount) labels for \(versionCount) versions; the counts must match."
        }
    }
}
