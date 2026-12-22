import Foundation
import Testing
import SwiftSectionFixtureSupport

/// How the coverage check reads the walker's describers and the
/// hand-written suites from source.
@Suite
struct WalkerCoverageScannerTests {
    /// Writes `source` into a fresh directory and returns it.
    private func directory(holding source: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("WalkerCoverageScannerTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try source.write(to: directory.appendingPathComponent("Sample.swift"), atomically: true, encoding: .utf8)
        return directory
    }

    private func coveredKeys(of source: String) throws -> Set<MethodKey> {
        let root = try directory(holding: source)
        defer { try? FileManager.default.removeItem(at: root) }
        return try WalkerCoverageScanner(walkerSourceRoot: root).coveredKeys()
    }

    private func key(_ typeName: String, _ memberName: String) -> MethodKey {
        MethodKey(typeName: typeName, memberName: memberName)
    }

    @Test func aMemberReadOnTheDescribersParameterIsCovered() throws {
        let covered = try coveredKeys(of: """
        extension Walker {
            func describe(_ descriptor: SampleDescriptor) -> Record {
                makeRecord("SampleDescriptor", at: descriptor.offset) { record in
                    record.value("count") { descriptor.count }
                    record.value("name") { try descriptor.name(in: context) }
                    record.layout { descriptor.layout.flags }
                }
            }
        }
        """)

        #expect(covered == [key("SampleDescriptor", "offset"), key("SampleDescriptor", "count"), key("SampleDescriptor", "name"), key("SampleDescriptor", "layout")])
    }

    @Test func aMemberReadThroughALocalAliasIsNotCovered() throws {
        let covered = try coveredKeys(of: """
        extension Walker {
            func describe(_ descriptor: SampleDescriptor) -> Record {
                let alias = descriptor
                return makeRecord("SampleDescriptor", at: nil) { record in
                    record.value("hidden") { alias.hidden }
                }
            }
        }
        """)

        #expect(!covered.contains(key("SampleDescriptor", "hidden")))
    }

    @Test func staticMembersInitializersAndSubscriptsAreCovered() throws {
        let covered = try coveredKeys(of: """
        extension Walker {
            func describe(_ flags: SampleFlags) -> Record {
                makeRecord("SampleFlags", at: nil) { record in
                    record.value("roundTrips") { SampleFlags(rawValue: flags.rawValue) == flags }
                    record.value("resolved") { try SampleFlags.resolve(at: 0, in: context) == flags }
                    record.value("explicit") { SampleFlags.init(rawValue: 1) == flags }
                    record.value("first") { flags[index: 0] }
                }
            }
        }
        """)

        #expect(covered.isSuperset(of: [key("SampleFlags", "init(rawValue:)"), key("SampleFlags", "rawValue"), key("SampleFlags", "resolve"), key("SampleFlags", "subscript(index:)")]))
    }

    @Test func aProtocolDescriberCoversTheProtocolsMembers() throws {
        let covered = try coveredKeys(of: """
        extension Walker {
            func describeSampleProtocol(_ value: some SampleProtocol) -> Record {
                makeRecord("SampleProtocol", at: nil) { record in
                    record.value("protocolMember") { value.protocolMember }
                }
            }
        }
        """)

        #expect(covered == [key("SampleProtocol", "protocolMember")])
    }

    @Test func aFunctionNotNamedDescribeCoversNothing() throws {
        let covered = try coveredKeys(of: """
        extension Walker {
            func render(_ descriptor: SampleDescriptor) -> String {
                String(descriptor.count)
            }
        }
        """)

        #expect(covered.isEmpty)
    }

    // MARK: - Hand-written suites

    @Test func aHandWrittenSuiteNestedInAnotherIsFound() throws {
        let root = try directory(holding: """
        struct FlagTests {
            struct SampleFlagsDecoding: HandWrittenCoverage {
                static let testedTypeName = "SampleFlags"
                static let coveredMemberNames: Set<String> = ["isSet", "init(rawValue:)"]

                func isSetReadsTheLowBit() {
                    _ = SampleFlags(rawValue: 1).isSet
                }
            }
        }
        """)
        defer { try? FileManager.default.removeItem(at: root) }

        let declarations = try HandWrittenCoverageScanner(testSourceRoot: root).declarations()

        #expect(declarations.map(\.testedTypeName) == ["SampleFlags"])
        #expect(declarations.first?.coveredMemberNames == ["isSet", "init(rawValue:)"])
        #expect(declarations.first?.unreadMemberNames == [])
    }

    @Test func aDeclaredMemberTheSuiteNeverReadsIsReported() throws {
        let root = try directory(holding: """
        final class SampleMetadataTests: HandWrittenCoverage {
            static let testedTypeName = "SampleMetadata"
            static let coveredMemberNames: Set<String> = ["kind", "neverRead"]

            func kindIsRead(metadata: SampleMetadata) {
                _ = metadata.kind
            }
        }
        """)
        defer { try? FileManager.default.removeItem(at: root) }

        let declarations = try HandWrittenCoverageScanner(testSourceRoot: root).declarations()

        #expect(declarations.first?.unreadMemberNames == ["neverRead"])
    }
}
