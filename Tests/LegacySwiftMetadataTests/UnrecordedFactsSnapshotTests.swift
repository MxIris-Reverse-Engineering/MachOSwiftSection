import Foundation
import LegacySwiftMetadata
import MachOBase
import MachOKit
import SwiftDiffing
@testable import SwiftInterface
import SwiftSectionFixtureSupport
import Testing

private typealias Assembly = Swift4_2Assembly

/// A file's Swift ABI, frozen as `snapshot`, `diff` and `evolution` do.
private func frozenSnapshot(of machOFile: MachOFile) async throws -> ABISnapshot {
    let builder = SwiftDiffableInterfaceBuilder(in: machOFile)
    try await builder.prepare()
    return builder.snapshot()
}

/// What the snapshot of a rewritten file says it cannot show. What a
/// comparison makes of it is `ABIUnrecordedFactsTests`' business.
@Suite
struct UnrecordedFactsSnapshotTests {
    /// What the snapshot of every Swift 4.2 file lacks, whatever is in it.
    private static let everySwift4_2File: ABIUnrecordedFacts = [.methodOverrides, .protocolConstraints, .retroactiveConformances, .requirementNames]

    @Test("Every kind of fact the rewriters report is one a snapshot records", arguments: [
        (.conformanceWitnesses, .conformanceWitnesses),
        (.protocolRequirements, .protocolRequirements),
        (.genericRequirements, .genericRequirements),
        (.protocolConstraints, .protocolConstraints),
        (.superclasses, .superclasses),
        (.fieldTypes, .fieldTypes),
        (.enclosingTypes, .enclosingTypes),
        (.virtualMethods, .virtualMethods),
        (.methodOverrides, .methodOverrides),
        (.retroactiveConformances, .retroactiveConformances),
        (.requirementNames, .requirementNames),
        (.escapingClosures, .escapingClosures),
        (.associatedTypeWitnesses, .associatedTypeWitnesses),
        ([.fieldTypes, .methodOverrides], [.methodOverrides, .fieldTypes]),
        ([], []),
    ] as [(UnrecordedSwiftFacts, ABIUnrecordedFacts)])
    func conversion(reported: UnrecordedSwiftFacts, recorded: ABIUnrecordedFacts) {
        #expect(ABIUnrecordedFacts(reported) == recorded)
    }

    @Test("A snapshot of a Swift 4.2 file marks the types without fields and the fields without a nameable type")
    func fields() async throws {
        let fixture = LegacyMetadataFixture(
            swift4_2Library: "UnrecordedFields",
            types: ["Vector", "Secret", "Holder"],
            records: [
                Assembly.module("Module", name: "Drawing"),
                // Has two stored properties, and no field descriptor.
                Assembly.structure("Vector", name: "Vector", parent: "Module", fieldCount: 2),
                // Nothing says what it is declared in.
                Assembly.anonymousContext("Anonymous", parent: "Module"),
                Assembly.structure("Secret", name: "Secret", parent: "Anonymous"),
                Assembly.structure("Holder", name: "Holder", parent: "Module", fieldCount: 3),
            ],
            names: [
                Assembly.symbolicName("Secret_type", context: "Secret"),
                Assembly.symbolicName("Holder_type", context: "Holder"),
                Assembly.string("Int_type", "Si"),
                Assembly.fieldNames("count", "secret", "state"),
            ],
            fields: [
                Assembly.fieldDescriptor("Holder_fields", typeName: "Holder_type", fields: [
                    .init(name: "count", typeName: "Int_type"),
                    .init(name: "secret", typeName: "Secret_type"),
                    .init(name: "state", typeName: nil),
                ]),
            ]
        )
        let snapshot = try await frozenSnapshot(of: fixture.machOFile().upgradingSwiftMetadata())
        #expect(snapshot.unrecordedFacts == Self.everySwift4_2File.union([.fieldTypes, .enclosingTypes]))

        let vector = try #require(snapshot.types.first { $0.name == "Drawing.Vector" })
        #expect(vector.hasUnrecordedFields == true)
        let holder = try #require(snapshot.types.first { $0.name == "Drawing.Holder" })
        #expect(holder.hasUnrecordedFields == nil)
        #expect(holder.members.map(\.kind) == [.field, .field, .field])
        #expect(holder.members.map(\.hasUnrecordedType) == [nil, true, true])
        #expect(holder.members.first?.signature == "count: Swift.Int")
        #expect(holder.members.last?.signature == "state: /* type not recorded */")
        // It has no fields to say anything about.
        let secret = try #require(snapshot.types.first { $0.name.contains("Secret") })
        #expect(secret.hasUnrecordedFields == nil)
    }

