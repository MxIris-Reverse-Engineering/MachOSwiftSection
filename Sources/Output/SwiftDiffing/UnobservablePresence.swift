/// What a version cannot show, and how the versions around such a span decide
/// what is inferred inside it (evolution proposals
/// `evolution-unobservable-presence` and `legacy-swift-metadata`). The
/// evolution builder and the two-sided differ share these rules, so for two
/// versions the two cannot disagree.
///
/// Two things keep a declaration out of a version that may well have it:
///
/// - The image carries no local Swift symbols. It keeps only its exported
///   Swift names — SwiftUI in the macOS 13.0–14.8 dyld shared caches is the
///   motivating case — so a member that only a non-exported symbol evidences
///   has no name there. What its metadata records (types, protocols,
///   conformances, stored fields, enum cases, associated types and witnesses,
///   stripped requirement slots) and what it exports stays visible, and their
///   absence stays an observation.
/// - The metadata is in a layout from before Swift 5.0, which has no place for
///   some facts (``ABIUnrecordedFacts``). `MemberVisibility` says which
///   members that costs a container, `ContainerVisibility` which containers it
///   costs a version. A requirement of a protocol without a name is not lost
///   but goes by its place in the witness table, so that it and the named
///   requirement of another version in that place may be one
///   (`RequirementSlots`). Nor is a member whose name lacks a part: it is
///   matched without that part, and conceals others only where it may be any
///   of several (``MemberKeyAlignment``).

extension MemberRecord {
    /// Whether an image without local Swift symbols could not show this
    /// member: only a symbol evidences it, and no verdict says that symbol
    /// is exported.
    var needsLocalSymbolsToBeSeen: Bool {
        isSymbolBacked && isExported != true
    }
}

extension ContainerSnapshot {
    /// Whether an image without local Swift symbols could not show this
    /// container: an extension that is not a conformance — no conformance
    /// record keeps it — made up only of members such an image cannot show.
    var needsLocalSymbolsToBeSeen: Bool {
        switch kind {
        case .typeExtension, .protocolExtension, .typeAliasExtension:
            return !members.isEmpty && members.allSatisfy(\.needsLocalSymbolsToBeSeen)
        case .type, .protocol, .conformanceExtension:
            return false
        }
    }
}

// MARK: - What a version can show

/// Why a version that may have a declaration does not show it.
enum ConcealmentReason: Equatable {
    /// Its image carries no local Swift symbols.
    case noLocalSwiftSymbols
    /// A layout from before Swift 5.0 has no place for what would show it:
    /// the version's own, or for a container matched by a key that layout
    /// cannot complete, the one the container was found in.
    case unrecorded(ABIUnrecordedFacts)
    /// It is an extension of a type the version does not show. The type's
    /// absence tells the story; the extension's own is not reported.
    case extendsConcealedType
}

/// What one version of a comparison can show.
struct VersionVisibility {
    /// The image carries no local Swift symbols.
    let hidesNonExportedMembers: Bool
    let unrecordedFacts: ABIUnrecordedFacts

    static let everything = VersionVisibility(hidesNonExportedMembers: false, unrecordedFacts: [])

    /// What this version shows of the members of `container`, its own; `nil`
    /// for the globals, and where the version has no such container.
    func ofMembers(in container: ContainerSnapshot?) -> MemberVisibility {
        var visibility = MemberVisibility(hidesNonExportedMembers: hidesNonExportedMembers)
        visibility.unrecordedFactsInTypes = unrecordedFacts.intersection(.spelledInTypes)
        guard !unrecordedFacts.isEmpty, let container else { return visibility }
        switch container.kind {
        case .conformanceExtension:
            visibility.factsBehindEveryMember = unrecordedFacts.intersection(.conformanceWitnesses)
            visibility.hidesAssociatedTypeWitnesses = unrecordedFacts.contains(.associatedTypeWitnesses)
        case .protocol:
            visibility.factsBehindEveryMember = unrecordedFacts.intersection(.protocolRequirements)
        case .type:
            visibility.hidesFields = container.hasUnrecordedFields == true
            visibility.factsBehindMethodTables = unrecordedFacts.intersection(.namesInMethodTables)
        case .typeExtension, .protocolExtension, .typeAliasExtension:
            break
        }
        return visibility
    }
}

extension VersionVisibility {
    init(_ snapshot: ABISnapshot) {
        self.init(hidesNonExportedMembers: !snapshot.hasLocalSwiftSymbols, unrecordedFacts: snapshot.unrecordedFacts)
    }
}

