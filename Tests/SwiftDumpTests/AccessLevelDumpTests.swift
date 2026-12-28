import Foundation
import Testing
import MachOKit
import MachOFoundation
import MachOSwiftSection
import Semantic
@testable import SwiftDump
import SwiftDeclarationRendering
@testable import SwiftSectionTestingSupport
import SwiftSectionFixtureSupport

/// The dump's `access: …` lines (evolution proposal `access-level-recovery`):
/// the level and what it was read from, above every type, protocol, stored
/// property and member symbol. What each level is, `AccessLevelRecoveryTests`
/// checks on the declaration model, which asks the same rules.
@Suite(.serialized, ExclusiveImageAccess(AccessLevelFixture.moduleName))
struct AccessLevelDumpTests {
    private static func dump(_ build: AccessLevelFixture.Build, printsAccessLevels: Bool = true) async throws -> [String] {
        let machO = try AccessLevelFixture.machOFile(build)
        var configuration = DumperConfiguration.demangleOptions(.test)
        configuration.printAccessLevel = printsAccessLevels
        var lines: [String] = []
        for descriptor in try machO.swift.typeContextDescriptors {
            let dumped = switch descriptor {
            case .struct(let descriptor): try await Struct(descriptor: descriptor, in: machO.context).dump(using: configuration, in: machO)
            case .enum(let descriptor): try await Enum(descriptor: descriptor, in: machO.context).dump(using: configuration, in: machO)
            case .class(let descriptor): try await Class(descriptor: descriptor, in: machO.context).dump(using: configuration, in: machO)
            }
            lines += dumped.string.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        }
        for descriptor in try machO.swift.protocolDescriptors {
            let dumped = try await MachOSwiftSection.`Protocol`(descriptor: descriptor, in: machO.context).dump(using: configuration, in: machO)
            lines += dumped.string.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        }
        return lines
    }

    /// The line above the first one `matches` accepts.
    private static func line(above description: String, in lines: [String], where matches: (String) -> Bool) throws -> String {
        let firstIndex = lines.firstIndex(where: matches)
        let index = try #require(firstIndex, "no line for \(description)")
        return index > 0 ? lines[index - 1] : ""
    }

