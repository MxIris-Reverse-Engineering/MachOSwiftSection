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
                Assembly.structure("Holder", name: "Holder", parent: "Module", fieldCount: 2),
            ],
            names: [
                Assembly.symbolicName("Secret_type", context: "Secret"),
                Assembly.symbolicName("Holder_type", context: "Holder"),
                Assembly.string("Int_type", "Si"),
                Assembly.fieldNames("count", "secret"),
            ],
            fields: [
                Assembly.fieldDescriptor("Holder_fields", typeName: "Holder_type", fields: [
                    .init(name: "count", typeName: "Int_type"),
                    .init(name: "secret", typeName: "Secret_type"),
                ]),
            ]
        )
        let snapshot = try await frozenSnapshot(of: fixture.machOFile().upgradingSwiftMetadata())
        #expect(snapshot.unrecordedFacts == [.methodOverrides, .protocolConstraints, .fieldTypes, .enclosingTypes])

        let vector = try #require(snapshot.types.first { $0.name == "Drawing.Vector" })
        #expect(vector.hasUnrecordedFields == true)
        let holder = try #require(snapshot.types.first { $0.name == "Drawing.Holder" })
        #expect(holder.hasUnrecordedFields == nil)
        #expect(holder.members.map(\.kind) == [.field, .field])
        #expect(holder.members.map(\.hasUnrecordedType) == [nil, true])
        // It has no fields to say anything about.
        let secret = try #require(snapshot.types.first { $0.name.contains("Secret") })
        #expect(secret.hasUnrecordedFields == nil)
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
