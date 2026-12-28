import Foundation
import MachOFixtureSupport
import MachOKit
import SwiftSectionKit
@testable import SwiftSectionTestingSupport
import Testing

/// `emitsAccessLevels` on the `dump` and `interface` requests (evolution
/// proposal `access-level-recovery`).
@Suite(.serialized, ExclusiveImageAccess(AccessLevelFixture.moduleName))
struct AccessLevelRequestTests {
    private static func source(_ build: AccessLevelFixture.Build) throws -> MachOSource {
        .file(path: try #require(AccessLevelFixture.machOFile(build).url?.path), architecture: nil)
    }

    private static func interface(_ build: AccessLevelFixture.Build, emitsAccessLevels: Bool = true, emitsHeader: Bool = false) async throws -> String {
        let output = RecordingOutput()
        try await InterfaceRequest(source: source(build), emitsAccessLevels: emitsAccessLevels, emitsHeader: emitsHeader).run(output: output, environment: .testing)
        return output.printedProduct
    }

    private static func dump(_ build: AccessLevelFixture.Build, emitsAccessLevels: Bool = true, emitsHeader: Bool = false) async throws -> String {
        let output = RecordingOutput()
        try await DumpRequest(source: source(build), emitsAccessLevels: emitsAccessLevels, emitsHeader: emitsHeader).run(output: output, environment: .testing)
        return output.printedProduct
    }

    /// The level printed for every type and stored property, by `Type` and
    /// `Type.property`. The two outputs differ in how they write a level: a
    /// keyword in the interface, a comment in the dump.
    private static func levels(in output: String) -> [String: String] {
        var levels: [String: String] = [:]
        var typeName: String?
        var comment: String?
        for line in output.split(separator: "\n") {
            // The dump writes a type's whole path and private discriminator.
            let text = line.trimmingCharacters(in: .whitespaces)
                .replacing(#/\((\w+) in [^)]*\)/#) { $0.output.1 }
            if let level = text.firstMatch(of: #/^// access: (not public|limited|\w+)/#)?.output.1 {
                comment = String(level)
                continue
            }
            if text.hasPrefix("//") { continue }
            defer { comment = nil }
            if let match = text.firstMatch(of: #/^(?:(public|internal|fileprivate) )?(?:final )?(?:struct|class|enum) (?:\w+\.)*(\w+)/#) {
                typeName = String(match.output.2)
                levels[String(match.output.2)] = match.output.1.map(String.init) ?? comment ?? "none"
            } else if text.hasPrefix("extension ") || text.contains("protocol ") {
                typeName = nil
            } else if let typeName, let match = text.firstMatch(of: #/^(?:(public|internal|fileprivate) )?(?:final )?(?:var|let) (\w+Stored|\w+Constant|\w+MoveOnly): [^{]*$/#) {
                levels["\(typeName).\(match.output.2)"] = match.output.1.map(String.init) ?? comment ?? "none"
            }
        }
        return levels
    }

    @Test func theDumpAndTheInterfaceTellTheSameLevels() async throws {
        for build in AccessLevelFixture.Build.allCases {
            let interfaceLevels = Self.levels(in: try await Self.interface(build))
            let dumpLevels = Self.levels(in: try await Self.dump(build))
            #expect(interfaceLevels["PublicStruct.publicStored"] == "public", "\(build)")
            #expect((interfaceLevels["NoncopyableBox.publicWrappedStored"] == "public") == (build != .hidingExports), "\(build)")
            #expect(interfaceLevels.count > 25, "\(build): \(interfaceLevels.count)")
            for (name, level) in interfaceLevels.sorted(by: { $0.key < $1.key }) {
                #expect(dumpLevels[name] == level, "\(build) \(name)")
            }
        }
    }

    @Test func theLevelsAreOffByDefault() async throws {
        #expect(try !InterfaceRequest(source: Self.source(.resilient)).emitsAccessLevels)
        #expect(try !DumpRequest(source: Self.source(.resilient)).emitsAccessLevels)
        #expect(try await !Self.interface(.resilient, emitsAccessLevels: false).contains("public struct"))
        #expect(try await !Self.dump(.resilient, emitsAccessLevels: false).contains("// access:"))
    }

    @Test func theHeaderExplainsTheLevelsItsOutputCarries() async throws {
        for emitsAccessLevels in [true, false] {
            let interface = try await Self.interface(.resilient, emitsAccessLevels: emitsAccessLevels, emitsHeader: true)
            let dump = try await Self.dump(.resilient, emitsAccessLevels: emitsAccessLevels, emitsHeader: true)
            #expect(interface.contains("public: visible outside the module") == emitsAccessLevels)
            #expect(dump.contains("public: visible outside the module") == emitsAccessLevels)
        }
    }
}