    @Test func fieldsAndHeadersNameTheirEvidence() async throws {
        let lines = try await Self.dump(.optimized)
        for (header, comment) in [
            ("struct AccessLevelFixture.PublicStruct {", "// access: public (exported symbol)"),
            ("struct AccessLevelFixture.InternalStruct {", "// access: internal (symbol not exported)"),
            ("class AccessLevelFixture.OpenClass {", "// access: public (exported symbol)"),
            ("protocol AccessLevelFixture.PublicProtocol {", "// access: public (exported symbol)"),
            ("protocol AccessLevelFixture.InternalProtocol {", "// access: internal (symbol not exported)"),
        ] {
            #expect(try Self.line(above: header, in: lines) { $0 == header } == comment, "\(header)")
        }
        #expect(try Self.line(above: "PrivateProtocol", in: lines) { $0.hasPrefix("protocol ") && $0.contains("PrivateProtocol") } == "// access: fileprivate (private discriminator)")

        let publicStruct = Array(lines[(try #require(lines.firstIndex(of: "struct AccessLevelFixture.PublicStruct {")))...])
        for (field, comment) in [
            ("var publicStored: Swift.Int", "// access: public (property descriptor)"),
            ("var internalStored: Swift.Int", "// access: not public (no accessor symbol)"),
            ("var publicPrivateSetStored: Swift.Int", "// setter: not public"),
        ] {
            #expect(try Self.line(above: field, in: publicStruct) { $0 == field } == comment, "\(field)")
        }
        let finalClass = Array(lines[(try #require(lines.firstIndex(of: "class AccessLevelFixture.PublicFinalClass {")))...])
        #expect(try Self.line(above: "internalStored", in: finalClass) { $0.hasSuffix("var internalStored: Swift.Int") } == "// access: internal (symbol not exported)")
        #expect(try Self.line(above: "privateStored", in: finalClass) { $0.hasSuffix("var privateStored: Swift.Int") } == "// access: fileprivate (private discriminator)")
    }

    @Test func everyMemberLineNamesItsEvidence() async throws {
        let lines = try await Self.dump(.nonresilient)
        for (member, comment) in [
            ("AccessLevelFixture.PublicStruct.publicMethod() -> ()", "// access: public (exported symbol)"),
            ("AccessLevelFixture.PublicStruct.internalMethod() -> ()", "// access: internal (symbol not exported)"),
            ("AccessLevelFixture.PublicStruct.publicComputed.getter : Swift.Int", "// access: public (property descriptor)"),
            ("AccessLevelFixture.OpenClass.publicMethod() -> ()", "// access: public (method descriptor)"),
            ("AccessLevelFixture.OpenClass.internalMethod() -> ()", "// access: internal (symbol not exported)"),
            // The setter's line, not the property's.
            ("AccessLevelFixture.PublicStruct.publicPrivateSetStored.getter : Swift.Int", "// access: public (property descriptor)"),
            ("AccessLevelFixture.PublicStruct.publicPrivateSetStored.setter : Swift.Int", "// access: not public (symbol not exported)"),
            // The same, of a property without a property descriptor.
            ("AccessLevelFixture.MoveOnly.publicPrivateSetValue.getter : Swift.Int", "// access: public (exported symbol)"),
            ("AccessLevelFixture.MoveOnly.publicPrivateSetValue.setter : Swift.Int", "// access: not public (symbol not exported)"),
        ] {
            #expect(try Self.line(above: member, in: lines) { $0 == member } == comment, "\(member)")
        }
    }

    /// The deinitializer's symbols name the function around the class, whose
    /// level is not the class's.
    @Test func aLocalClassIsNotJudgedByTheFunctionDeclaringIt() async throws {
        let lines = try await Self.dump(.resilient)
        let header = try #require(lines.firstIndex { $0.hasPrefix("class ") && $0.contains("UnjudgedLocal") && $0.hasSuffix("{") })
        let end = try #require(lines[header...].firstIndex(of: "}"))
        #expect(lines[header ..< end].contains { $0.hasPrefix("deinit in ") }, "\(lines[header ..< end].joined(separator: "\n"))")
        #expect(!lines[header - 1].hasPrefix("// access"))
        for index in header ..< end where lines[index].hasPrefix("// access") {
            #expect(lines[index] == "// access: limited by the enclosing declaration")
            #expect(!lines[index + 1].hasPrefix("deinit "))
        }
        #expect(try Self.line(above: "limited", in: Array(lines[header ..< end])) { $0 == "var limited: Swift.Int" } == "// access: limited by the enclosing declaration")
    }

    @Test func aMemberOfAPrivateTypeIsLimitedByIt() async throws {
        // The optimizer leaves nothing of the type.
        for build in AccessLevelFixture.Build.allCases where build != .optimized {
            let lines = try await Self.dump(build)
            let header = try #require(lines.firstIndex { $0.hasPrefix("struct ") && $0.contains("LimitedNested") && $0.hasSuffix("{") }, "\(build)")
            #expect(lines[header - 1] == "// access: limited by the enclosing declaration", "\(build)")
            #expect(try Self.line(above: "limited", in: Array(lines[header...])) { $0 == "var limited: Swift.Int" } == "// access: limited by the enclosing declaration", "\(build)")
        }
    }

    @Test func anOverrideWithoutEvidenceIsUnknown() async throws {
        for build in [AccessLevelFixture.Build.resilient, .nonresilient] {
            let lines = try await Self.dump(build)
            let member = "AccessLevelFixture.DerivedClass.internalMethod() -> ()"
            #expect(try Self.line(above: member, in: lines) { $0 == member } == "// access: unknown", "\(build)")
        }
    }

    /// A line's own symbol, its property's getter without a name to its method
    /// descriptor: the slot still says to go by that one.
    @Test func aStrippedOpenClassIsJudgedByItsVTableSlots() async throws {
        let lines = try await Self.dump(.strippedNonresilient)
        for member in [
            "AccessLevelFixture.OpenClass.internalStored.getter : Swift.Int",
            "AccessLevelFixture.OpenClass.internalMethod() -> ()",
            "AccessLevelFixture.OpenClass.internalAsyncMethod() async -> ()",
            // Without a slot of its own: goes by the accessor that has one.
            "AccessLevelFixture.MoveOnlyOwner.internalToken.getter : AccessLevelFixture.MoveOnly",
        ] {
            #expect(try Self.line(above: member, in: lines) { $0 == member } == "// access: internal (symbol not exported)", "\(member)")
        }
        // So does an `init` accessor, whose line has another comment in between.
        let initAccessor = try #require(lines.firstIndex(of: "AccessLevelFixture.OpenClass.internalInitialized.init : Swift.Int"))
        #expect(lines[(initAccessor - 2) ..< initAccessor].contains("// access: internal (symbol not exported)"), "\(lines[(initAccessor - 2) ..< initAccessor])")
        let openClass = Array(lines[(try #require(lines.firstIndex(of: "class AccessLevelFixture.OpenClass {")))...])
        #expect(try Self.line(above: "internalStored", in: openClass) { $0 == "var internalStored: Swift.Int" } == "// access: internal (symbol not exported)")
        #expect(try Self.line(above: "publicStored", in: openClass) { $0 == "var publicStored: Swift.Int" } == "// access: public (property descriptor)")
    }

    /// The header declares it, for everyone: that no accessor is left of its
    /// fields says nothing.
    @Test func aTypeImportedFromCIsNotJudged() async throws {
        let lines = try await Self.dump(.resilient)
        let header = try #require(lines.firstIndex { $0.hasPrefix("struct ") && $0.contains("NSEdgeInsets {") })
        let end = try #require(lines[header...].firstIndex(of: "}"))
        #expect(lines[header ..< end].contains { $0.hasPrefix("var top: ") })
        #expect(!lines[(header - 1) ..< end].contains { $0.hasPrefix("// access") })
    }

    @Test func theOptionOffDumpsWhatTheLinesWereAddedTo() async throws {
        for build in AccessLevelFixture.Build.allCases {
            let plain = try await Self.dump(build, printsAccessLevels: false)
            #expect(!plain.contains { $0.hasPrefix("// access:") || $0.hasPrefix("// setter:") }, "\(build)")
            let stripped = try await Self.dump(build).filter { !$0.hasPrefix("// access:") && !$0.hasPrefix("// setter:") }
            #expect(stripped == plain, "\(build)")
        }
    }
}
