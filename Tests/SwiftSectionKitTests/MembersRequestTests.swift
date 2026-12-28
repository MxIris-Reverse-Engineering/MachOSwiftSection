#if os(macOS)

import Foundation
import MachOFoundation
import MachOSwiftSection
import SwiftSectionFixtureSupport
@testable import SwiftSectionKit
import SwiftSectionTestingSupport
import Testing
import TypeRelationships

/// `swift-section members` from the request to the report (evolution proposal
/// `member-addresses-and-type-interface`). Which members a declaration has is
/// `SwiftInterfaceMemberTests`' business; here it is what a name finds, how the
/// members are grouped and how they are written.
@Suite
struct MembersRequestTests {
    private static let moduleName = MembersFixture.moduleName

    private static func output(of typeName: String, memberName: String? = nil, report: MembersReport = .text) async throws -> RecordingOutput {
        let output = RecordingOutput()
        try await MembersRequest(typeName: typeName, source: MembersFixture.source(), memberName: memberName, report: report).run(output: output)
        return output
    }

    private static func document(of typeName: String, memberName: String? = nil) async throws -> MembersReportDocument {
        let product = try await output(of: typeName, memberName: memberName, report: .json).printedProduct
        return try JSONDecoder().decode(MembersReportDocument.self, from: Data(product.utf8))
    }

    // MARK: - Groups

    @Test("a type's own members come first, each extension's under its header")
    func groupsByDeclaration() async throws {
        let document = try await Self.document(of: "\(Self.moduleName).Plain")
        let result = try #require(document.results.first)
        #expect(document.results.count == 1 && result.type.kind == .swiftStruct)
        let ownGroup = try #require(result.groups.first)
        #expect(ownGroup.title == nil)
        let ownNames = Set(ownGroup.members.map(\.name))
        // An unconstrained extension of the type's own module leaves no trace:
        // `makeDefault()` is one of the type's own.
        #expect(ownNames.isSuperset(of: ["init(stored:)", "double(by:)", "stored", "makeDefault()"]), "\(ownNames)")
        let titles = result.groups.dropFirst().map(\.title)
        #expect(titles == ["extension \(Self.moduleName).Plain: Swift.CustomStringConvertible"])
        #expect(!result.groups.flatMap(\.members).contains { $0.name.hasPrefix("nestedOnly") }, "a nested type's members are its own")
    }

    @Test("a class Objective-C knows is listed on both sides, one with no class object as well", arguments: [
        ("Panel", "MFPanel", "-[MFPanel presentWithAnimated:]", "swiftOnly()"),
        // The Objective-C headers name it so too.
        ("GenericPanel", "\(moduleName).GenericPanel<A>", "-[\(moduleName).GenericPanel<A> refresh]", "refresh()"),
    ])
    func bothSides(typeName: String, objcName: String, objcSymbolName: String, swiftMemberName: String) async throws {
        let results = try await Self.document(of: typeName).results
        #expect(results.map(\.type.kind) == [.swiftClass, .objcClass])
        #expect(results.last?.type.qualifiedName == objcName)
        #expect(results.first?.groups.flatMap(\.members).contains { $0.name == swiftMemberName } == true)
        let objcSymbolNames = results.last?.groups.flatMap(\.members).flatMap(\.implementations).map(\.symbolName) ?? []
        #expect(objcSymbolNames.contains(objcSymbolName), "\(objcSymbolNames)")
    }

    @Test("a protocol's default implementations are listed, its requirements are not")
    func protocols() async throws {
        let result = try #require(try await Self.document(of: "Requiring").results.first)
        #expect(result.groups.map(\.title) == ["extension \(Self.moduleName).Requiring"])
        #expect(result.groups.first?.members.map(\.name) == ["defaulted()"])
    }

    @Test("the Objective-C members an image adds to another one's Swift class go with its Swift side")
    func categoryOfAnotherImagesSwiftClass() async throws {
        let results = try await Self.document(of: "Base").results
        #expect(results.map(\.type.qualifiedName) == ["\(MembersFixture.baseModuleName).Base"])
        let symbolNames = results.flatMap(\.groups).flatMap(\.members).filter { $0.name.hasPrefix("addedToBase") }.flatMap(\.implementations).map(\.symbolName)
        #expect(symbolNames.contains { $0.hasPrefix("$s") || $0.hasPrefix("_$s") }, "\(symbolNames)")
        #expect(symbolNames.contains { $0.hasPrefix("-[") }, "\(symbolNames)")
    }

    @Test("the default implementation only a protocol's own indexing finds is listed", ExclusiveImageAccess(InterfaceEntryFixture.moduleName))
    func lateDefaultImplementations() async throws {
        let output = RecordingOutput()
        try await MembersRequest(typeName: "Describing", source: .file(path: InterfaceEntryFixture.libraryURL().path, architecture: nil), report: .json).run(output: output)
        let document = try JSONDecoder().decode(MembersReportDocument.self, from: Data(output.printedProduct.utf8))
        #expect(document.results.first?.groups.flatMap(\.members).map(\.name) == ["describe()"])
    }

