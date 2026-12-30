import Foundation
@testable import SwiftDiffing
import Testing

// MARK: - Versions whose metadata has no place for a fact
//
// Evolution proposal `legacy-swift-metadata`: the metadata of Swift 3.0 to 4.2
// leaves out facts later layouts record. What such a version does not show is
// no change. Driven with hand-built snapshots, like the suites for versions
// without local Swift symbols, so each rule is pinned without a Mach-O.

private func member(
    _ identity: String,
    payload: String? = nil,
    kind: MemberKind = .function,
    isNamedOnlyByMethodDescriptor: Bool? = nil,
    hasUnrecordedType: Bool? = nil
) -> MemberRecord {
    MemberRecord(
        identityKey: .printed(identity),
        payloadKey: .printed(payload ?? identity),
        kind: kind,
        signature: identity,
        isExported: true,
        isNamedOnlyByMethodDescriptor: isNamedOnlyByMethodDescriptor,
        hasUnrecordedType: hasUnrecordedType
    )
}

private func container(_ name: String, kind: ContainerKind = .type, members: [MemberRecord] = [], hasUnrecordedFields: Bool? = nil) -> ContainerSnapshot {
    ContainerSnapshot(key: .printed(name), name: name, kind: kind, members: members, hasUnrecordedFields: hasUnrecordedFields)
}

/// A type by the mangling of its name, as the freeze keys one.
private func typeContainer(_ mangledName: String, members: [MemberRecord] = []) -> ContainerSnapshot {
    ContainerSnapshot(key: .mangled(mangledName), name: mangledName, kind: .type, members: members)
}

/// A protocol, with its requirements that have a name beside its records.
private func protocolContainer(_ name: String = "Sketch", members: [MemberRecord] = [], named namedRequirements: [NamedRequirement]? = nil) -> ContainerSnapshot {
    ContainerSnapshot(key: .printed(name), name: name, kind: .protocol, members: members, namedRequirements: namedRequirements)
}

/// A requirement without a name.
private func slot(_ pwtOffset: Int, _ kindToken: String = "method") -> MemberRecord {
    .makeProtocolRequirement(pwtOffset: pwtOffset, kindToken: kindToken, isInstance: kindToken == "method", isAsync: false, hasDefaultImplementation: false)
}

/// An extension of a struct, keyed as the freeze keys one. The clause is its
/// text, or the mangling of its generic signature.
private func extensionContainer(
    of mangledTypeName: String,
    protocolName: String? = nil,
    whereClause: String? = nil,
    mangledWhereClause: String? = nil,
    isRetroactive: Bool = false,
    members: [MemberRecord] = []
) -> ContainerSnapshot {
    ContainerSnapshot(
        key: ABIDiffer.extensionContainerKey(
            kindToken: "struct",
            targetSortKey: ABIKey.mangled(mangledTypeName).sortKey,
            protocolSortKey: protocolName.map { ABIKey.mangled($0).sortKey },
            whereSortKey: whereClause.map { ABIKey.printed($0).sortKey } ?? mangledWhereClause.map { ABIKey.mangled($0).sortKey },
            isRetroactive: isRetroactive
        ),
        name: [mangledTypeName, protocolName, whereClause ?? mangledWhereClause, isRetroactive ? "(retroactive)" : nil].compactMap { $0 }.joined(separator: " "),
        kind: protocolName == nil ? .typeExtension : .conformanceExtension,
        members: members
    )
}

/// `TeaUI.SegmentedControl<StocksCore.ChartRange>`, as macOS 10.14.4 spells it
/// and as 10.14.3 does.
private let controlWithConformance = "5TeaUI16SegmentedControlCy10StocksCore10ChartRangeOAfA0cD11SegmentType0eB0yHCg_G"
private let control = "5TeaUI16SegmentedControlCy10StocksCore10ChartRangeOG"

/// `NewsFeed.ImageHeadlineViewLayout.chinRoundedCorners.getter`, of a type with
/// a conformance `NewsFeed` declares.
private let getterWithConformance = "_$s8NewsFeed23ImageHeadlineViewLayoutV18chinRoundedCorners11TeaTemplate0F4ItemCySo12UIRectCornerVAiE0F12ValueLiteralAAyHCg_Gvg"
private let getter = "_$s8NewsFeed23ImageHeadlineViewLayoutV18chinRoundedCorners11TeaTemplate0F4ItemCySo12UIRectCornerVGvg"

/// `Drawing.Canvas.fill(_: () -> ())`, whose closure may not escape, as Swift
/// 4.2 and later spell it; and as they do when it may, which is how the
/// compilers before spell both.
private let fill = "_$s7Drawing6CanvasV4fillyyyyXEF"
private let fillEscaping = "_$s7Drawing6CanvasV4fillyyyycF"

/// `Drawing.Canvas.fill(_: Set<Name>, _: () -> ())`: as Swift 5 spells it, and
/// without the conformance `Others` declares, which Swift 4.2 can leave out.
private let fillWithConformance = "_$s7Drawing6CanvasV4fillyyShyAA4NameVAFSH6OthersyHCg_G_yyXEtF"
private let fillWithoutConformance = "_$s7Drawing6CanvasV4fillyyShyAA4NameVG_yyXEtF"
/// As the compilers before 4.2 spell it.
private let fillOfSwift4_0 = "_$s7Drawing6CanvasV4fillyyShyAA4NameVG_yyctF"

private func method(_ mangledName: String) -> MemberRecord {
    MemberRecord(identityKey: .mangled(mangledName), payloadKey: .mangled(mangledName), kind: .function, signature: mangledName, isExported: true)
}

private func evolution(_ snapshots: [ABISnapshot]) throws -> ABIEvolution {
    try ABIEvolutionBuilder().evolution(
        of: snapshots.map { ABISnapshotDocument(snapshot: $0) },
        labels: snapshots.indices.map { "\($0 + 1).0" }
    )
}

/// The two-sided diff, checked against the evolution over the same two
/// versions: the same changes, and the same things left unobservable.
private func checkedDiff(old: ABISnapshot, new: ABISnapshot, sourceLocation: SourceLocation = #_sourceLocation) throws -> ABIDiff {
    let diff = ABIDiffer().diff(old: old, new: new)
    let lineages = try evolution([old, new]).allContainerLineages
    let containerChanges = diff.types + diff.protocols + diff.typeExtensions + diff.protocolExtensions + diff.typeAliasExtensions + diff.conformanceExtensions

    let changedContainers = containerChanges.filter { $0.status != .modified }.map { "\($0.key.sortKey) \($0.status)" }
    let containersWithEvents = lineages.flatMap { lineage in lineage.events.map { "\(lineage.key.sortKey) \($0.status)" } }
    #expect(changedContainers.sorted() == containersWithEvents.sorted(), sourceLocation: sourceLocation)

    let changedMembers = containerChanges.flatMap { change in change.memberChanges.map { "\(change.key.sortKey) \($0.key.sortKey) \($0.status)" } }
    let membersWithEvents = lineages.flatMap { lineage in
        lineage.memberLineages.flatMap { memberLineage in memberLineage.events.map { "\(lineage.key.sortKey) \(memberLineage.key.sortKey) \($0.status)" } }
    }
    #expect(changedMembers.sorted() == membersWithEvents.sorted(), sourceLocation: sourceLocation)

    let unobservableKeys = (diff.unobservableDeclarations ?? []).map(\.key.sortKey)
    let unobservableLineageKeys = lineages.filter { $0.presenceStates?.contains(.unobservable) == true }.map(\.key.sortKey)
        + lineages.flatMap(\.memberLineages).filter { $0.presenceStates?.contains(.unobservable) == true }.map(\.key.sortKey)
    #expect(unobservableKeys.sorted() == unobservableLineageKeys.sorted(), sourceLocation: sourceLocation)
    return diff
}

private func signatures(_ diff: ABIDiff) -> [String] {
    (diff.unobservableDeclarations ?? []).map(\.signature)
}

@Suite("A side that does not record a fact")
struct ABIUnrecordedFactsDiffTests {
    // MARK: Members of a container both sides have

    /// `kind` is the container the fact is about, `gained` what only the
    /// later version shows of it.
    @Test("What a container's members are is no change where a version does not record it", arguments: [
        (.conformanceWitnesses, .conformanceExtension, [member("encode"), member("description", kind: .variable)]),
        (.associatedTypeWitnesses, .conformanceExtension, [member("Element", kind: .associatedTypeWitness)]),
        (.protocolRequirements, .protocol, [member("draw"), member("Body", kind: .associatedType), member("pwtslot:8", kind: .protocolRequirement)]),
        (.virtualMethods, .type, [member("resume", isNamedOnlyByMethodDescriptor: true)]),
        (.methodOverrides, .type, [member("resume", isNamedOnlyByMethodDescriptor: true)]),
    ] as [(ABIUnrecordedFacts, ContainerKind, [MemberRecord])])
    func unrecordedMembers(unrecordedFacts: ABIUnrecordedFacts, kind: ContainerKind, gained: [MemberRecord]) throws {
        func snapshot(_ members: [MemberRecord], _ unrecordedFacts: ABIUnrecordedFacts = []) -> ABISnapshot {
            let containers = [container("Subject", kind: kind, members: members)]
            return switch kind {
            case .conformanceExtension: ABISnapshot(conformanceExtensions: containers, unrecordedFacts: unrecordedFacts)
            case .protocol: ABISnapshot(protocols: containers, unrecordedFacts: unrecordedFacts)
            default: ABISnapshot(types: containers, unrecordedFacts: unrecordedFacts)
            }
        }
        // Seen in the old version, the change of its payload is one.
        let old = member("known", payload: "1", kind: .variable)
        let new = member("known", payload: "2", kind: .variable)

        let gainedDiff = try checkedDiff(old: snapshot([old], unrecordedFacts), new: snapshot([new] + gained))
        let changes = (gainedDiff.types + gainedDiff.protocols + gainedDiff.conformanceExtensions).flatMap(\.memberChanges)
        #expect(changes.map(\.key) == [.printed("known")])
        #expect(changes.map(\.status) == [.modified])
        #expect(Set(signatures(gainedDiff)) == Set(gained.map(\.signature)))
        #expect(gainedDiff.unobservableDeclarations?.allSatisfy { $0.side == .old && $0.unrecordedFacts == unrecordedFacts } == true)

        let lostDiff = try checkedDiff(old: snapshot([old] + gained), new: snapshot([old], unrecordedFacts))
        #expect(lostDiff.isEmpty)
        #expect(!lostDiff.hasBreakingChange)

        let recordedDiff = try checkedDiff(old: snapshot([old]), new: snapshot([new] + gained))
        #expect((recordedDiff.types + recordedDiff.protocols + recordedDiff.conformanceExtensions).flatMap(\.memberChanges).count == 1 + gained.count)
        #expect(recordedDiff.unobservableDeclarations == nil)
    }