/// What one version of a comparison can show of the members of one container.
struct MemberVisibility {
    let hidesNonExportedMembers: Bool
    /// What is not recorded and would show any member of the container but a
    /// type for an associated type, which `hidesAssociatedTypeWitnesses` is
    /// about; empty when nothing of the kind is missing.
    var factsBehindEveryMember: ABIUnrecordedFacts = []
    /// The container is a type whose stored properties or cases are not
    /// recorded.
    var hidesFields = false
    /// The container is a conformance whose types for associated types are not
    /// recorded.
    var hidesAssociatedTypeWitnesses = false
    /// What is not recorded and would show a member only a class's method
    /// table names.
    var factsBehindMethodTables: ABIUnrecordedFacts = []
    /// What is not recorded and a mangled name would spell of the types in it.
    /// That alone hides no member: it is left out of the comparison
    /// (``MemberKeyAlignment``, `MemberRecord.isChange`).
    var unrecordedFactsInTypes: ABIUnrecordedFacts = []
    /// Which places the requirements of the container, a protocol, take in
    /// the witness table. Set where some version of the comparison does not
    /// record the names of all.
    var requirementSlots: RequirementSlots?

    init(hidesNonExportedMembers: Bool) {
        self.hidesNonExportedMembers = hidesNonExportedMembers
    }

    var hidesSomething: Bool {
        hidesNonExportedMembers || !factsBehindEveryMember.isEmpty || hidesFields || hidesAssociatedTypeWitnesses || !factsBehindMethodTables.isEmpty || requirementSlots != nil
    }

    /// Why the version could have `record` and not show it; `nil` when its
    /// absence is an observation. `neighbour` is what the version that has
    /// the record shows of the same container.
    func concealment(of record: MemberRecord, shownBy neighbour: MemberVisibility) -> ConcealmentReason? {
        if hidesNonExportedMembers, record.needsLocalSymbolsToBeSeen {
            return .noLocalSwiftSymbols
        }
        // The types for associated types have records of their own, which are
        // there or not whatever is known of the other witnesses.
        if record.kind == .associatedTypeWitness {
            return hidesAssociatedTypeWitnesses ? .unrecorded(.associatedTypeWitnesses) : nil
        }
        if !factsBehindEveryMember.isEmpty {
            return .unrecorded(factsBehindEveryMember)
        }
        if hidesFields, record.kind == .field || record.kind == .enumCase {
            return .unrecorded(.fieldTypes)
        }
        if !factsBehindMethodTables.isEmpty, record.isNamedOnlyByMethodDescriptor == true {
            return .unrecorded(factsBehindMethodTables)
        }
        if let requirementSlots, let neighbourSlots = neighbour.requirementSlots, requirementSlots.mayHold(record, of: neighbourSlots) {
            return .unrecorded(.requirementNames)
        }
        return nil
    }
}

/// Which places the requirements of a protocol take in its witness table, for
/// a comparison with a version that does not record the names of all: there a
/// requirement without a name can be the one another version has a name for in
/// the same place.
struct RequirementSlots {
    private let recordsNames: Bool
    /// The places of the requirements without a name, by the keys of their
    /// records.
    private let unnamedSlotKeys: Set<ABIKey>
    /// The places of those with a name, by the keys they would have without.
    private let namedSlotKeys: Set<ABIKey>
    /// The places a member with a name takes: one for each accessor.
    private let slotKeysByMember: [ABIKey: [ABIKey]]

    init(of container: ContainerSnapshot, recordsNames: Bool) {
        self.recordsNames = recordsNames
        unnamedSlotKeys = Set(container.members.filter { $0.kind == .protocolRequirement }.map(\.identityKey))
        var namedSlotKeys: Set<ABIKey> = []
        var slotKeysByMember: [ABIKey: [ABIKey]] = [:]
        for requirement in container.namedRequirements ?? [] {
            let slotKey = MemberRecord.unnamedRequirementKey(pwtOffset: requirement.pwtOffset)
            namedSlotKeys.insert(slotKey)
            if let memberKey = requirement.memberKey {
                slotKeysByMember[memberKey, default: []].append(slotKey)
            }
        }
        self.namedSlotKeys = namedSlotKeys
        self.slotKeysByMember = slotKeysByMember
    }

