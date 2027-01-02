import Foundation
import Testing
import MachOKit
import MachOFoundation
import MachOSwiftSection
@testable import SwiftDump
import SwiftDeclarationRendering
import Semantic
import SwiftSectionTestingSupport
import SwiftSectionFixtureSupport

/// Which member symbols of a class the dump takes for its `override`s.
///
/// Callers reach an `override` through the overridden method's dispatch
/// thunk, so that its own symbol is not exported says nothing: the line gets
/// no `// not exported` and no access level. The dump told the overrides by
/// the names at the override descriptors' implementations, which are wrong
/// both ways. An override whose ABI differs is entered through a vtable thunk
/// (`…TV`) and an `async` one through its async function pointer (`…Tu`):
/// neither is the member's own name. And the names of every member folded
/// onto an overriding one's address were taken along.
@Suite(.serialized)
struct OverrideExemptionDumpTests {
    private static let moduleName = "OverrideExemptionFixture"

    private static let source = """
    open class Holder<Element> {
        public init() {}
        open func store(_ element: Element) {}
        open func wait(for element: Element) async -> Int { 0 }
        open func search() async -> Int { 0 }
        open func refresh() { print("refresh") }
        open func middle() { print("middle") }
    }

    class InternalHolder: Holder<Int> {
        override func store(_ element: Int) { print("internal store", element) }
        override func wait(for element: Int) async -> Int { element }
        override func search() async -> Int { 1 }
        override func refresh() { print("internal refresh") }
        final func settled(_ element: Int) { print("internal settled", element) }
        // Three empty bodies, which the linker folds onto one address.
        final func about() {}
        override func middle() {}
        final func zealous() {}
    }

    public func makeHolder() -> Holder<Int> { InternalHolder() }

    open class Shelter {
        public init() {}
        open func admit(_ count: Int) { print("admit", count) }
    }

    /// The optional parameter gives `admit(_:)` a vtable entry of its own, and
    /// with it a method descriptor that is not exported either.
    class WideShelter: Shelter {
        override func admit(_ count: Int?) { print("admit", count as Any) }
    }

    public func makeShelter() -> Shelter { WideShelter() }
    """

    private func machOFile() throws -> MachOFile {
        let libraryURL = try FixtureCompiler.shared.dynamicLibrary(
            named: Self.moduleName,
            language: .swift,
            source: Self.source,
            arguments: ["-swift-version", "5", "-Onone", "-Xlinker", "-deduplicate"]
        )
        return try HostSlice.machOFile(at: libraryURL)
    }

    private func lines(ofClass className: String, configure: (inout DumperConfiguration) -> Void) async throws -> [String] {
        let machOFile = try machOFile()
        var configuration = DumperConfiguration.demangleOptions(.test)
        configure(&configuration)
        for typeContextDescriptor in try machOFile.swift.typeContextDescriptors {
            guard case .class(let classDescriptor) = typeContextDescriptor, try classDescriptor.name(in: machOFile.context) == className else { continue }
            let classType = try Class(descriptor: classDescriptor, in: machOFile.context)
            return try await classType.dump(using: configuration, in: machOFile).string.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        }
        Issue.record("the fixture has no class \(className)")
        return []
    }

    /// The line above the one that is the member's symbol and nothing else.
    private func line(above member: String, in lines: [String]) throws -> String {
        let index = try #require(lines.firstIndex(of: "\(Self.moduleName).\(member)"), "\(member) not in:\n\(lines.joined(separator: "\n"))")
        return index > 0 ? lines[index - 1] : ""
    }

    private static let overrides = [
        "InternalHolder.store(Swift.Int) -> ()",
        "InternalHolder.wait(for: Swift.Int) async -> Swift.Int",
        "InternalHolder.search() async -> Swift.Int",
        "InternalHolder.refresh() -> ()",
        "InternalHolder.middle() -> ()",
    ]

    private static let finalMembers = [
        "InternalHolder.settled(Swift.Int) -> ()",
        "InternalHolder.about() -> ()",
        "InternalHolder.zealous() -> ()",
    ]

    /// Without it the folded members are no test of anything.
    @Test func theEmptyBodiesShareOneAddress() async throws {
        let lines = try await lines(ofClass: "InternalHolder") { $0.printMemberAddress = true }
        let addresses = try ["about", "middle", "zealous"].map { try line(above: "InternalHolder.\($0)() -> ()", in: lines) }
        #expect(addresses[0].hasPrefix("// Address"), "\(addresses)")
        #expect(Set(addresses).count == 1, "\(addresses)")
    }

    @Test func onlyOverridesAreExemptFromTheExportStatus() async throws {
        let lines = try await lines(ofClass: "InternalHolder") { $0.printExportStatus = true }
        for member in Self.overrides {
            #expect(try !line(above: member, in: lines).contains("not exported"), "\(member)")
        }
        for member in Self.finalMembers {
            #expect(try line(above: member, in: lines).contains("not exported"), "\(member)")
        }
    }

    @Test func anOverridesSymbolIsNoEvidenceOfItsAccessLevel() async throws {
        let lines = try await lines(ofClass: "InternalHolder") { $0.printAccessLevel = true }
        for member in Self.overrides {
            #expect(try line(above: member, in: lines) == "// access: unknown", "\(member)")
        }
        for member in Self.finalMembers {
            #expect(try line(above: member, in: lines) == "// access: internal (symbol not exported)", "\(member)")
        }
    }

    /// A vtable entry of its own is evidence: a subclass elsewhere could not
    /// do without the descriptor of a public one.
    @Test func anOverrideWithAVTableEntryOfItsOwnIsJudgedByIt() async throws {
        let lines = try await lines(ofClass: "WideShelter") { $0.printAccessLevel = true }
        #expect(try line(above: "WideShelter.admit(Swift.Int?) -> ()", in: lines) == "// access: internal (symbol not exported)")
    }

    /// It is called through that entry, and that nothing exports it says what
    /// it says of any member.
    @Test func anOverrideWithAVTableEntryOfItsOwnIsNotExempt() async throws {
        let lines = try await lines(ofClass: "WideShelter") { $0.printExportStatus = true }
        #expect(try line(above: "WideShelter.admit(Swift.Int?) -> ()", in: lines).contains("not exported"))
    }

    /// The rows of the override table name the same members as the rest of the
    /// dump takes for overrides, not the first ones at the address.
    @Test func theOverrideTableNamesNoOtherFoldedMember() async throws {
        let lines = try await lines(ofClass: "InternalHolder") { _ in }
        let overrideLines = lines.filter { $0.contains("override ") }
        #expect(overrideLines.contains { $0.hasSuffix("override \(Self.moduleName).InternalHolder.middle() -> ()") }, "\(overrideLines)")
        for member in ["about()", "zealous()"] {
            #expect(!overrideLines.contains { $0.contains(member) }, "\(overrideLines)")
        }
    }
}
