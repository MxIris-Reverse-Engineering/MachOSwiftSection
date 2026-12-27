import Foundation
import MachOFoundation
import MachOKit
import MachOSwiftSection
import SwiftSectionFixtureSupport
import Testing

/// The compiler lists the types that cannot be copied in `__swift5_types2`,
/// apart from the others in `__swift5_types`, and an image has a list only when
/// it has a type for it.
@Suite
struct TypeListTests {
    private static func libraryURL(named name: String, source: String) throws -> URL {
        try FixtureCompiler.shared.dynamicLibrary(named: name, language: .swift, source: source, arguments: ["-swift-version", "5"])
    }

    private static func expectTypeCount(_ expectedCount: Int, inLibraryNamed name: String, source: String) throws {
        let libraryURL = try libraryURL(named: name, source: source)
        #expect(try MachOFile(url: libraryURL).swift.typeContextDescriptors.count == expectedCount)
        try #require(dlopen(libraryURL.path, RTLD_NOW) != nil)
        #expect(try #require(MachOImage(name: "lib\(name)")).swift.typeContextDescriptors.count == expectedCount)
    }

    @Test func typesOfBothLists() throws {
        try Self.expectTypeCount(2, inLibraryNamed: "TypeListsBoth", source: "public struct Value {}\npublic struct Handle: ~Copyable {}")
    }

    @Test func noncopyableTypesAlone() throws {
        try Self.expectTypeCount(1, inLibraryNamed: "TypeListsSecond", source: "public struct Handle: ~Copyable {}")
    }

    /// The error callers take for an image without types.
    @Test func noTypes() throws {
        let file = try MachOFile(url: Self.libraryURL(named: "TypeListsNone", source: "public func answer() -> Int { 42 }"))
        #expect {
            try file.swift.typeContextDescriptors
        } throws: { error in
            guard case MachOSwiftSectionError.sectionNotFound(section: .__swift5_types, _) = error else { return false }
            return true
        }
    }
}