    // MARK: - Constraints that cannot be read

    /// The declarations of ``currentSource`` in an older version, as Swift 4.2
    /// recorded them. The image declaring `Sequence` is not there, and with it
    /// the name of `Content.Element`: the conformance of `Store` lacks the
    /// second constraint of its clause.
    private static var libraryWithoutDependency: LegacyMetadataFixture {
        LegacyMetadataFixture(
            swift4_2Library: "ConstraintsWithoutDependency",
            types: ["Store", "Box", "Cursor", "Slot"],
            protocols: ["Marked", "Sized"],
            conformances: ["Store_marked"],
            records: [
                Assembly.module("Module", name: "Drawing"),
                Assembly.structure("Store", name: "Store", parent: "Module", genericSignature: .init(parameterCount: 1)),
                Assembly.structure("Box", name: "Box", parent: "Module", genericSignature: .init(parameterCount: 1)),
                Assembly.extensionContext("Store_extension", module: "Module", extendedTypeName: "Store_in_parameters", genericSignature: contentIsMarked),
                Assembly.structure("Cursor", name: "Cursor", parent: "Store_extension", genericSignature: contentIsMarked),
                Assembly.extensionContext("Box_extension", module: "Module", extendedTypeName: "Box_in_parameters", genericSignature: contentIsMarked),
                Assembly.structure("Slot", name: "Slot", parent: "Box_extension", genericSignature: contentIsMarked),
                Assembly.conformance("Store_marked", of: .descriptor("Store"), to: Assembly.reference(to: "Marked"), witnessTable: .table("Store_table"), conditionalRequirements: [
                    .conformance(of: Assembly.Requirement.parameter(0), toProtocolInSlot: "Sequence_slot"),
                    .conformance(of: Assembly.Requirement.associatedType(path: "Element_path"), toProtocolAt: "Marked"),
                ]),
                Assembly.associatedTypePath("Element_path", parameterIndex: 0, protocolReference: Assembly.reference(to: "Sequence_slot", flags: 1), requirementIndex: 0),
            ],
            names: [
                Assembly.symbolicName("Store_in_parameters", context: "Store", suffix: "yxG"),
                Assembly.symbolicName("Box_in_parameters", context: "Box", suffix: "yxG"),
            ],
            data: [
                Assembly.protocol("Marked", mangledName: "$S7Drawing6MarkedP"),
                Assembly.protocol("Sized", mangledName: "$S7Drawing5SizedP"),
                Assembly.slot("Sequence_slot", target: "$SSTMp"),
                Assembly.witnessTable("Store_table", conformance: "Store_marked"),
            ],
            undefinedSymbols: ["$SSTMp"]
        )
    }

    private static var contentIsMarked: Assembly.GenericSignature {
        Assembly.GenericSignature(parameterCount: 1, requirements: [
            .conformance(of: Assembly.Requirement.parameter(0), toProtocolAt: "Marked"),
        ])
    }

    /// `Token` is new, with an extension of its own, and the clause of the one
    /// with `Slot` has changed: it was `Content: Marked`.
    private static let currentSource = """
    public protocol Marked {}
    public protocol Sized {}
    public struct Store<Content> {}
    public struct Box<Content> {}
    extension Store: Marked where Content: Sequence, Content.Element: Marked {}
    extension Store where Content: Marked { public struct Cursor {} }
    extension Store where Content: Sized { public struct Token {} }
    extension Box where Content: Sized { public struct Slot {} }
    """