    /// Whether a requirement here may be `record`, which the version with
    /// `otherSlots` has and this one does not: one of the two has a name, the
    /// other has none, and they are in the same place. A place taken by
    /// nothing at all holds nothing. Never so between two versions that both
    /// record the names: a requirement without one is stripped there.
    fileprivate func mayHold(_ record: MemberRecord, of otherSlots: RequirementSlots) -> Bool {
        guard !recordsNames || !otherSlots.recordsNames else { return false }
        if record.kind == .protocolRequirement {
            return namedSlotKeys.contains(record.identityKey)
        }
        return otherSlots.slotKeysByMember[record.identityKey]?.contains { unnamedSlotKeys.contains($0) } ?? false
    }
}

// MARK: - Observations

/// One version's observation of an identity, before inference.
enum PresenceObservation: Equatable {
    case present
    case absent
    /// Absent from a version that could not show it.
    case hidden(ConcealmentReason)

    var isHidden: Bool {
        if case .hidden = self { return true }
        return false
    }
}

extension PresenceObservation {
    /// Per-version observations of one identity, `perVersion[index]` being
    /// its record in that version, if any.
    ///
    /// An absence is hidden when `concealment` gives a reason for it, asked
    /// with the record of a nearest version that has the identity — on either
    /// side — and the indices of that version and of the one without it: the
    /// record is the shape the version would show, had it the declaration.
    /// Only when no such neighbour gives a reason is the absence an
    /// observation. A one-sided `hidden` claims nothing false; a wrong
    /// `absent` would. `hidesSomething` spares a version that shows
    /// everything the question.
    static func observations<Record>(
        of perVersion: [Record?],
        hidesSomething: (_ versionIndex: Int) -> Bool,
        concealment: (_ record: Record, _ neighbourIndex: Int, _ versionIndex: Int) -> ConcealmentReason?
    ) -> [PresenceObservation] {
        let versionCount = perVersion.count
        var nearestIndexBefore = [Int?](repeating: nil, count: versionCount)
        var lastPresentIndex: Int? = nil
        for versionIndex in 0 ..< versionCount {
            nearestIndexBefore[versionIndex] = lastPresentIndex
            if perVersion[versionIndex] != nil {
                lastPresentIndex = versionIndex
            }
        }
        var nearestIndexAfter = [Int?](repeating: nil, count: versionCount)
        var nextPresentIndex: Int? = nil
        for versionIndex in (0 ..< versionCount).reversed() {
            nearestIndexAfter[versionIndex] = nextPresentIndex
            if perVersion[versionIndex] != nil {
                nextPresentIndex = versionIndex
            }
        }
        return (0 ..< versionCount).map { versionIndex in
            if perVersion[versionIndex] != nil {
                return .present
            }
            guard hidesSomething(versionIndex) else { return .absent }
            for neighbourIndex in [nearestIndexBefore[versionIndex], nearestIndexAfter[versionIndex]].compactMap({ $0 }) {
                if let neighbour = perVersion[neighbourIndex], let reason = concealment(neighbour, neighbourIndex, versionIndex) {
                    return .hidden(reason)
                }
            }
            return .absent
        }
    }
}

/// A lineage's per-version states once its hidden spans are inferred.
///
/// A maximal span of hidden versions with an observation on both sides takes
/// the state the two share: two presences make it inferred present (a gap
/// that real removals and re-additions leave in under 0.6% of the
/// declarations seen at both ends of a symbol-rich span, measured on the
/// SwiftUI axis), two absences leave it unobservable with nothing claimed.
/// Two different observations mean the change happened somewhere inside: an
/// event spanning it, first observed after it. A span reaching an end of the
/// axis has one side only and stays unobservable.
struct PresenceResolution {
    let states: [LineagePresenceState]

    /// Every maximal hidden span with an observation on both sides.
    let boundedHiddenSpans: [ClosedRange<Int>]

    init(_ observations: [PresenceObservation]) {
        var states: [LineagePresenceState] = observations.map { observation in
            switch observation {
            case .present: .present
            case .absent: .absent
            case .hidden: .unobservable
            }
        }
        var boundedHiddenSpans: [ClosedRange<Int>] = []
        var versionIndex = 0
        while versionIndex < observations.count {
            guard observations[versionIndex].isHidden else {
                versionIndex += 1
                continue
            }
            let firstHiddenIndex = versionIndex
            while versionIndex < observations.count, observations[versionIndex].isHidden {
                versionIndex += 1
            }
            let lastHiddenIndex = versionIndex - 1
            guard firstHiddenIndex > 0, versionIndex < observations.count else { continue }
            boundedHiddenSpans.append(firstHiddenIndex ... lastHiddenIndex)
            if observations[firstHiddenIndex - 1] == .present, observations[versionIndex] == .present {
                for hiddenIndex in firstHiddenIndex ... lastHiddenIndex {
                    states[hiddenIndex] = .inferredPresent
                }
            }
        }
        self.states = states
        self.boundedHiddenSpans = boundedHiddenSpans
    }

