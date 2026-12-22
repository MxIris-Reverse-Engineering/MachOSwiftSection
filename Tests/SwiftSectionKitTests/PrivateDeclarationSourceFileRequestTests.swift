import Foundation
import Testing
import SwiftSectionTestingSupport
import SwiftSectionKit

/// `dump` and `interface` naming the source file of each private declaration
/// (evolution proposal `private-declaration-source-files`).
///
/// The files' discriminators were computed outside this code base, with
/// `md5 -s` over the module name followed by the file name:
/// `SwiftFixtureCodable.swift` is `b89e435d…`, `SwiftFixtureStructs.swift`
/// `930e68b5…`, `SwiftFixturePrivateDoppelgangers.swift` `82f1a700…`,
/// `SwiftFixturePrivateDoppelgangersSecondFile.swift` `1282f137…` — a name
/// no candidate spells, its plural sitting inside it — and
/// `LocalTypeFixtureUnstrippedFixture.swift` `2ea5a000…`.
@Suite
struct PrivateDeclarationSourceFileRequestTests {
    private static let swiftFixture = MachOSource.file(path: FixtureFiles.swiftFixture, architecture: nil)

    /// One dump of the fixture with the option, which the tests reading it
    /// share: indexing the image and searching its discriminators is what
    /// takes the time.
    private static let swiftFixtureDump = Task { try await dump(swiftFixture) }

    private static func dump(_ source: MachOSource, emitsPrivateDeclarationSourceFiles: Bool = true) async throws -> String {
        let output = RecordingOutput()
        try await DumpRequest(source: source, emitsPrivateDeclarationSourceFiles: emitsPrivateDeclarationSourceFiles).run(output: output, environment: .testing)
        return output.printedProduct
    }

    /// One interface of the fixture with the option, shared like the dump.
    private static let swiftFixtureInterface = Task { try await interface(swiftFixture) }

    private static func interface(_ source: MachOSource, emitsPrivateDeclarationSourceFiles: Bool = true) async throws -> String {
        let output = RecordingOutput()
        try await InterfaceRequest(source: source, emitsPrivateDeclarationSourceFiles: emitsPrivateDeclarationSourceFiles).run(output: output, environment: .testing)
        return output.printedProduct
    }

    /// The line right above the first one that, its indentation left out,
    /// starts with `prefix`; also without its indentation.
    private static func line(above prefix: String, in product: String) -> String? {
        lines(above: prefix, in: product).first
    }

    /// The lines right above every one that, its indentation left out,
    /// starts with `prefix`; also without their indentation.
    private static func lines(above prefix: String, in product: String) -> [String] {
        let lines = product.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        return lines.indices.dropFirst().filter { lines[$0].hasPrefix(prefix) }.map { lines[$0 - 1] }
    }

    // MARK: - dump

    @Test("dump names the file above a private type")
    func dumpNamesTheFileOfAPrivateType() async throws {
        let product = try await Self.swiftFixtureDump.value
        #expect(Self.line(above: "enum SwiftFixture.CodableTests.GenericCodableTest.(CodingKeys in _09D5C7ACAB703928B4E17E165985C4DE) {", in: product) == "// CodingKeys is declared in Codable.swift")
    }

    /// Two files each declare a `private struct PrivateDoppelganger`; the
    /// second file's name is one no candidate spells.
    @Test("dump tells same-named private types apart, and says when a file could not be recovered")
    func dumpTellsSameNamedPrivateTypesApart() async throws {
        let product = try await Self.swiftFixtureDump.value
        #expect(Self.line(above: "struct SwiftFixture.(PrivateDoppelganger in _0575D8BB2CB65EFDCDA5135C71695A4C) {", in: product) == "// PrivateDoppelganger is declared in PrivateDoppelgangers.swift")
        #expect(Self.line(above: "struct SwiftFixture.(PrivateDoppelganger in _3904CDF7BDA99662322B2B662591CC42) {", in: product) == "// PrivateDoppelganger is declared in a source file whose name could not be recovered (private discriminator _3904CDF7BDA99662322B2B662591CC42)")
    }

    @Test("dump names the file above a private protocol and above a conformance of a private type")
    func dumpNamesTheFileOfAPrivateProtocolAndConformance() async throws {
        let product = try await Self.swiftFixtureDump.value
        #expect(Self.line(above: "protocol SwiftFixture.(PrivateDoppelgangerProtocol in _0575D8BB2CB65EFDCDA5135C71695A4C)", in: product) == "// PrivateDoppelgangerProtocol is declared in PrivateDoppelgangers.swift")
        #expect(Self.line(above: "extension SwiftFixture.Structs.(PrivateProtocolTest in _5446EA5D34B7CC1408068766E36B7816): Swift.Hashable {", in: product) == "// PrivateProtocolTest is declared in Structs.swift")
    }

    /// The fixture's private declarations are all types, so every member
    /// that reads a discriminator is a member of one.
    @Test("dump does not repeat a private type's file on its members")
    func dumpDoesNotRepeatTheFileOnMembersOfAPrivateType() async throws {
        let product = try await Self.swiftFixtureDump.value
        #expect(Self.line(above: "SwiftFixture.CodableTests.GenericCodableTest.(CodingKeys in _09D5C7ACAB703928B4E17E165985C4DE).stringValue.getter", in: product)?.hasPrefix("//") == false)
    }