    @Test("A constraint that cannot be read costs no conformance its counterpart, and hides neither a new extension nor a changed clause")
    func unreadableConstraint() async throws {
        let library = try UpgradedLibrary(Self.libraryWithoutDependency)
        // The rest of this is about that one constraint.
        try #require(library.source.skippedRecords.count == 1)
        let old = try await frozenSnapshot(of: library.machOFile)
        #expect(old.unrecordedFacts == Self.everySwift4_2File.union([.genericRequirements, .associatedTypeWitnesses]))
        let new = try await frozenSnapshot(of: HostSlice.machOFile(at: FixtureCompiler.shared.dynamicLibrary(named: "Drawing", language: .swift, source: Self.currentSource)))
        try #require(!old.conformanceExtensions.isEmpty)
        try #require(!new.conformanceExtensions.isEmpty)

        let diff = ABIDiffer().diff(old: old, new: new)
        #expect(diff.conformanceExtensions.isEmpty)
        let evolution = try ABIEvolutionBuilder().evolution(of: [old, new], versions: ["1.0", "2.0"].map { ABIVersionDescriptor(label: $0) })
        #expect(evolution.conformanceExtensions.isEmpty)

        func statuses(of changes: [ContainerChange], where isIncluded: (_ name: String) -> Bool) -> [ChangeStatus] {
            changes.filter { $0.status != .modified && isIncluded($0.name) }.map(\.status)
        }
        #expect(statuses(of: diff.types) { $0.hasSuffix(".Cursor") } == [])
        #expect(statuses(of: diff.types) { $0.hasSuffix(".Token") } == [.added])
        #expect(Set(statuses(of: diff.types) { $0.hasSuffix(".Slot") }) == [.added, .removed])
        #expect(statuses(of: diff.typeExtensions) { $0.hasPrefix("Drawing.Store ") } == [.added])
        #expect(Set(statuses(of: diff.typeExtensions) { $0.hasPrefix("Drawing.Box ") }) == [.added, .removed])
    }
}

/// A Swift 4.2 file next to one of today, where the older says less of what is
/// there in both.
@Suite
struct LegacyComparisonTests {
    /// `Int: Error`, which nothing marks as retroactive, as in the conformances
    /// the compiler of the time made for C types; and protocols whose
    /// requirements have no names.
    private static var library: LegacyMetadataFixture {
        LegacyMetadataFixture(
            swift4_2Library: "UnnamedRequirements",
            types: [".long 0"],
            protocols: ["Paint", "Sketch", "Palette", "Brush"],
            conformances: ["Int_error"],
            records: [
                Assembly.module("Module", name: "Drawing"),
                Assembly.conformance("Int_error", of: .descriptor(inSlot: "Int_slot"), to: Assembly.reference(to: "Error_slot", flags: 1), witnessTable: .table("Int_table"), isSynthesizedNonUnique: true),
            ],
            data: [
                Assembly.protocol("Paint", mangledName: "$S7Drawing5PaintP"),
                Assembly.protocol(
                    "Sketch",
                    mangledName: "$S7Drawing6SketchP",
                    inheritedProtocols: ["Paint"],
                    // The refined protocol, the associated type, `draw()`.
                    requirements: [.init(flags: 0), .init(flags: 6), .init(flags: 0x11)],
                    associatedTypeNames: "Color"
                ),
                Assembly.protocol("Palette", mangledName: "$S7Drawing7PaletteP", requirementKinds: [0x11, 0x11]),
                Assembly.protocol("Brush", mangledName: "$S7Drawing5BrushP", requirementKinds: [0x11]),
                Assembly.slot("Int_slot", target: "$SSiMn"),
                Assembly.slot("Error_slot", target: "$Ss5ErrorMp"),
                Assembly.witnessTable("Int_table", conformance: "Int_error"),
            ],
            undefinedSymbols: ["$SSiMn", "$Ss5ErrorMp"]
        )
    }

    /// `Palette` has lost a requirement and `Brush` has a new one.
    private static let currentSource = """
    public protocol Paint {}
    public protocol Sketch: Paint {
        associatedtype Color
        func draw()
    }
    public protocol Palette { func pick() }
    public protocol Brush {
        func dab()
        func wash()
    }
    extension Int: @retroactive Error {}
    """