    /// Present, observed or inferred, per version.
    var presence: [Bool] {
        states.map { $0 == .present || $0 == .inferredPresent }
    }

    /// The states, when some version was not observed; `nil` otherwise.
    var presenceStatesIfAnyUnobserved: [LineagePresenceState]? {
        states.allSatisfy(\.isObserved) ? nil : states
    }

    /// `.added` / `.removed` at every flip between adjacent observations,
    /// and one event across every bounded hidden span whose sides differ.
    func presenceEvents() -> [LineageEvent] {
        var events: [LineageEvent] = []
        for versionIndex in 1 ..< max(states.count, 1) {
            switch (states[versionIndex - 1], states[versionIndex]) {
            case (.absent, .present):
                events.append(LineageEvent(versionIndex: versionIndex, status: .added))
            case (.present, .absent):
                events.append(LineageEvent(versionIndex: versionIndex, status: .removed))
            default:
                break
            }
        }
        for hiddenSpan in boundedHiddenSpans {
            let observedIndexAfter = hiddenSpan.upperBound + 1
            switch (states[hiddenSpan.lowerBound - 1], states[observedIndexAfter]) {
            case (.absent, .present):
                events.append(LineageEvent(versionIndex: observedIndexAfter, status: .added, earliestVersionIndex: hiddenSpan.lowerBound))
            case (.present, .absent):
                events.append(LineageEvent(versionIndex: observedIndexAfter, status: .removed, earliestVersionIndex: hiddenSpan.lowerBound))
            default:
                break
            }
        }
        return events.sorted { $0.versionIndex < $1.versionIndex }
    }
}

/// A maximal run of versions in which a lineage was not observed, all in one
/// state: ``LineagePresenceState/inferredPresent`` or
/// ``LineagePresenceState/unobservable``, with the observations on either
/// side of it.
public struct UnobservedSpan: Sendable, Equatable {
    public let versionIndices: ClosedRange<Int>
    public let state: LineagePresenceState
    /// The observed state just before the span; `nil` when the axis starts
    /// inside it.
    public let stateBefore: LineagePresenceState?
    /// The observed state just after the span; `nil` when the axis ends
    /// inside it.
    public let stateAfter: LineagePresenceState?

    public init(versionIndices: ClosedRange<Int>, state: LineagePresenceState, stateBefore: LineagePresenceState?, stateAfter: LineagePresenceState?) {
        self.versionIndices = versionIndices
        self.state = state
        self.stateBefore = stateBefore
        self.stateAfter = stateAfter
    }

    /// Whether both sides were observed and agree, so the span leaves the
    /// lifecycle's bounds where the observations put them: two presences
    /// (inferred present) or two absences (inferred absent, which nothing
    /// is said about). A span reaching an end of the axis, or between
    /// different observations, leaves a bound unknown.
    public var leavesTheBoundsKnown: Bool {
        stateBefore != nil && stateBefore == stateAfter
    }

    /// Whether the report should say the versions could not show the
    /// declaration: an unobservable span that does leave a bound unknown and
    /// that no event already spans (`spannedFirstIndices` are the events'
    /// `earliestVersionIndex`es). A span between two absences says nothing
    /// the bitmap does not.
    public func isPhrasedAsNotObservable(spannedFirstIndices: Set<Int>) -> Bool {
        state == .unobservable && !leavesTheBoundsKnown && !spannedFirstIndices.contains(versionIndices.lowerBound)
    }
}

extension Array where Element == LineagePresenceState {
    /// Every maximal run of one unobserved state, in axis order — what the
    /// reports phrase as `inferred present in 13.0–14.8` or `not observable
    /// in 13.0`.
    public var unobservedSpans: [UnobservedSpan] {
        var spans: [UnobservedSpan] = []
        var versionIndex = 0
        while versionIndex < count {
            let state = self[versionIndex]
            guard !state.isObserved else {
                versionIndex += 1
                continue
            }
            let firstIndex = versionIndex
            while versionIndex < count, self[versionIndex] == state {
                versionIndex += 1
            }
            spans.append(UnobservedSpan(
                versionIndices: firstIndex ... versionIndex - 1,
                state: state,
                stateBefore: firstIndex > 0 ? self[firstIndex - 1] : nil,
                stateAfter: versionIndex < count ? self[versionIndex] : nil
            ))
        }
        return spans
    }
}

