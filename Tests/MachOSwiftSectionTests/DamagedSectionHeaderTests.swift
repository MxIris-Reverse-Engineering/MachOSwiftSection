import Foundation
import Testing
import MachOKit
import MachOSwiftSection
import SwiftSectionFixtureSupport

/// A Swift section whose header claims more bytes than an `Int` counts. The
/// header holds the size in an unsigned 64-bit field, which the reader
/// converted to `Int`, and added to the section's offset, stopping the process
/// where the result did not fit; it now throws.
///
/// The file is a compiled library with one field rewritten. Each read runs in
/// a child process, which a trap ends.
@Suite
struct DamagedSectionHeaderTests {
    private static func compiledLibrary() throws -> URL {
        try FixtureCompiler.shared.dynamicLibrary(
            named: "DamagedSectionHeaderFixture",
            language: .swift,
            source: """
            public final class FixtureAnchor {}
            public protocol Shape { associatedtype Element }
            public struct Circle: Shape { public typealias Element = Int; public var radius: Int = 0 }
            """,
            arguments: ["-swift-version", "5", "-Onone", "-target", "arm64-apple-macosx15.0"]
        )
    }

    /// The library with the size of `sectionName` overwritten.
    private static func library(claiming size: UInt64, for sectionName: String) throws -> MachOFile {
        let copy = try CompiledFixtureCopies.patchedCopy(of: compiledLibrary()) { bytes, _ in
            // section_64: sectname[16], segname[16], addr, then size.
            let name = Data(sectionName.utf8) + Data(repeating: 0, count: 16 - sectionName.utf8.count)
            guard let header = bytes.range(of: name) else {
                throw CompiledFixtureCopies.Failure(description: "the fixture has no \(sectionName)")
            }
            let field = header.lowerBound + 40
            withUnsafeBytes(of: size.littleEndian) { bytes.replaceSubrange(field ..< field + 8, with: $0) }
        }
        return try MachOFile(url: copy)
    }

    /// Whether `read` throws with each damaged size: past `Int` once the
    /// section's offset is added to it, and past `Int` by itself.
    private static func everyDamagedSizeThrows(
        for sectionName: String,
        _ read: (MachOFile) throws -> Int
    ) throws -> Bool {
        try [UInt64(Int.max), .max].allSatisfy { size in
            let machOFile = try library(claiming: size, for: sectionName)
            do {
                _ = try read(machOFile)
                return false
            } catch {
                return true
            }
        }
    }

    private static func run(_ check: () throws -> Bool) -> Int32 {
        do {
            return try check() ? EXIT_SUCCESS : 2
        } catch {
            return EXIT_FAILURE
        }
    }

    @Test func theIntactLibraryReads() throws {
        let machOFile = try MachOFile(url: Self.compiledLibrary())
        #expect(try machOFile.swift.typeContextDescriptors.count == 2)
        #expect(try machOFile.swift.fieldDescriptors.isEmpty == false)
    }

    /// An array of fixed-size records, read in one go.
    @Test func aTypeSectionLargerThanAnyFileThrows() async {
        await #expect(processExitsWith: .success) {
            exit(Self.run {
                try Self.everyDamagedSizeThrows(for: "__swift5_types") { try $0.swift.typeContextDescriptors.count }
            })
        }
    }

    /// Descriptors of varying size, read one after another up to the end.
    @Test func aFieldSectionLargerThanAnyFileThrows() async {
        await #expect(processExitsWith: .success) {
            exit(Self.run {
                try Self.everyDamagedSizeThrows(for: "__swift5_fieldmd") { try $0.swift.fieldDescriptors.count }
            })
        }
    }
}