    @Test("A version without the types for associated types still shows the other members of a conformance")
    func membersBesideAssociatedTypes() throws {
        let diff = try checkedDiff(
            old: ABISnapshot(conformanceExtensions: [container("Canvas: Sequence", kind: .conformanceExtension)], unrecordedFacts: [.associatedTypeWitnesses]),
            new: ABISnapshot(conformanceExtensions: [
                container("Canvas: Sequence", kind: .conformanceExtension, members: [member("makeIterator"), member("Element", kind: .associatedTypeWitness)]),
            ])
        )
        #expect(diff.conformanceExtensions.flatMap(\.memberChanges).map(\.key) == [.printed("makeIterator")])
        #expect(signatures(diff) == [member("Element", kind: .associatedTypeWitness).signature])
    }

    @Test("A version without the members that implement a conformance still shows the types for associated types")
    func associatedTypesBesideMembers() throws {
        func sequence(_ members: [MemberRecord], _ unrecordedFacts: ABIUnrecordedFacts = []) -> ABISnapshot {
            ABISnapshot(conformanceExtensions: [container("Canvas: Sequence", kind: .conformanceExtension, members: members)], unrecordedFacts: unrecordedFacts)
        }
        let method = member("makeIterator")
        let element = member("Element", kind: .associatedTypeWitness)

        let gainedDiff = try checkedDiff(old: sequence([], [.conformanceWitnesses]), new: sequence([method, element]))
        #expect(gainedDiff.conformanceExtensions.flatMap(\.memberChanges).map(\.key) == [element.identityKey])
        #expect(gainedDiff.conformanceExtensions.flatMap(\.memberChanges).map(\.status) == [.added])
        #expect(signatures(gainedDiff) == [method.signature])

        let lostDiff = try checkedDiff(old: sequence([method, element]), new: sequence([], [.conformanceWitnesses]))
        #expect(lostDiff.conformanceExtensions.flatMap(\.memberChanges).map(\.key) == [element.identityKey])
        #expect(lostDiff.conformanceExtensions.flatMap(\.memberChanges).map(\.status) == [.removed])

        // Without either, each is missing for a reason of its own.
        let bothMissing = try checkedDiff(old: sequence([], [.conformanceWitnesses, .associatedTypeWitnesses]), new: sequence([method, element]))
        #expect(bothMissing.isEmpty)
        let missingDeclarations = bothMissing.unobservableDeclarations ?? []
        #expect(missingDeclarations.count == 2)
        #expect(missingDeclarations.first(where: { $0.signature == method.signature })?.unrecordedFacts == .conformanceWitnesses)
        #expect(missingDeclarations.first(where: { $0.signature == element.signature })?.unrecordedFacts == .associatedTypeWitnesses)
    }

    @Test("A fact costs only the containers it is about their members")
    func factsOfOtherContainers() throws {
        let everyMemberFact: ABIUnrecordedFacts = [.conformanceWitnesses, .protocolRequirements, .virtualMethods, .methodOverrides]
        let diff = try checkedDiff(
            old: ABISnapshot(types: [container("Canvas")], typeExtensions: [container("Swift.Int", kind: .typeExtension)], unrecordedFacts: everyMemberFact),
            new: ABISnapshot(
                types: [container("Canvas", members: [member("resume")])],
                typeExtensions: [container("Swift.Int", kind: .typeExtension, members: [member("scale")])]
            )
        )
        #expect(diff.types.flatMap(\.memberChanges).map(\.status) == [.added])
        #expect(diff.typeExtensions.flatMap(\.memberChanges).map(\.status) == [.added])
    }

    @Test("A conformance itself is recorded, so its coming and going is a change")
    func conformancesStayObservable() throws {
        let diff = try checkedDiff(
            old: ABISnapshot(unrecordedFacts: [.conformanceWitnesses]),
            new: ABISnapshot(conformanceExtensions: [container("Canvas: Equatable", kind: .conformanceExtension, members: [member("equals")])])
        )
        #expect(diff.conformanceExtensions.map(\.status) == [.added])
    }

    @Test("Facts no record holds change nothing", arguments: [ABIUnrecordedFacts.protocolConstraints, .superclasses])
    func factsNoRecordHolds(unrecordedFacts: ABIUnrecordedFacts) throws {
        let old = ABISnapshot(
            protocols: [container("Shape", kind: .protocol)],
            typeExtensions: [extensionContainer(of: "7Drawing5StoreV", whereClause: "A: P")]
        )
        let new = ABISnapshot(
            protocols: [container("Shape", kind: .protocol, members: [member("draw")])],
            typeExtensions: [extensionContainer(of: "7Drawing5StoreV", whereClause: "A: Q")]
        )
        var oldWithoutFacts = old
        oldWithoutFacts.unrecordedFacts = unrecordedFacts
        let diff = try checkedDiff(old: oldWithoutFacts, new: new)
        let recordedDiff = try checkedDiff(old: old, new: new)
        #expect(diff.protocols == recordedDiff.protocols)
        #expect(diff.typeExtensions == recordedDiff.typeExtensions)
        #expect(diff.typeExtensions.map(\.status).count == 2)
        #expect(unrecordedFacts.missingFromComparisons == nil)
        #expect(ABIDiffReporter().report(diff) == ABIDiffReporter().report(recordedDiff))
    }

    // MARK: Fields