    @Test("A conformance without the mark and requirements without names are what a later version calls retroactive and has names for")
    func unnamedRequirementsAndUnmarkedConformances() async throws {
        let library = try UpgradedLibrary(Self.library)
        try #require(library.source.skippedRecords.isEmpty)
        let old = try await frozenSnapshot(of: library.machOFile)
        let new = try await frozenSnapshot(of: HostSlice.machOFile(at: FixtureCompiler.shared.dynamicLibrary(
            named: "Drawing",
            language: .swift,
            source: Self.currentSource,
            // Then every requirement has a descriptor symbol, as in the
            // frameworks of macOS.
            arguments: ["-enable-library-evolution"]
        )))

        // What the two say, or there is nothing to compare.
        try #require(old.conformanceExtensions.map(\.name) == ["Swift.Int: Swift.Error"])
        try #require(new.conformanceExtensions.map(\.name) == ["Swift.Int: Swift.Error (retroactive)"])
        let oldSketch = try #require(old.protocols.first { $0.name == "Drawing.Sketch" })
        let newSketch = try #require(new.protocols.first { $0.name == "Drawing.Sketch" })
        #expect(oldSketch.members.filter { $0.kind == .protocolRequirement }.map(\.identityKey) == [.printed("pwtslot:8"), .printed("pwtslot:16"), .printed("pwtslot:24")])
        #expect(oldSketch.namedRequirements == nil)
        let draw = try #require(newSketch.members.first { $0.kind == .function })
        #expect(newSketch.namedRequirements == [NamedRequirement(pwtOffset: 8), NamedRequirement(pwtOffset: 16), NamedRequirement(pwtOffset: 24, memberKey: draw.identityKey)])

        let diff = ABIDiffer().diff(old: old, new: new)
        #expect(diff.conformanceExtensions.isEmpty)
        let changes = diff.protocols.flatMap { change in change.memberChanges.map { "\(change.name) \($0.kind) \($0.status)" } }
        #expect(changes.sorted() == ["Drawing.Brush function added", "Drawing.Palette protocolRequirement removed"])
        let unobservableDeclarations = try #require(diff.unobservableDeclarations).filter { $0.containerName == "Drawing.Sketch" }
        #expect(unobservableDeclarations.filter { $0.side == .new }.map(\.unrecordedFacts) == Array(repeating: .requirementNames, count: 3))
        #expect(unobservableDeclarations.filter { $0.side == .old }.map(\.key) == [draw.identityKey])

        let evolution = try ABIEvolutionBuilder().evolution(of: [old, new], versions: ["1.0", "2.0"].map { ABIVersionDescriptor(label: $0) })
        // It is listed for its witnesses, which the older version cannot show.
        #expect(evolution.conformanceExtensions.count == 1)
        #expect(evolution.conformanceExtensions.allSatisfy { conformance in
            conformance.events.isEmpty && conformance.memberLineages.allSatisfy { $0.events.isEmpty }
        })
        #expect(evolution.protocols.flatMap(\.memberLineages).flatMap(\.events).count == 2)
    }
}

/// The last release with Swift 4.2 against the first with Swift 5.0.
@Suite(.enabled(if: ArchivedSystem.isArchiveAvailable, "needs the archived macOS 10.12 to 10.15 files"))
struct ArchivedSwift4_2DiffTests {
    private static let coreKnowledgePath = "/System/Library/PrivateFrameworks/CoreKnowledge.framework/Versions/A/CoreKnowledge"

    @Test("CoreKnowledge gains no member of a conformance from macOS 10.14.3 to 10.14.4")
    func coreKnowledge() async throws {
        let old = try await frozenSnapshot(of: ArchivedSystem(version: "10.14.3").machOFile(installedAt: Self.coreKnowledgePath).upgradingSwiftMetadata())
        let new = try await frozenSnapshot(of: ArchivedSystem(version: "10.14.4").machOFile(installedAt: Self.coreKnowledgePath).upgradingSwiftMetadata())
        #expect(!old.unrecordedFacts.isEmpty)
        #expect(new.unrecordedFacts.isEmpty)
        #expect(!old.types.isEmpty)

        let diff = ABIDiffer().diff(old: old, new: new)
        let witnesses = diff.conformanceExtensions.flatMap { change in change.memberChanges.filter { $0.status == .added }.map { "\(change.name): \($0.newSignature ?? "")" } }
        #expect(witnesses == [])

        // Of its five changed protocols only the names had changed.
        #expect(diff.protocols.isEmpty)

        // Left for a person to check against the symbols of both files.
        for (kind, count) in Self.changeCounts(of: diff).sorted(by: { $0.key < $1.key }) {
            Swift.print("CoreKnowledge 10.14.3 → 10.14.4: \(kind): \(count)")
        }
        Swift.print(ABIDiffReporter().report(diff))
    }

    private static func changeCounts(of diff: ABIDiff) -> [String: Int] {
        var counts: [String: Int] = [:]
        let containerChanges = diff.types + diff.protocols + diff.typeExtensions + diff.protocolExtensions + diff.typeAliasExtensions + diff.conformanceExtensions
        for change in containerChanges {
            if change.status != .modified {
                counts["\(change.containerKind) \(change.status)", default: 0] += 1
            }
            for memberChange in change.memberChanges {
                counts["\(memberChange.kind) in \(change.containerKind) \(memberChange.status)", default: 0] += 1
            }
        }
        for change in diff.globalVariables + diff.globalFunctions {
            counts["global \(change.kind) \(change.status)", default: 0] += 1
        }
        counts["not observable"] = diff.unobservableDeclarations?.count ?? 0
        return counts
    }
}