extension Array where Element == ABIVersionDescriptor {
    /// The labels of a run of versions: `13.0` for one, `13.0–14.8` for
    /// several.
    public func labels(spanning versionIndices: ClosedRange<Int>) -> String {
        let firstLabel = self[versionIndices.lowerBound].label
        guard versionIndices.count > 1 else { return firstLabel }
        return firstLabel + "–" + self[versionIndices.upperBound].label
    }

    /// The labels of a set of versions, contiguous runs collapsed:
    /// `11.0, 13.0–14.8`.
    public func labels(ofVersionsAt versionIndices: [Int]) -> String {
        var runs: [ClosedRange<Int>] = []
        for versionIndex in versionIndices.sorted() {
            if let lastRun = runs.last, lastRun.upperBound + 1 == versionIndex {
                runs[runs.count - 1] = lastRun.lowerBound ... versionIndex
            } else {
                runs.append(versionIndex ... versionIndex)
            }
        }
        return runs.map { labels(spanning: $0) }.joined(separator: ", ")
    }

    /// Where a change first observed at `versionIndex` is placed, phrased
    /// against the axis: `in 3.0` when exact, `between 1.0 and 3.0` — the
    /// last version seen before it and the first seen after — when it spans
    /// versions that could not show it, the first of them being
    /// `earliestVersionIndex`.
    func placement(ofChangeAt versionIndex: Int, earliestVersionIndex: Int?) -> String {
        guard let earliestVersionIndex, earliestVersionIndex > 0, indices.contains(versionIndex) else {
            let label = indices.contains(versionIndex) ? self[versionIndex].label : "v\(versionIndex + 1)"
            return "in " + label
        }
        return "between \(self[earliestVersionIndex - 1].label) and \(self[versionIndex].label)"
    }
}

extension LineageEvent {
    /// Where the event is placed, phrased against the axis: `in 3.0` when
    /// exact, `between 1.0 and 3.0` — the last version seen before it and
    /// the first seen after — when it spans versions that could not show it.
    public func placement(on versions: [ABIVersionDescriptor]) -> String {
        versions.placement(ofChangeAt: versionIndex, earliestVersionIndex: earliestVersionIndex)
    }
}

/// A declaration one side of a two-sided diff cannot show (evolution
/// proposals `evolution-unobservable-presence` and `legacy-swift-metadata`):
/// the other side has it, and either only a non-exported symbol evidences it
/// there while this side's image carries no local Swift symbols, or metadata
/// from before Swift 5.0 does not record what would show it, or what would tell
/// which one of this side's it is. Neither added nor removed — listed apart,
/// and never part of the verdict.
public struct UnobservableDeclaration: Sendable, Codable, Equatable {
    /// One side of a diff.
    public enum Side: String, Sendable, Codable, Equatable {
        case old
        case new
    }

    /// The side whose image cannot show the declaration.
    public let side: Side
    /// The container's identity, or the member's.
    public let key: ABIKey
    /// The container's name — for a member, its container's; `nil` for a
    /// global.
    public let containerName: String?
    /// The container's kind — for a member, its container's; `nil` for a
    /// global.
    public let containerKind: ContainerKind?
    /// The member's kind; `nil` when the declaration is a container.
    public let memberKind: MemberKind?
    /// The member's rendering from the side that shows it, or the
    /// container's name.
    public let signature: String
    /// What metadata from before Swift 5.0 does not record and would show the
    /// declaration, or tell which one of this side's it is; `nil` when the
    /// reason is that this side's image carries no local Swift symbols.
    public let unrecordedFacts: ABIUnrecordedFacts?

    public init(
        side: Side,
        key: ABIKey,
        containerName: String?,
        containerKind: ContainerKind?,
        memberKind: MemberKind?,
        signature: String,
        unrecordedFacts: ABIUnrecordedFacts? = nil
    ) {
        self.side = side
        self.key = key
        self.containerName = containerName
        self.containerKind = containerKind
        self.memberKind = memberKind
        self.signature = signature
        self.unrecordedFacts = unrecordedFacts
    }
}