    @Test("A type that is not recorded is not compared, and those beside it are")
    func fieldsWithoutTypes() throws {
        let old = ABISnapshot(types: [container("Canvas", members: [
            member("field:origin", payload: "suffix", kind: .field, hasUnrecordedType: true),
            member("field:size", payload: "Int", kind: .field),
            member("field:retired", payload: "suffix", kind: .field, hasUnrecordedType: true),
        ])], unrecordedFacts: [.fieldTypes])
        let new = ABISnapshot(types: [container("Canvas", members: [
            member("field:origin", payload: "Point", kind: .field),
            member("field:size", payload: "Double", kind: .field),
            member("field:fresh", payload: "Int", kind: .field),
        ])])
        let diff = try checkedDiff(old: old, new: new)
        // The names are recorded, so a field that is gone is gone.
        #expect(diff.types.flatMap(\.memberChanges).map { "\($0.key.sortKey) \($0.status)" } == [
            "1:field:fresh added", "1:field:retired removed", "1:field:size modified",
        ])
        #expect(diff.unobservableDeclarations == nil)
    }

    @Test("A case without its payload's type is compared by its tag alone", arguments: [
        ("tag:0|Point", false),
        ("tag:0|indirect|Point", false),
        ("tag:1|Point", true),
    ])
    func casesWithoutPayloadTypes(newPayload: String, isChange: Bool) throws {
        let old = ABISnapshot(types: [container("Shape", members: [
            member("case:circle", payload: "tag:0| with unmangled suffix \"\"", kind: .enumCase, hasUnrecordedType: true),
        ])], unrecordedFacts: [.fieldTypes])
        let diff = try checkedDiff(old: old, new: ABISnapshot(types: [container("Shape", members: [
            member("case:circle", payload: newPayload, kind: .enumCase),
        ])]))
        #expect(diff.isEmpty == !isChange)
    }

    @Test("The fields of a type that lists none are not observable, those of its neighbour are")
    func typesWithoutFields() throws {
        let diff = try checkedDiff(
            old: ABISnapshot(types: [container("Vector", hasUnrecordedFields: true), container("Point")], unrecordedFacts: [.fieldTypes]),
            new: ABISnapshot(types: [
                container("Vector", members: [member("field:x", kind: .field), member("case:zero", kind: .enumCase), member("length")]),
                container("Point", members: [member("field:x", kind: .field)]),
            ])
        )
        #expect(diff.types.flatMap(\.memberChanges).map(\.key) == [.printed("field:x"), .printed("length")])
        #expect(diff.types.map(\.name) == ["Point", "Vector"])
        #expect(Set(signatures(diff)) == ["field:x", "case:zero"])
    }

    // MARK: `where` clauses

    @Test("An extension that differs in its where clause alone is one extension, compared as such")
    func extensionsWithoutClauses() throws {
        let old = ABISnapshot(typeExtensions: [extensionContainer(of: "7Drawing5StoreV", members: [member("first"), member("retired")])])
        let new = ABISnapshot(typeExtensions: [extensionContainer(of: "7Drawing5StoreV", whereClause: "A: P", members: [member("first"), member("fresh")])])
        var oldWithoutClauses = old
        oldWithoutClauses.unrecordedFacts = [.genericRequirements]

        let diff = try checkedDiff(old: oldWithoutClauses, new: new)
        #expect(diff.typeExtensions.map(\.status) == [.modified])
        #expect(diff.typeExtensions.flatMap(\.memberChanges).map { "\($0.key.sortKey) \($0.status)" } == ["1:fresh added", "1:retired removed"])

        #expect(try checkedDiff(old: old, new: new).typeExtensions.count == 2)
    }

    /// `extension Array where Element == Int { struct Cursor {} }`, and
    /// without its clause.
    @Test("A type declared in a constrained extension is the same without the clause, and its conformances with it")
    func typesInExtensionsWithoutClauses() throws {
        let constrainedCursor = "Sa7DrawingSiRszlE6CursorV", cursor = "Sa7DrawingE6CursorV"
        let old = ABISnapshot(
            types: [typeContainer(cursor), typeContainer("7Drawing5StoreV")],
            conformanceExtensions: [extensionContainer(of: cursor, protocolName: "SQ", members: [member("equals")])]
        )
        let new = ABISnapshot(
            types: [typeContainer(constrainedCursor)],
            conformanceExtensions: [extensionContainer(of: constrainedCursor, protocolName: "SQ", members: [member("equals")])]
        )
        var oldWithoutClauses = old
        oldWithoutClauses.unrecordedFacts = [.genericRequirements]

        let diff = try checkedDiff(old: oldWithoutClauses, new: new)
        #expect(diff.types.map(\.key) == [.mangled("7Drawing5StoreV")])
        #expect(diff.conformanceExtensions.isEmpty)
        #expect(diff.unobservableDeclarations == nil)

        let recordedDiff = try checkedDiff(old: old, new: new)
        #expect(recordedDiff.types.count == 3)
        #expect(recordedDiff.conformanceExtensions.count == 2)
    }

    @Test("Several extensions that differ in the clause alone cannot be told apart, and none is reported gone")
    func ambiguousExtensionsWithoutClauses() throws {
        let diff = try checkedDiff(
            old: ABISnapshot(typeExtensions: [extensionContainer(of: "7Drawing5StoreV")], unrecordedFacts: [.genericRequirements]),
            new: ABISnapshot(typeExtensions: [
                extensionContainer(of: "7Drawing5StoreV", whereClause: "A: P"),
                extensionContainer(of: "7Drawing5StoreV", whereClause: "A: Q"),
                extensionContainer(of: "7Drawing5PointV"),
            ])
        )
        #expect(diff.typeExtensions.map(\.name) == ["7Drawing5PointV"])
        #expect(diff.unobservableDeclarations?.map(\.side) == [.new, .old, .old])
    }

    /// `extension Array where …`, with what the clause asks of `Element` as a
    /// mangled generic signature.
    private enum ArrayClause: String {
        case equatable = "SQRzl"
        case hashable = "SHRzl"
        case comparable = "SLRzl"
        case equatableAndComparable = "SQRzSLRzl"
        case hashableAndComparable = "SHRzSLRzl"

        /// A `struct Cursor` declared in the extension.
        var cursor: String {
            "Sa7Drawing\(rawValue)E6CursorV"
        }
    }

    /// What a version has when it declares `extension Array where … { struct
    /// Cursor: Equatable {} }` for each of the clauses: the extension, the type
    /// and its conformance.
    private func arrayExtensions(_ clauses: [ArrayClause], unrecordedFacts: ABIUnrecordedFacts = []) -> ABISnapshot {
        ABISnapshot(
            types: clauses.map { typeContainer($0.cursor) },
            typeExtensions: clauses.map { extensionContainer(of: "Sa", mangledWhereClause: $0.rawValue) },
            conformanceExtensions: clauses.map { extensionContainer(of: $0.cursor, protocolName: "SQ") },
            unrecordedFacts: unrecordedFacts
        )
    }

    private func checkArrayExtensions(_ diff: ABIDiff, added: [ArrayClause], removed: [ArrayClause], sourceLocation: SourceLocation = #_sourceLocation) {
        let changesAndNames: [([ContainerChange], (ArrayClause) -> String)] = [
            (diff.types, { $0.cursor }),
            (diff.typeExtensions, { "Sa \($0.rawValue)" }),
            (diff.conformanceExtensions, { "\($0.cursor) SQ" }),
        ]
        for (changes, name) in changesAndNames {
            #expect(Set(changes.filter { $0.status == .added }.map(\.name)) == Set(added.map(name)), sourceLocation: sourceLocation)
            #expect(Set(changes.filter { $0.status == .removed }.map(\.name)) == Set(removed.map(name)), sourceLocation: sourceLocation)
            #expect(changes.count == added.count + removed.count, sourceLocation: sourceLocation)
        }
        #expect(diff.unobservableDeclarations == nil, sourceLocation: sourceLocation)
    }

    @Test("An extension with another clause than the one both versions have was added, though one of them does not record every clause", arguments: [true, false])
    func newClauseBesideCommonOne(isOldVersionIncomplete: Bool) throws {
        let diff = try checkedDiff(
            old: arrayExtensions([.equatable], unrecordedFacts: isOldVersionIncomplete ? [.genericRequirements] : []),
            new: arrayExtensions([.equatable, .hashable], unrecordedFacts: isOldVersionIncomplete ? [] : [.genericRequirements])
        )
        checkArrayExtensions(diff, added: [.hashable], removed: [])
    }

    @Test("A changed clause is a change, though one version does not record every clause", arguments: [true, false])
    func changedClause(isOldVersionIncomplete: Bool) throws {
        let diff = try checkedDiff(
            old: arrayExtensions([.equatable], unrecordedFacts: isOldVersionIncomplete ? [.genericRequirements] : []),
            new: arrayExtensions([.hashable], unrecordedFacts: isOldVersionIncomplete ? [] : [.genericRequirements])
        )
        checkArrayExtensions(diff, added: [.hashable], removed: [.equatable])
    }

    @Test("A clause that asks for more than the other version's, which records all of it, is another clause")
    func clauseWithConstraintsOfItsOwn() throws {
        let diff = try checkedDiff(
            old: arrayExtensions([.equatableAndComparable], unrecordedFacts: [.genericRequirements]),
            new: arrayExtensions([.equatable])
        )
        checkArrayExtensions(diff, added: [.equatable], removed: [.equatableAndComparable])
    }

    @Test("An extension that lacks a part of its clause is the one with the rest of it")
    func partlyRecordedClauses() throws {
        // Without the constraints that are there, neither could be told.
        let diff = try checkedDiff(
            old: arrayExtensions([.equatable, .hashable], unrecordedFacts: [.genericRequirements]),
            new: arrayExtensions([.equatableAndComparable, .hashableAndComparable])
        )
        checkArrayExtensions(diff, added: [], removed: [])
    }

    @Test("Where several may lack the same part of a clause, none is reported gone")
    func ambiguousPartlyRecordedClauses() throws {
        let diff = try checkedDiff(
            old: ABISnapshot(typeExtensions: [
                extensionContainer(of: "Sa", mangledWhereClause: ArrayClause.equatable.rawValue),
                extensionContainer(of: "Sa", mangledWhereClause: ArrayClause.comparable.rawValue),
                extensionContainer(of: "Sa", mangledWhereClause: ArrayClause.hashable.rawValue),
            ], unrecordedFacts: [.genericRequirements]),
            new: ABISnapshot(typeExtensions: [extensionContainer(of: "Sa", mangledWhereClause: ArrayClause.equatableAndComparable.rawValue)])
        )
        // Only the third can be none of the new version's.
        #expect(diff.typeExtensions.map(\.name) == ["Sa SHRzl"])
        #expect(diff.typeExtensions.map(\.status) == [.removed])
        #expect(diff.unobservableDeclarations?.map(\.side).sorted { $0.rawValue < $1.rawValue } == [.new, .new, .old])
    }

    // MARK: Retroactive conformances

    /// `NSAttributedStringKey: Hashable`, with a compiler that takes it for
    /// retroactive and one that does not.
    private func hashableKey(isRetroactive: Bool, members: [MemberRecord] = []) -> ContainerSnapshot {
        extensionContainer(of: "So21NSAttributedStringKeya", protocolName: "SH", isRetroactive: isRetroactive, members: members)
    }

    @Test("A conformance that is retroactive to one side alone is one conformance, compared as such", arguments: [true, false])
    func conformancesWithoutRetroactiveMark(isOldVersionIncomplete: Bool) throws {
        func diff(oldMembers: [MemberRecord], newMembers: [MemberRecord], _ unrecordedFacts: ABIUnrecordedFacts) throws -> ABIDiff {
            try checkedDiff(
                old: ABISnapshot(
                    conformanceExtensions: [hashableKey(isRetroactive: !isOldVersionIncomplete, members: oldMembers)],
                    unrecordedFacts: isOldVersionIncomplete ? unrecordedFacts : []
                ),
                new: ABISnapshot(
                    conformanceExtensions: [hashableKey(isRetroactive: isOldVersionIncomplete, members: newMembers)],
                    unrecordedFacts: isOldVersionIncomplete ? [] : unrecordedFacts
                )
            )
        }
        let unchangedDiff = try diff(oldMembers: [member("hash")], newMembers: [member("hash")], .retroactiveConformances)
        #expect(unchangedDiff.isEmpty)
        #expect(unchangedDiff.unobservableDeclarations == nil)

        // It goes by the key and the name of the side that says.
        let changedDiff = try diff(oldMembers: [member("hash")], newMembers: [member("hash"), member("rawValue")], .retroactiveConformances)
        #expect(changedDiff.conformanceExtensions.map(\.status) == [.modified])
        #expect(changedDiff.conformanceExtensions.map(\.key) == [hashableKey(isRetroactive: true).key])
        #expect(changedDiff.conformanceExtensions.map(\.name) == [hashableKey(isRetroactive: true).name])
        #expect(changedDiff.conformanceExtensions.flatMap(\.memberChanges).map(\.key) == [.printed("rawValue")])

        #expect(try Set(diff(oldMembers: [], newMembers: [], []).conformanceExtensions.map(\.status)) == [.added, .removed])
    }

    @Test("A retroactive conformance only one side has is a change", arguments: [.retroactiveConformances, [.retroactiveConformances, .genericRequirements]] as [ABIUnrecordedFacts])
    func retroactiveConformancesOfOneSide(unrecordedFacts: ABIUnrecordedFacts) throws {
        let diff = try checkedDiff(
            old: ABISnapshot(conformanceExtensions: [
                extensionContainer(of: "7Drawing5StoreV", protocolName: "SQ", isRetroactive: true),
                extensionContainer(of: "7Drawing5PointV", protocolName: "SQ", isRetroactive: true),
            ], unrecordedFacts: unrecordedFacts),
            new: ABISnapshot(conformanceExtensions: [
                // The same with a mark, another protocol, and another type.
                extensionContainer(of: "7Drawing5StoreV", protocolName: "SQ", isRetroactive: true),
                extensionContainer(of: "7Drawing5StoreV", protocolName: "SH", isRetroactive: true),
                extensionContainer(of: "7Drawing5ShapeV", protocolName: "SQ", isRetroactive: true),
            ])
        )
        #expect(diff.conformanceExtensions.map { "\($0.name) \($0.status)" }.sorted() == [
            "7Drawing5PointV SQ (retroactive) removed",
            "7Drawing5ShapeV SQ (retroactive) added",
            "7Drawing5StoreV SH (retroactive) added",
        ])
        #expect(diff.unobservableDeclarations == nil)
    }

    @Test("A conformance can lack both its clause and the mark; a clause both sides have still tells two apart")
    func conformancesWithoutClausesAndRetroactiveMarks() throws {
        func store(_ mangledWhereClause: String?, isRetroactive: Bool, _ unrecordedFacts: ABIUnrecordedFacts = []) -> ABISnapshot {
            ABISnapshot(
                conformanceExtensions: [extensionContainer(of: "Sa", protocolName: "SQ", mangledWhereClause: mangledWhereClause, isRetroactive: isRetroactive)],
                unrecordedFacts: unrecordedFacts
            )
        }
        let current = store("SQRzSLRzl", isRetroactive: true)
        for mangledWhereClause in [nil, "SQRzl", "SQRzSLRzl"] {
            #expect(try checkedDiff(old: store(mangledWhereClause, isRetroactive: false, [.genericRequirements, .retroactiveConformances]), new: current).isEmpty)
        }
        #expect(try checkedDiff(old: store("SHRzl", isRetroactive: false, [.genericRequirements, .retroactiveConformances]), new: current).conformanceExtensions.count == 2)
        #expect(try checkedDiff(old: store("SQRzl", isRetroactive: false, .retroactiveConformances), new: current).conformanceExtensions.count == 2)
    }

    @Test("A name is compared without the retroactive conformances it spells", arguments: [
        (controlWithConformance, control),
        ("Say\(controlWithConformance)G", "Say\(control)G"),
        (getterWithConformance, getter),
        (control, control),
        (getter, getter),
        // The letters alone are no conformance.
        ("7Drawing3HCgV", "7Drawing3HCgV"),
    ])
    func namesWithoutRetroactiveConformances(mangledName: String, expectedMangledName: String) {
        #expect(ABIKey.mangled(mangledName).without(.retroactiveConformances) == .mangled(expectedMangledName))
    }

    private func typed(_ identity: String, _ mangledTypeName: String) -> MemberRecord {
        MemberRecord(identityKey: .printed(identity), payloadKey: .mangled(mangledTypeName), kind: .field, signature: identity)
    }

    @Test("A stored property whose type differs in a retroactive conformance alone has not changed", arguments: [true, false])
    func fieldsWithRetroactiveConformances(isOldVersionIncomplete: Bool) throws {
        func diff(_ oldTypeName: String, _ newTypeName: String, _ unrecordedFacts: ABIUnrecordedFacts = .retroactiveConformances) throws -> ABIDiff {
            try checkedDiff(
                old: ABISnapshot(types: [container("Picker", members: [typed("field:control", oldTypeName)])], unrecordedFacts: isOldVersionIncomplete ? unrecordedFacts : []),
                new: ABISnapshot(types: [container("Picker", members: [typed("field:control", newTypeName)])], unrecordedFacts: isOldVersionIncomplete ? [] : unrecordedFacts)
            )
        }
        #expect(try diff(control, controlWithConformance).isEmpty)
        #expect(try diff(controlWithConformance, control).isEmpty)
        // An optional one is another type, and between versions that say which
        // conformances are retroactive so is this one.
        #expect(try diff(control, controlWithConformance + "Sg").types.flatMap(\.memberChanges).map(\.status) == [.modified])
        #expect(try diff(control, controlWithConformance, []).types.flatMap(\.memberChanges).map(\.status) == [.modified])
    }

    /// `StocksCore.HeadlineCondition.hasNoThumbnail` of macOS 10.14.4: the same
    /// text, but the cases before it are others.
    @Test("A case with another number has changed, whatever else the version does not say")
    func casesWithOtherNumbers() throws {
        func condition(_ payload: String, _ unrecordedFacts: ABIUnrecordedFacts = []) -> ABISnapshot {
            ABISnapshot(types: [container("Condition", members: [member("case:hasNoThumbnail", payload: payload, kind: .enumCase)])], unrecordedFacts: unrecordedFacts)
        }
        let diff = try checkedDiff(old: condition("tag:3|", .retroactiveConformances), new: condition("tag:4|"))
        #expect(diff.types.flatMap(\.memberChanges).map(\.status) == [.modified])
    }

    private func property(_ mangledName: String, accessors: String = "get") -> MemberRecord {
        MemberRecord(
            identityKey: .mangled(mangledName),
            payloadKey: .printed(ABIKey.mangled(mangledName).sortKey + "|acc:" + accessors),
            kind: .variable,
            signature: "chinRoundedCorners",
            isExported: true
        )
    }

    @Test("A member whose name differs in a retroactive conformance alone is one member", arguments: [true, false])
    func membersWithRetroactiveConformances(isOldVersionIncomplete: Bool) throws {
        func diff(_ old: MemberRecord, _ new: MemberRecord, _ unrecordedFacts: ABIUnrecordedFacts = .retroactiveConformances) throws -> ABIDiff {
            try checkedDiff(
                old: ABISnapshot(types: [container("Layout", members: [old])], unrecordedFacts: isOldVersionIncomplete ? unrecordedFacts : []),
                new: ABISnapshot(types: [container("Layout", members: [new])], unrecordedFacts: isOldVersionIncomplete ? [] : unrecordedFacts)
            )
        }
        let old = property(isOldVersionIncomplete ? getter : getterWithConformance)
        let new = property(isOldVersionIncomplete ? getterWithConformance : getter)
        #expect(try diff(old, new).isEmpty)
        #expect(try Set(diff(old, new, []).types.flatMap(\.memberChanges).map(\.status)) == [.added, .removed])

        let settable = property(isOldVersionIncomplete ? getterWithConformance : getter, accessors: "get,set")
        let changes = try diff(old, settable).types.flatMap(\.memberChanges)
        #expect(changes.map(\.status) == [.modified])
        #expect(changes.map(\.key) == [.mangled(getterWithConformance)])
    }

    // MARK: Closures that may escape

    @Test("A name is compared without what a version does not record of it, and with the rest", arguments: [
        (fill, .escapingClosures, fillEscaping),
        (fillEscaping, .escapingClosures, fillEscaping),
        // An autoclosure.
        ("_$s7Drawing6CanvasV4fillyyyyXAF", .escapingClosures, "_$s7Drawing6CanvasV4fillyyyyXKF"),
        ("_$s7Drawing6CanvasV4fillyyyyXKF", .escapingClosures, "_$s7Drawing6CanvasV4fillyyyyXKF"),
        // A type: a function that takes one.
        ("yyyXEc", .escapingClosures, "yyycc"),
        (fillWithConformance, .retroactiveConformances, fillWithoutConformance),
        (fillWithConformance, ABIUnrecordedFacts([.retroactiveConformances, .escapingClosures]), fillOfSwift4_0),
        (fillWithoutConformance, .escapingClosures, fillOfSwift4_0),
        // The letters alone are no closure.
        ("7Drawing4XEXAV", .escapingClosures, "7Drawing4XEXAV"),
        // Nothing a name spells.
        (fill, .fieldTypes, fill),
        (fill, ABIUnrecordedFacts(), fill),
    ] as [(String, ABIUnrecordedFacts, String)])
    func namesWithoutUnrecordedFacts(mangledName: String, unrecordedFacts: ABIUnrecordedFacts, expectedMangledName: String) {
        #expect(ABIKey.mangled(mangledName).without(unrecordedFacts) == .mangled(expectedMangledName))
    }

    /// A diff of `Canvas` where one side does not record `unrecordedFacts`.
    private func canvasDiff(
        incomplete: [MemberRecord],
        complete: [MemberRecord],
        _ unrecordedFacts: ABIUnrecordedFacts,
        isOldVersionIncomplete: Bool,
        sourceLocation: SourceLocation = #_sourceLocation
    ) throws -> ABIDiff {
        let incompleteVersion = ABISnapshot(types: [container("Canvas", members: incomplete)], unrecordedFacts: unrecordedFacts)
        let completeVersion = ABISnapshot(types: [container("Canvas", members: complete)])
        return try checkedDiff(
            old: isOldVersionIncomplete ? incompleteVersion : completeVersion,
            new: isOldVersionIncomplete ? completeVersion : incompleteVersion,
            sourceLocation: sourceLocation
        )
    }

    private func memberStatuses(_ diff: ABIDiff) -> [ChangeStatus] {
        diff.types.flatMap(\.memberChanges).map(\.status)
    }

    @Test("A member that differs in whether a closure may escape is one member where a version does not record that", arguments: [true, false])
    func membersWithClosures(isOldVersionIncomplete: Bool) throws {
        func diff(_ incomplete: String, _ complete: String, _ unrecordedFacts: ABIUnrecordedFacts) throws -> ABIDiff {
            try canvasDiff(incomplete: [method(incomplete)], complete: [method(complete)], unrecordedFacts, isOldVersionIncomplete: isOldVersionIncomplete)
        }
        for completeName in [fill, fillEscaping] {
            let unchangedDiff = try diff(fillEscaping, completeName, .escapingClosures)
            #expect(unchangedDiff.isEmpty)
            #expect(unchangedDiff.unobservableDeclarations == nil)
        }

        // Swift 4.2 records it, whatever else it does not.
        for unrecordedFacts in [[], .retroactiveConformances] as [ABIUnrecordedFacts] {
            #expect(try Set(memberStatuses(diff(fillEscaping, fill, unrecordedFacts))) == [.added, .removed])
        }

        // Both differences at once, each only where it is not recorded.
        #expect(try diff(fillOfSwift4_0, fillWithConformance, [.retroactiveConformances, .escapingClosures]).isEmpty)
        #expect(try diff(fillWithoutConformance, fillWithConformance, .retroactiveConformances).isEmpty)
        for unrecordedFacts in [.retroactiveConformances, .escapingClosures] as [ABIUnrecordedFacts] {
            #expect(try Set(memberStatuses(diff(fillOfSwift4_0, fillWithConformance, unrecordedFacts))) == [.added, .removed])
        }

        // Something else differs as well.
        #expect(try Set(memberStatuses(diff(fillEscaping, fillWithoutConformance, .escapingClosures))) == [.added, .removed])
    }

    @Test("A property or a field with a closure in its type is compared as the rest of it says", arguments: [true, false])
    func typesWithClosures(isOldVersionIncomplete: Bool) throws {
        let handler = "_$s7Drawing6CanvasV7handleryyyyXEcvg"
        let handlerEscaping = "_$s7Drawing6CanvasV7handleryyyyccvg"
        func diff(_ incomplete: MemberRecord, _ complete: MemberRecord, _ unrecordedFacts: ABIUnrecordedFacts = .escapingClosures) throws -> ABIDiff {
            try canvasDiff(incomplete: [incomplete], complete: [complete], unrecordedFacts, isOldVersionIncomplete: isOldVersionIncomplete)
        }
        #expect(try diff(property(handlerEscaping), property(handler)).isEmpty)
        #expect(try memberStatuses(diff(property(handlerEscaping), property(handler, accessors: "get,set"))) == [.modified])

        #expect(try diff(typed("field:handler", "yyycc"), typed("field:handler", "yyyXEc")).isEmpty)
        #expect(try memberStatuses(diff(typed("field:handler", "yyycc"), typed("field:handler", "yyyXEcSg"))) == [.modified])
        #expect(try memberStatuses(diff(typed("field:handler", "yyycc"), typed("field:handler", "yyyXEc"), .retroactiveConformances)) == [.modified])
    }

    /// Nothing tells which of the two the other side has, though one of them is
    /// spelled like it.
    @Test("Of two members that differ in whether a closure may escape, neither is taken for the one of a version that does not say", arguments: [true, false])
    func overloadsWithClosures(isOldVersionIncomplete: Bool) throws {
        let overloads = [property("_$s7Drawing6CanvasVyS2iyXEcig"), property("_$s7Drawing6CanvasVyS2iyccig", accessors: "get,set")]
        let oldSubscript = property("_$s7Drawing6CanvasVyS2iyccig")
        let ambiguousDiff = try canvasDiff(incomplete: [oldSubscript, method(fillEscaping)], complete: overloads + [method(fill)], .escapingClosures, isOldVersionIncomplete: isOldVersionIncomplete)
        #expect(ambiguousDiff.isEmpty)
        let unobservableDeclarations = try #require(ambiguousDiff.unobservableDeclarations)
        #expect(Set(unobservableDeclarations.map(\.key)) == Set(overloads.map(\.identityKey)))
        #expect(unobservableDeclarations.map(\.side) == Array(repeating: isOldVersionIncomplete ? .old : .new, count: 2))
        #expect(unobservableDeclarations.map(\.unrecordedFacts) == Array(repeating: .escapingClosures, count: 2))

        // A version that says has them apart.
        let changes = try canvasDiff(incomplete: [oldSubscript], complete: overloads, .retroactiveConformances, isOldVersionIncomplete: isOldVersionIncomplete).types.flatMap(\.memberChanges)
        #expect(changes.contains { $0.status == .modified })
        #expect(changes.count == 2)
    }

    @Test("A global function is matched as a member is")
    func globalsWithClosures() throws {
        let withClosure = "_$s10ObjectiveC15autoreleasepool8invokingxxyKXE_tKlF"
        let withEscapingClosure = "_$s10ObjectiveC15autoreleasepool8invokingxxyKc_tKlF"
        let old = ABISnapshot(globalFunctions: [method(withEscapingClosure)], unrecordedFacts: .escapingClosures)
        #expect(ABIDiffer().diff(old: old, new: ABISnapshot(globalFunctions: [method(withClosure)])).isEmpty)
        #expect(try evolution([old, ABISnapshot(globalFunctions: [method(withClosure)])]).isEmpty)
    }

    @Test("The diff report says that closures are compared without it, and what cannot be told for want of it")
    func reportOfClosures() throws {
        let diff = try canvasDiff(incomplete: [method(fillEscaping)], complete: [method(fill), method(fillEscaping)], [.retroactiveConformances, .escapingClosures], isOldVersionIncomplete: true)
        #expect(ABIDiffReporter().report(diff) == """
        No ABI changes.

        The Swift metadata of the old side does not record which conformances Swift 5 counts as retroactive or which closures may escape; a difference that comes from that alone is not a change.

        Not observable on the old side — its Swift metadata does not record which conformances Swift 5 counts as retroactive or which closures may escape, so these are neither removed nor added:
          \(fill)
          \(fillEscaping)
        """)
    }

    // MARK: Requirements without names

    /// Refines a protocol, and requires `draw()` and `color` with a getter and
    /// a setter: without the names, and with them.
    private static let unnamedRequirements = [slot(8, "baseProtocol"), slot(16), slot(24, "getter"), slot(32, "setter")]
    private static let namedMembers = [member("draw"), member("color", kind: .variable)]
    private static let namedRequirements = [
        NamedRequirement(pwtOffset: 8),
        NamedRequirement(pwtOffset: 16, memberKey: .printed("draw")),
        NamedRequirement(pwtOffset: 24, memberKey: .printed("color")),
        NamedRequirement(pwtOffset: 32, memberKey: .printed("color")),
    ]

    @Test("Requirements with a name on one side and none on the other are in the same places, so none has gone or come", arguments: [true, false])
    func requirementsWithoutNames(isOldVersionIncomplete: Bool) throws {
        func diff(_ unrecordedFacts: ABIUnrecordedFacts) throws -> ABIDiff {
            let unnamed = ABISnapshot(protocols: [protocolContainer(members: Self.unnamedRequirements)], unrecordedFacts: unrecordedFacts)
            let named = ABISnapshot(protocols: [protocolContainer(members: Self.namedMembers, named: Self.namedRequirements)])
            return try checkedDiff(old: isOldVersionIncomplete ? unnamed : named, new: isOldVersionIncomplete ? named : unnamed)
        }
        let incompleteDiff = try diff(.requirementNames)
        #expect(incompleteDiff.isEmpty)
        #expect(!incompleteDiff.hasBreakingChange)
        let unobservableDeclarations = try #require(incompleteDiff.unobservableDeclarations)
        #expect(unobservableDeclarations.allSatisfy { $0.unrecordedFacts == .requirementNames })
        let sideWithNames: UnobservableDeclaration.Side = isOldVersionIncomplete ? .new : .old
        #expect(Set(unobservableDeclarations.filter { $0.side == sideWithNames }.map(\.key)) == Set(Self.unnamedRequirements.map(\.identityKey)))
        #expect(Set(unobservableDeclarations.filter { $0.side != sideWithNames }.map(\.key)) == [.printed("draw"), .printed("color")])

        // Two later versions, one of them stripped, are compared as before.
        let recordedDiff = try diff([])
        #expect(recordedDiff.protocols.flatMap(\.memberChanges).count == 6)
        #expect(recordedDiff.unobservableDeclarations == nil)
    }

    @Test("A requirement in a place the other side's witness table does not have is a change")
    func requirementsInOtherPlaces() throws {
        let lostDiff = try checkedDiff(
            old: ABISnapshot(protocols: [protocolContainer(members: [slot(8), slot(16)])], unrecordedFacts: .requirementNames),
            new: ABISnapshot(protocols: [protocolContainer(members: [member("draw")], named: [NamedRequirement(pwtOffset: 8, memberKey: .printed("draw"))])])
        )
        #expect(lostDiff.protocols.flatMap(\.memberChanges).map { "\($0.key.sortKey) \($0.status)" } == ["1:pwtslot:16 removed"])
        #expect(Set(signatures(lostDiff)) == [slot(8).signature, "draw"])

        let gainedDiff = try checkedDiff(
            old: ABISnapshot(protocols: [protocolContainer(members: [slot(8)])], unrecordedFacts: .requirementNames),
            new: ABISnapshot(protocols: [protocolContainer(members: [member("draw"), member("fill")], named: [
                NamedRequirement(pwtOffset: 8, memberKey: .printed("draw")),
                NamedRequirement(pwtOffset: 16, memberKey: .printed("fill")),
            ])])
        )
        #expect(gainedDiff.protocols.flatMap(\.memberChanges).map { "\($0.key.sortKey) \($0.status)" } == ["1:fill added"])
        #expect(Set(signatures(gainedDiff)) == [slot(8).signature, "draw"])
    }

    /// `StocksUI.TickerBlueprintModifierFactoryType` from macOS 10.14.3 to
    /// 10.14.4.
    @Test("A requirement without a name on both sides that is of another kind has changed")
    func requirementsOfOtherKinds() throws {
        let diff = try checkedDiff(
            old: ABISnapshot(protocols: [protocolContainer(members: [slot(8, "associatedTypeAccessFunction")])], unrecordedFacts: .requirementNames),
            new: ABISnapshot(protocols: [protocolContainer(members: [slot(8, "associatedConformanceAccessFunction")])])
        )
        #expect(diff.protocols.flatMap(\.memberChanges).map(\.status) == [.modified])
        #expect(diff.unobservableDeclarations == nil)
    }

    @Test("A requirement with a name on both sides is told by it, wherever it is")
    func requirementsWithNames() throws {
        func sketch(_ memberName: String, _ unrecordedFacts: ABIUnrecordedFacts = []) -> ABISnapshot {
            ABISnapshot(
                protocols: [protocolContainer(members: [member(memberName)], named: [NamedRequirement(pwtOffset: 8, memberKey: .printed(memberName))])],
                unrecordedFacts: unrecordedFacts
            )
        }
        let diff = try checkedDiff(old: sketch("draw", .requirementNames), new: sketch("fill"))
        #expect(diff.protocols.flatMap(\.memberChanges).map { "\($0.key.sortKey) \($0.status)" } == ["1:draw removed", "1:fill added"])
        #expect(diff.unobservableDeclarations == nil)
    }

    // MARK: Private types without surroundings

    /// `Tea.(CodingKeys in $1a2b3c)`, and `Tea.Seal.(CodingKeys in _0123…)`.
    private static let codingKeysByPosition = "3Tea10CodingKeys7$1a2b3cLLO"
    private static let codingKeysOfSeal = "3Tea4SealV10CodingKeys33_0123456789ABCDEF0123456789ABCDEFLLO"

    @Test("A private type named by its position may be any type of its name, and its conformances go with it", arguments: [true, false])
    func typesNamedByPosition(isInOldVersion: Bool) throws {
        let unplaced = ABISnapshot(
            types: [typeContainer(Self.codingKeysByPosition, members: [member("case:name", kind: .enumCase)])],
            conformanceExtensions: [extensionContainer(of: Self.codingKeysByPosition, protocolName: "SQ", members: [member("equals")])],
            unrecordedFacts: [.enclosingTypes]
        )
        let placed = ABISnapshot(
            types: [typeContainer(Self.codingKeysOfSeal, members: [member("case:name", kind: .enumCase)])],
            conformanceExtensions: [extensionContainer(of: Self.codingKeysOfSeal, protocolName: "SQ", members: [member("equals")])]
        )
        let diff = try checkedDiff(old: isInOldVersion ? unplaced : placed, new: isInOldVersion ? placed : unplaced)
        #expect(diff.isEmpty)
        #expect(Set(diff.unobservableDeclarations?.map(\.key) ?? []) == [.mangled(Self.codingKeysByPosition), .mangled(Self.codingKeysOfSeal)])
        #expect(diff.unobservableDeclarations?.allSatisfy { $0.unrecordedFacts == .enclosingTypes } == true)
    }

    @Test("Without a type of its module, name and kind, a type named by its position is a change", arguments: [
        "3Tea4SealV",
        // Of another module, of another name and of another kind.
        "3Pot4SealV10CodingKeys33_0123456789ABCDEF0123456789ABCDEFLLO",
        "3Tea4SealV12CodingValues33_0123456789ABCDEF0123456789ABCDEFLLO",
        "3Tea4SealV10CodingKeys33_0123456789ABCDEF0123456789ABCDEFLLV",
    ])
    func typesNamedByPositionWithoutCounterparts(otherType: String) throws {
        let diff = try checkedDiff(
            old: ABISnapshot(
                types: [typeContainer(Self.codingKeysByPosition)],
                conformanceExtensions: [extensionContainer(of: Self.codingKeysByPosition, protocolName: "SQ")],
                unrecordedFacts: [.enclosingTypes]
            ),
            new: ABISnapshot(types: [typeContainer(otherType)])
        )
        #expect(Set(diff.types.map(\.status)) == [.added, .removed])
        #expect(diff.conformanceExtensions.map(\.status) == [.removed])
        #expect(diff.unobservableDeclarations == nil)
    }

    @Test("Where every version records what its types are declared in, a type named by its position is compared as before")
    func positionNamesOfRecordedTypes() throws {
        let diff = try checkedDiff(old: ABISnapshot(types: [typeContainer(Self.codingKeysByPosition)]), new: ABISnapshot(types: [typeContainer(Self.codingKeysOfSeal)]))
        #expect(Set(diff.types.map(\.status)) == [.added, .removed])
        #expect(diff.unobservableDeclarations == nil)
    }

    // MARK: Reports

    @Test("The diff report says what a side does not record, and of each thing it cannot show why")
    func report() throws {
        let old = ABISnapshot(
            types: [container("Vector", hasUnrecordedFields: true)],
            conformanceExtensions: [container("Vector: Equatable", kind: .conformanceExtension)],
            hasLocalSwiftSymbols: false,
            unrecordedFacts: [.conformanceWitnesses, .fieldTypes, .protocolConstraints]
        )
        let hiddenFunction = member("rotate").withIsExported(false)
        let new = ABISnapshot(
            types: [container("Vector", members: [member("field:x", kind: .field), hiddenFunction])],
            conformanceExtensions: [container("Vector: Equatable", kind: .conformanceExtension, members: [member("equals")])]
        )
        #expect(ABIDiffReporter().report(try checkedDiff(old: old, new: new)) == """
        No ABI changes.

        The Swift metadata of the old side does not record some stored properties, enum cases and their types or which members implement a conformance; a difference that comes from that alone is not a change.

        Not observable on the old side — its Swift metadata does not record some stored properties, enum cases and their types, so these are neither removed nor added:
          field:x

        Not observable on the old side — it carries no local Swift symbols, so these are neither removed nor added:
          rotate

        Not observable on the old side — its Swift metadata does not record which members implement a conformance, so these are neither removed nor added:
          equals
        """)
    }

    @Test("The diff report says what conformances and requirements are compared without")
    func reportOfRequirements() throws {
        let diff = try checkedDiff(
            old: ABISnapshot(
                protocols: [protocolContainer(members: [slot(8, "baseProtocol")])],
                conformanceExtensions: [hashableKey(isRetroactive: false)],
                unrecordedFacts: [.requirementNames, .retroactiveConformances]
            ),
            new: ABISnapshot(
                protocols: [protocolContainer(named: [NamedRequirement(pwtOffset: 8)])],
                conformanceExtensions: [hashableKey(isRetroactive: true)]
            )
        )
        #expect(ABIDiffReporter().report(diff) == """
        No ABI changes.

        The Swift metadata of the old side does not record the names of some protocol requirements or which conformances Swift 5 counts as retroactive; a difference that comes from that alone is not a change.

        Not observable on the new side — it has a requirement in the same place of the witness table, and whether it is this one takes the names of both, which are not recorded, so these are neither removed nor added:
          \(slot(8, "baseProtocol").signature)
        """)
    }

    @Test("A diff of two versions that record everything encodes none of the new fields")
    func encodingWithoutUnrecordedFacts() throws {
        let old = ABISnapshot(types: [container("Canvas", members: [member("a")])], hasLocalSwiftSymbols: false)
        let new = ABISnapshot(types: [container("Canvas", members: [member("b"), member("c").withIsExported(false)])])
        let encoder = ABIJSON.encoder()
        for data in [try encoder.encode(ABIDiffer().diff(old: old, new: new)), try encoder.encode(evolution([old, new]))] {
            let json = try #require(String(data: data, encoding: .utf8))
            #expect(!json.localizedCaseInsensitiveContains("unrecorded"))
        }
    }
}

// MARK: - More than two versions

@Suite("ABIEvolutionBuilder: versions that do not record a fact")
struct ABIUnrecordedFactsEvolutionTests {
    private func conformance(_ members: [MemberRecord], _ unrecordedFacts: ABIUnrecordedFacts = []) -> ABISnapshot {
        ABISnapshot(conformanceExtensions: [container("Canvas: Equatable", kind: .conformanceExtension, members: members)], unrecordedFacts: unrecordedFacts)
    }

    @Test("A member seen on both sides of a version that does not record it is inferred present, one at the end of the axis is left open")
    func inference() throws {
        let result = try evolution([
            conformance([member("equals")]),
            conformance([], [.conformanceWitnesses]),
            conformance([member("equals")]),
            conformance([], [.conformanceWitnesses]),
        ])
        let lineage = try #require(result.conformanceExtensions.first?.memberLineages.first)
        #expect(lineage.presenceStates == [.present, .inferredPresent, .present, .unobservable])
        #expect(lineage.events.isEmpty)
        #expect(result.unrecordedFactsByVersion == [[], .conformanceWitnesses, [], .conformanceWitnesses])
    }

    @Test("A change of type across a version without the type is placed between the versions that record it")
    func typeChangeAcrossUnrecordedTypes() throws {
        func canvas(_ payload: String, hasUnrecordedType: Bool? = nil) -> ABISnapshot {
            ABISnapshot(
                types: [container("Canvas", members: [member("field:origin", payload: payload, kind: .field, hasUnrecordedType: hasUnrecordedType)])],
                unrecordedFacts: hasUnrecordedType == true ? [.fieldTypes] : []
            )
        }
        let changed = try evolution([canvas("Int"), canvas("suffix", hasUnrecordedType: true), canvas("Double"), canvas("Double")])
        let lineage = try #require(changed.types.first?.memberLineages.first)
        #expect(lineage.presence == [true, true, true, true])
        #expect(lineage.events.map(\.status) == [.modified])
        #expect(lineage.events.map(\.versionIndex) == [2])
        #expect(lineage.events.map(\.earliestVersionIndex) == [1])

        #expect(try evolution([canvas("Int"), canvas("suffix", hasUnrecordedType: true), canvas("Int")]).isEmpty)
    }

    @Test("A real change of a where clause between later versions stays one, whatever an older version lacks")
    func clauseChangeBetweenRecordedVersions() throws {
        func store(_ whereClause: String?, _ unrecordedFacts: ABIUnrecordedFacts = []) -> ABISnapshot {
            ABISnapshot(typeExtensions: [extensionContainer(of: "7Drawing5StoreV", whereClause: whereClause)], unrecordedFacts: unrecordedFacts)
        }
        let result = try evolution([store(nil, [.genericRequirements]), store("A: P"), store("A: Q")])
        #expect(result.typeExtensions.map(\.name) == ["7Drawing5StoreV A: P", "7Drawing5StoreV A: Q"])
        #expect(result.typeExtensions.map(\.presenceStates) == [nil, [.unobservable, .absent, .present]])
        #expect(result.typeExtensions.flatMap(\.events) == [
            LineageEvent(versionIndex: 2, status: .removed),
            LineageEvent(versionIndex: 2, status: .added),
        ])
    }

    private func arrayExtensions(_ mangledWhereClauses: [String?], _ unrecordedFacts: ABIUnrecordedFacts = []) -> ABISnapshot {
        ABISnapshot(typeExtensions: mangledWhereClauses.map { extensionContainer(of: "Sa", mangledWhereClause: $0) }, unrecordedFacts: unrecordedFacts)
    }

    @Test("An extension that is new in a later version is added there, whatever clauses an older version lacks")
    func newClauseAfterIncompleteVersion() throws {
        let versions = [
            arrayExtensions(["SQRzl"], [.genericRequirements]),
            arrayExtensions(["SQRzl"]),
            arrayExtensions(["SQRzl", "SHRzl"]),
        ]
        let expectedEvents = [LineageEvent(versionIndex: 2, status: .added)]
        let result = try evolution(versions)
        #expect(result.typeExtensions.map(\.name) == ["Sa SHRzl"])
        #expect(result.typeExtensions.flatMap(\.events) == expectedEvents)
        #expect(result.typeExtensions.map(\.presenceStates) == [nil])

        // The same as groups of images, the extensions spread over two.
        let groups = versions.map { version in
            [
                ABIImageSnapshot(imageName: "Tea", snapshot: ABISnapshot(typeExtensions: Array(version.typeExtensions.prefix(1)))),
                ABIImageSnapshot(imageName: "TeaCore", snapshot: ABISnapshot(typeExtensions: Array(version.typeExtensions.dropFirst()), unrecordedFacts: version.unrecordedFacts)),
            ]
        }
        let groupResult = try ABIEvolutionBuilder().evolution(ofImageGroups: groups, versions: ["1.0", "2.0", "3.0"].map { ABIVersionDescriptor(label: $0) })
        #expect(groupResult.typeExtensions.map(\.name) == ["Sa SHRzl"])
        #expect(groupResult.typeExtensions.flatMap(\.events) == expectedEvents)
    }

    /// Every pair of these may be one, and all of them are: the constraint
    /// comes and goes with what the compiler of the version recorded.
    @Test("Versions that each lack another part of a clause have one extension, in any order", arguments: [
        [nil, "SQRzl", "SQRzSLRzl"],
        ["SQRzSLRzl", "SQRzl", nil],
        ["SQRzl", nil, "SQRzSLRzl"],
        [nil, "SQRzSLRzl", nil],
    ] as [[String?]])
    func incompleteVersionsOnly(mangledWhereClauses: [String?]) throws {
        let versions = mangledWhereClauses.map { arrayExtensions([$0], [.genericRequirements]) }
        #expect(try evolution(versions).isEmpty)

        // What the interface of all versions is put together by.
        let keyAlignment = ContainerKeyAlignment(of: versions.map { [$0] })
        let keys = versions.enumerated().map { versionIndex, version in
            keyAlignment.key(for: version.typeExtensions[0].key, inVersionAt: versionIndex)
        }
        #expect(Set(keys) == [extensionContainer(of: "Sa", mangledWhereClause: "SQRzSLRzl").key])
    }

    @Test("A changed clause between two versions that do not record every clause stays a change, whatever a third lacks")
    func changedClauseBetweenIncompleteVersions() throws {
        let result = try evolution([
            arrayExtensions(["SQRzl"], [.genericRequirements]),
            arrayExtensions(["SHRzl"], [.genericRequirements]),
            arrayExtensions([nil], [.genericRequirements]),
        ])
        #expect(result.typeExtensions.map(\.key) == ["SHRzl", "SQRzl"].map { extensionContainer(of: "Sa", mangledWhereClause: $0).key })
        #expect(result.typeExtensions.map(\.events) == [
            [LineageEvent(versionIndex: 1, status: .added)],
            [LineageEvent(versionIndex: 1, status: .removed)],
        ])
        #expect(result.typeExtensions.map(\.presenceStates) == [nil, [.present, .absent, .unobservable]])
    }

    @Test("A conformance several versions do not say everything about has the key of the first that does", arguments: [
        // Swift 4.0, 4.2, 5.0 and 5.1: with the clause from 4.2 on, and with
        // the mark from 5.0 on.
        ["SQRzl", "SQRzl"],
        // The first two say the same.
        [nil, nil],
        [nil, "SQRzl"],
    ] as [[String?]])
    func retroactiveMarkAfterClause(mangledWhereClauses: [String?]) throws {
        func array(_ mangledWhereClause: String?, isRetroactive: Bool, _ unrecordedFacts: ABIUnrecordedFacts = []) -> ABISnapshot {
            ABISnapshot(
                conformanceExtensions: [extensionContainer(of: "Sa", protocolName: "SQ", mangledWhereClause: mangledWhereClause, isRetroactive: isRetroactive)],
                unrecordedFacts: unrecordedFacts
            )
        }
        let versions = [
            array(mangledWhereClauses[0], isRetroactive: false, [.genericRequirements, .retroactiveConformances]),
            array(mangledWhereClauses[1], isRetroactive: false, .retroactiveConformances),
            array(mangledWhereClauses[1], isRetroactive: true),
            array(mangledWhereClauses[1], isRetroactive: true),
        ]
        #expect(try evolution(versions).isEmpty)
        let keyAlignment = ContainerKeyAlignment(of: versions.map { [$0] })
        let keys = versions.enumerated().map { versionIndex, version in
            keyAlignment.key(for: version.conformanceExtensions[0].key, inVersionAt: versionIndex)
        }
        #expect(Set(keys) == [versions[3].conformanceExtensions[0].key])
    }

    @Test("A conformance that stops being retroactive between later versions is a change there, whatever an older version lacks")
    func retroactiveMarkChangeBetweenRecordedVersions() throws {
        func version(isRetroactive: Bool, _ unrecordedFacts: ABIUnrecordedFacts = []) -> ABISnapshot {
            ABISnapshot(
                conformanceExtensions: [extensionContainer(of: "7Drawing5StoreV", protocolName: "SQ", isRetroactive: isRetroactive)],
                unrecordedFacts: unrecordedFacts
            )
        }
        let result = try evolution([version(isRetroactive: false, .retroactiveConformances), version(isRetroactive: true), version(isRetroactive: false)])
        #expect(result.conformanceExtensions.map(\.presence) == [[false, false, true], [true, true, false]])
        #expect(result.conformanceExtensions.map(\.events) == [
            [LineageEvent(versionIndex: 2, status: .added)],
            [LineageEvent(versionIndex: 2, status: .removed)],
        ])
        #expect(result.conformanceExtensions.map(\.presenceStates) == [nil, nil])
    }

    /// `Set` of a type whose `Hashable` conformance is retroactive.
    @Test("What a type spells of retroactive conformances is a change only between versions that say which are")
    func retroactiveConformancesInTypes() throws {
        let setWithConformance = "Shy7Drawing4NameVACSH6OthersyHCg_G"
        let set = "Shy7Drawing4NameVG"
        func store(_ mangledTypeName: String, _ unrecordedFacts: ABIUnrecordedFacts = []) -> ABISnapshot {
            let record = MemberRecord(identityKey: .printed("field:names"), payloadKey: .mangled(mangledTypeName), kind: .field, signature: "names")
            return ABISnapshot(types: [container("Store", members: [record])], unrecordedFacts: unrecordedFacts)
        }
        #expect(try evolution([store(set, .retroactiveConformances), store(set, .retroactiveConformances), store(setWithConformance), store(setWithConformance)]).isEmpty)
        let changed = try evolution([store(set, .retroactiveConformances), store(setWithConformance), store(set)])
        #expect(changed.types.flatMap(\.memberLineages).flatMap(\.events).map(\.versionIndex) == [2])
    }

    /// `Canvas` with these methods.
    private func canvas(_ mangledNames: String..., unrecordedFacts: ABIUnrecordedFacts = []) -> ABISnapshot {
        ABISnapshot(types: [container("Canvas", members: mangledNames.map(method))], unrecordedFacts: unrecordedFacts)
    }

    /// What neither Swift 3.0 to 4.0 nor, for the first, 4.2 records.
    private static let factsOfSwift4_0: ABIUnrecordedFacts = [.retroactiveConformances, .escapingClosures]

    @Test("A member is one from Swift 4.0 over 4.2 to 5, though each spells more of it than the one before")
    func closuresAndConformances() throws {
        let versions = [
            canvas(fillOfSwift4_0, unrecordedFacts: Self.factsOfSwift4_0),
            canvas(fillOfSwift4_0, unrecordedFacts: Self.factsOfSwift4_0),
            canvas(fillWithoutConformance, unrecordedFacts: .retroactiveConformances),
            canvas(fillWithConformance),
        ]
        #expect(try evolution(versions).isEmpty)
        #expect(try evolution(versions.reversed()).isEmpty)
        // With the one in the middle missing.
        #expect(try evolution([versions[0], versions[3]]).isEmpty)
        // It goes by the name of the version that records most.
        let removed = try evolution(versions + [canvas()])
        #expect(removed.types.flatMap(\.memberLineages).map(\.key) == [.mangled(fillWithConformance)])
        #expect(removed.types.flatMap(\.memberLineages).map(\.presence) == [[true, true, true, true, false]])
    }

    /// Hand-made: no two versions of a system lack different facts.
    @Test("Two versions that each lack what the other records have one member", arguments: [true, false])
    func versionsLackingDifferentFacts(isReversed: Bool) throws {
        let versions = [
            canvas("_$s7Drawing6CanvasV4fillyyShyAA4NameVAFSH6OthersyHCg_G_yyctF", unrecordedFacts: .escapingClosures),
            canvas(fillWithoutConformance, unrecordedFacts: .retroactiveConformances),
        ]
        #expect(try evolution(isReversed ? versions.reversed() : versions).isEmpty)
    }

    @Test("A closure that may escape from a later version on is a change there, whatever an older version lacks")
    func closureChangeBetweenRecordedVersions() throws {
        let result = try evolution([
            canvas(fillEscaping, unrecordedFacts: Self.factsOfSwift4_0),
            canvas(fillEscaping, unrecordedFacts: .retroactiveConformances),
            canvas(fill),
        ])
        let lineages = result.types.flatMap(\.memberLineages)
        #expect(lineages.map(\.key) == [.mangled(fill), .mangled(fillEscaping)])
        #expect(lineages.map(\.presence) == [[false, false, true], [true, true, false]])
        #expect(lineages.map(\.presenceStates) == [nil, nil])
    }

    @Test("An overload that is new in a later version is added there; one the oldest may have is not observable in it")
    func overloadsAcrossVersions() throws {
        let addedLater = try evolution([
            canvas(fillEscaping, unrecordedFacts: Self.factsOfSwift4_0),
            canvas(fill, unrecordedFacts: .retroactiveConformances),
            canvas(fill, fillEscaping),
        ]).types.flatMap(\.memberLineages)
        // The version next to it says which one the oldest has.
        #expect(addedLater.map(\.key) == [.mangled(fillEscaping)])
        #expect(addedLater.map(\.presence) == [[false, false, true]])
        #expect(addedLater.map(\.presenceStates) == [nil])

        let undecided = try evolution([
            canvas(fillEscaping, unrecordedFacts: Self.factsOfSwift4_0),
            canvas(fillEscaping, unrecordedFacts: Self.factsOfSwift4_0),
            canvas(fill, fillEscaping, unrecordedFacts: .retroactiveConformances),
            canvas(fill, fillEscaping),
        ]).types.flatMap(\.memberLineages)
        #expect(undecided.map(\.key) == [.mangled(fill), .mangled(fillEscaping)])
        #expect(undecided.map(\.presenceStates) == [
            [.unobservable, .unobservable, .present, .present],
            [.unobservable, .unobservable, .present, .present],
        ])
        #expect(undecided.allSatisfy { $0.events.isEmpty })
    }

    @Test("A stored snapshot is compared as the one it was made from")
    func storedClosures() throws {
        let old = canvas(fillOfSwift4_0, unrecordedFacts: Self.factsOfSwift4_0)
        let storedOld = try ABISnapshotDocument.decode(from: ABISnapshotDocument(snapshot: old).encoded()).snapshot
        #expect(storedOld == old)
        #expect(try evolution([storedOld, canvas(fillWithConformance)]).isEmpty)
    }

    /// What walks the models of the versions pairs the members as the evolution
    /// does; versions that record everything need nothing.
    @Test("The interfaces match a member by the key its lineage has")
    func keysOfInterfaces() throws {
        let versions = [canvas(fillOfSwift4_0, unrecordedFacts: Self.factsOfSwift4_0), canvas(fillWithoutConformance, unrecordedFacts: .retroactiveConformances), canvas(fillWithConformance)]
        let keyAlignment = try #require(DeclarationKeyAlignment(of: versions.map { [$0] }))
        let perVersionMembers = versions.map { $0.types[0].members }
        let memberKeyAlignment = keyAlignment.ofMembers(perVersionMembers) { $0.identityKey }
        for (versionIndex, members) in perVersionMembers.enumerated() {
            #expect(memberKeyAlignment.key(for: members[0].identityKey, inVersionAt: versionIndex) == .mangled(fillWithConformance))
        }
        #expect(DeclarationKeyAlignment(of: [[canvas(fill)], [canvas(fillEscaping)]]) == nil)
    }

    @Test("A requirement goes by its place in the versions without its name and by the name in the others, and neither has come or gone")
    func requirementNames() throws {
        let unnamed = ABISnapshot(protocols: [protocolContainer(members: [slot(8)])], unrecordedFacts: .requirementNames)
        let named = ABISnapshot(protocols: [protocolContainer(members: [member("draw")], named: [NamedRequirement(pwtOffset: 8, memberKey: .printed("draw"))])])
        let result = try evolution([unnamed, unnamed, named, named])
        let lineages = result.protocols.flatMap(\.memberLineages)
        #expect(lineages.map(\.key) == [.printed("draw"), slot(8).identityKey])
        #expect(lineages.allSatisfy { $0.events.isEmpty })
        #expect(lineages.map(\.presenceStates) == [
            [.unobservable, .unobservable, .present, .present],
            [.present, .present, .unobservable, .unobservable],
        ])

        // A version that shows the place again shows what is inferred between.
        let surrounded = try evolution([unnamed, named, unnamed]).protocols.flatMap(\.memberLineages)
        #expect(surrounded.map(\.presenceStates) == [
            [.unobservable, .present, .unobservable],
            [.present, .inferredPresent, .present],
        ])
        #expect(surrounded.allSatisfy { $0.events.isEmpty })
    }

    @Test("The images of one version lack what any of them does not record")
    func imageGroups() throws {
        func image(_ name: String, _ snapshot: ABISnapshot) -> ABIImageSnapshot {
            ABIImageSnapshot(imageName: name, snapshot: snapshot)
        }
        let result = try ABIEvolutionBuilder().evolution(
            ofImageGroups: [
                [image("Tea", conformance([], [.fieldTypes])), image("TeaCore", ABISnapshot(unrecordedFacts: [.conformanceWitnesses]))],
                [image("Tea", conformance([member("equals")]))],
            ],
            versions: [ABIVersionDescriptor(label: "1.0"), ABIVersionDescriptor(label: "2.0")]
        )
        #expect(result.unrecordedFactsByVersion == [[.fieldTypes, .conformanceWitnesses], []])
        #expect(result.conformanceExtensions.first?.memberLineages.first?.presenceStates == [.unobservable, .present])
    }

    @Test("The lineage report names the versions and what they do not record")
    func report() throws {
        let report = ABIEvolutionReporter().summary(try evolution([
            conformance([], [.conformanceWitnesses, .protocolConstraints]),
            conformance([], [.conformanceWitnesses]),
            conformance([], [.enclosingTypes, .methodOverrides]),
            conformance([], [.superclasses]),
            conformance([]),
        ]))
        #expect(report.hasSuffix("""

        The Swift metadata of 1.0–2.0 does not record which members implement a conformance, so what these would show cannot be seen there (◍ inferred present, ◌ not observable)
        The Swift metadata of 3.0 does not record what some private types are declared in or the names in the method tables of classes, so what these would show cannot be seen there (◍ inferred present, ◌ not observable)
        """))
    }
}

// MARK: - Persistence

@Suite("ABIUnrecordedFacts: persistence")
struct ABIUnrecordedFactsPersistenceTests {
    @Test("A snapshot document keeps what its image does not record, by name")
    func roundTrip() throws {
        let snapshot = ABISnapshot(
            types: [container("Vector", members: [member("field:x", kind: .field, hasUnrecordedType: true), member("resume", isNamedOnlyByMethodDescriptor: true)], hasUnrecordedFields: true)],
            protocols: [protocolContainer(members: [member("draw")], named: [NamedRequirement(pwtOffset: 8), NamedRequirement(pwtOffset: 16, memberKey: .printed("draw"))])],
            unrecordedFacts: [.fieldTypes, .superclasses, .retroactiveConformances, .requirementNames, .escapingClosures, .associatedTypeWitnesses]
        )
        let data = try ABISnapshotDocument(snapshot: snapshot).encoded()
        #expect(try ABISnapshotDocument.decode(from: data).snapshot == snapshot)
        let jsonObject = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let snapshotObject = try #require(jsonObject["snapshot"] as? [String: Any])
        #expect(snapshotObject["unrecordedFacts"] as? [String] == ["superclasses", "fieldTypes", "retroactiveConformances", "requirementNames", "escapingClosures", "associatedTypeWitnesses"])
    }

    @Test("Every kind of fact has a name")
    func names() throws {
        for bit in 0 ..< 13 {
            let fact = ABIUnrecordedFacts(rawValue: 1 << bit)
            let decoded = try JSONDecoder().decode(ABIUnrecordedFacts.self, from: JSONEncoder().encode(fact))
            #expect(decoded == fact)
        }
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(ABIUnrecordedFacts.self, from: Data(#"["fieldNames"]"#.utf8))
        }
        // What a baseline of a Swift 4.2 file has always said is not more now.
        let storedFacts = try JSONDecoder().decode(ABIUnrecordedFacts.self, from: Data(#"["protocolConstraints","methodOverrides","retroactiveConformances","requirementNames"]"#.utf8))
        #expect(storedFacts == [.protocolConstraints, .methodOverrides, .retroactiveConformances, .requirementNames])
    }

    /// The previous version would read as an image that records everything.
    @Test("A baseline from before unrecorded facts were kept is rejected")
    func previousFormatVersion() throws {
        let data = try ABISnapshotDocument(snapshot: ABISnapshot()).encoded()
        var jsonObject = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        jsonObject["formatVersion"] = 15
        let previousData = try JSONSerialization.data(withJSONObject: jsonObject)
        #expect(throws: ABISnapshotDocumentError.unsupportedFormatVersion(found: 15, supported: 16)) {
            try ABISnapshotDocument.decode(from: previousData)
        }
    }
}