    @Test("a type extended under several constraints has one result", arguments: [
        ("Inner", ["innerMember()", "onlyForIntegers()"]),
        ("Array", ["addedToEveryArray()", "addedToIntegerArrays()"]),
    ])
    func typeWithConstrainedExtensions(typeName: String, memberNames: [String]) async throws {
        let results = try await Self.document(of: typeName).results
        #expect(results.count == 1, "\(results.map(\.type))")
        #expect(Set(results.flatMap(\.groups).flatMap(\.members).map(\.name)).isSuperset(of: memberNames))
    }

    @Test("a protocol that cannot be read is warned about, not passed off as one without members")
    func damagedProtocol() async throws {
        let library = try CompiledFixtureCopies.patchedCopy(of: MembersFixture.libraryURL()) { bytes, file in
            let descriptor = try #require(try file.swift.protocolDescriptors.first { try $0.name(in: file.context) == "Requiring" })
            // The names of its associated types, past the end of the file.
            CompiledFixtureCopies.write(Int32.max, at: descriptor.offset + 20, in: &bytes)
        }
        let output = RecordingOutput()
        try await MembersRequest(typeName: "Requiring", source: .file(path: library.path, architecture: nil)).run(output: output)
        let messages = output.diagnostics.filter { $0.severity == .warning }.map(\.message)
        #expect(messages.contains { $0.contains("could not be read") && $0.contains("Requiring") }, "\(messages)")
    }

    // MARK: - Names

    @Test("another image's type is found for what this image adds to it")
    func typesOfOtherImages() async throws {
        let string = try #require(try await Self.document(of: "Swift.String").results.first)
        #expect(string.type.imagePath == nil)
        #expect(string.groups.flatMap(\.members).map(\.name) == ["onlyInThisImage()"])

        let results = try await Self.document(of: "NSUUID").results
        try #require(results.count == 1, "a class written in Objective-C has one side: \(results.map(\.type))")
        let titles = results[0].groups.map(\.title)
        #expect(titles.contains { $0?.hasPrefix("extension __C.NSUUID") == true }, "\(titles)")
        #expect(titles.contains { $0?.hasPrefix("@interface NSUUID(") == true }, "\(titles)")
        let symbolNames = results[0].groups.flatMap(\.members).flatMap(\.implementations).map(\.symbolName)
        #expect(symbolNames.contains { $0.hasPrefix("-[NSUUID(") && $0.hasSuffix(" mf_describe]") }, "\(symbolNames)")
    }

    @Test("every type of the name is listed")
    func homonyms() async throws {
        let results = try await Self.document(of: "Token").results
        #expect(results.map(\.type.qualifiedName) == ["\(Self.moduleName).Plain.Token", "\(Self.moduleName).Token"])
    }

    @Test("a name nothing has is an error that names the image")
    func unknownName() async throws {
        let path = try MembersFixture.libraryURL().path
        await #expect(throws: TypeRelationshipsRequestError.typeNotFound(name: "NoSuchType", searchedImagePaths: [path])) {
            try await Self.output(of: "NoSuchType")
        }
    }

    // MARK: - Filter

    @Test("a member name is a part of the name, in whatever case", arguments: ["DOUBLE", "double(by", "ouble"])
    func memberNames(memberName: String) async throws {
        let members = try await Self.document(of: "Plain", memberName: memberName).results.flatMap(\.groups).flatMap(\.members)
        #expect(members.map(\.name) == ["double(by:)"])
    }

    @Test("a type without a member to list is reported alone, and a warning says so", arguments: [
        ("OnlyRequirements", nil),
        ("Plain", "nosuchmember"),
    ] as [(String, String?)])
    func nothingToList(typeName: String, memberName: String?) async throws {
        let output = try await Self.output(of: typeName, memberName: memberName)
        #expect(output.printedProduct.split(separator: "\n").count == 1)
        #expect(output.printedProduct.hasPrefix("\(Self.moduleName).\(typeName) (Swift "))
        #expect(output.messages(of: .warning).count == 1)
    }

    // MARK: - Report

    @Test("an empty member name lists every member")
    func emptyMemberName() async throws {
        let every = try await Self.document(of: "Plain")
        #expect(try await Self.document(of: "Plain", memberName: "") == every)
    }

    @Test("the text report has a line per function, its address and symbol the document's")
    func text() async throws {
        let document = try await Self.document(of: "Plain")
        let lines = try await Self.output(of: "Plain").printedProduct.components(separatedBy: "\n")
        #expect(lines.first == "\(Self.moduleName).Plain (Swift struct)")
        let implementations = document.results.flatMap(\.groups).flatMap(\.members).flatMap(\.implementations)
        #expect(lines.filter { $0.hasPrefix("  0x") }.count == implementations.count)
        let function = try #require(document.results[0].groups[0].members.first { $0.name == "double(by:)" }?.implementations.first)
        let words = lines.map { $0.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ") }
        #expect(words.contains("\(function.address) func double(by:)"), "\(words)")
        #expect(words.contains { $0.hasSuffix(" static func makeDefault()") })
        #expect(words.contains { $0.hasSuffix(" getter description") })
    }

    @Test("a path that cannot be written is reported before anything is indexed")
    func unwritableDestination() async throws {
        let output = RecordingOutput()
        let path = "/nonexistent-\(UUID().uuidString)/members.json"
        await #expect(throws: (any Swift.Error).self) {
            try await MembersRequest(typeName: "Plain", source: MembersFixture.source(), destination: .file(path: path)).run(output: output)
        }
        #expect(output.diagnostics.isEmpty && output.indexingLabels.isEmpty)
    }
}

#endif