    @Test("dump only adds comment lines, and adds none without the option")
    func dumpOnlyAddsCommentLines() async throws {
        let withSourceFiles = try await Self.swiftFixtureDump.value
        let withoutSourceFiles = try await Self.dump(Self.swiftFixture, emitsPrivateDeclarationSourceFiles: false)
        let sourceFileLines = withSourceFiles.components(separatedBy: "\n").filter { $0.contains(" is declared in ") }
        #expect(!sourceFileLines.isEmpty)
        #expect(!withoutSourceFiles.contains(" is declared in "))
        #expect(withSourceFiles.components(separatedBy: "\n").filter { !$0.contains(" is declared in ") } == withoutSourceFiles.components(separatedBy: "\n"))
    }

    /// `Holder` is public; its `private func hiddenValues()` says where it is,
    /// and so does the type declared in that method, whose name runs through
    /// it.
    @Test("dump names the file of a public type's private member", ExclusiveImageAccess(LocalTypeFixture.exclusiveAccessName))
    func dumpNamesTheFileOfAPrivateMember() async throws {
        let source = MachOSource.file(path: try LocalTypeFixture.libraryURL(.unstripped).path, architecture: nil)
        let product = try await Self.dump(source)
        #expect(Self.line(above: "LocalTypeFixtureUnstripped.Holder.(hiddenValues in _2EA5A000E301E8E89BE43D5FB26A4D0E)() -> Any", in: product) == "// hiddenValues is declared in Fixture.swift")
        let hiddenTypeLine = try #require(product.components(separatedBy: "\n").first { $0.hasPrefix("struct ") && $0.contains("Hidden #1") })
        #expect(Self.line(above: hiddenTypeLine, in: product) == "// hiddenValues is declared in Fixture.swift")
    }

    // MARK: - interface

    /// The interface prints no discriminator anywhere, so these two headers
    /// read the same but for the comment above them.
    @Test("interface tells same-named private types apart, and says when a file could not be recovered")
    func interfaceTellsSameNamedPrivateTypesApart() async throws {
        let product = try await Self.swiftFixtureInterface.value
        #expect(Self.lines(above: "struct PrivateDoppelganger {", in: product) == [
            "// PrivateDoppelganger is declared in PrivateDoppelgangers.swift",
            "// PrivateDoppelganger is declared in a source file whose name could not be recovered (private discriminator _3904CDF7BDA99662322B2B662591CC42)",
        ])
    }

    @Test("interface names the file above a private type nested in a public one, and above an extension of a private type")
    func interfaceNamesTheFileOfNestedTypesAndExtensions() async throws {
        let product = try await Self.swiftFixtureInterface.value
        #expect(Self.line(above: "enum PrivateProtocolTest {", in: product) == "// PrivateProtocolTest is declared in Structs.swift")
        #expect(Self.line(above: "extension SwiftFixture.Structs.PrivateProtocolTest: Swift.Hashable {", in: product) == "// PrivateProtocolTest is declared in Structs.swift")
    }

    @Test("interface does not repeat a private type's file on its members")
    func interfaceDoesNotRepeatTheFileOnMembersOfAPrivateType() async throws {
        let product = try await Self.swiftFixtureInterface.value
        let membersOfPrivateTypes = product.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let hashableExtension = try #require(membersOfPrivateTypes.firstIndex(of: "extension SwiftFixture.Structs.PrivateProtocolTest: Swift.Hashable {"))
        #expect(membersOfPrivateTypes[hashableExtension + 1] == "var hashValue: Swift.Int {")
    }

    @Test("interface only adds comment lines, and adds none without the option")
    func interfaceOnlyAddsCommentLines() async throws {
        let withSourceFiles = try await Self.swiftFixtureInterface.value
        let withoutSourceFiles = try await Self.interface(Self.swiftFixture, emitsPrivateDeclarationSourceFiles: false)
        #expect(withSourceFiles.contains(" is declared in "))
        #expect(!withoutSourceFiles.contains(" is declared in "))
        #expect(withSourceFiles.components(separatedBy: "\n").filter { !$0.contains(" is declared in ") } == withoutSourceFiles.components(separatedBy: "\n"))
    }

    /// The local type `Hidden` prints inside `Holder`, under the comment
    /// naming the method that declares it; the source-file one follows.
    @Test("interface names the file of a public type's private member", ExclusiveImageAccess(LocalTypeFixture.exclusiveAccessName))
    func interfaceNamesTheFileOfAPrivateMember() async throws {
        let source = MachOSource.file(path: try LocalTypeFixture.libraryURL(.unstripped).path, architecture: nil)
        let product = try await Self.interface(source)
        #expect(Self.line(above: "func hiddenValues() -> Any", in: product) == "// hiddenValues is declared in Fixture.swift")
        #expect(Self.line(above: "struct Hidden {", in: product) == "// hiddenValues is declared in Fixture.swift")
    }
}
