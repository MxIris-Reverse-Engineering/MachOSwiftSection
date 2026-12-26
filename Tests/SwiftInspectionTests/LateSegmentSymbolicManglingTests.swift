import Foundation
import Testing
import MachOKit
import MachOFoundation
import MachOSwiftSection
@testable import SwiftInspection
import SwiftSectionFixtureSupport

/// Mangled names in front of zero-filled memory that refer to descriptors behind
/// it. The reference counts in memory; added to a file offset it led 256 KB before
/// the descriptor, and the names the compiler spelled for it were not found.
@Suite
struct LateSegmentSymbolicManglingTests {
    @Test func aReferenceLeadsToTheDescriptorItNames() throws {
        let file = try MachOFile(url: FixtureCompiler.shared.dynamicLibrary(
            named: "LateReferents",
            language: .swift,
            source: """
            struct Hidden { var number: Int }
            public struct Holder { var hidden: Hidden? }
            nonisolated(unsafe) public var zeroFilledMemory = InlineArray<0x40000, UInt8>(repeating: 0)
            """,
            arguments: ["-swift-version", "5", "-target", "arm64-apple-macosx26.0"] + ["__const", "__constg_swiftt"].flatMap { section in
                ["-Xlinker", "-rename_section", "-Xlinker", "__TEXT", "-Xlinker", section, "-Xlinker", "__RODATA", "-Xlinker", section]
            }
        ))
        let late = try #require(file.segments64.first { $0.segmentName == "__RODATA" })
        try #require(late.virtualMemoryAddress != late.fileOffset, "the segment is not displaced, so this shows nothing")
        let hidden = try #require(try file.swift.typeContextDescriptors.first { try $0.namedContextDescriptor.name(in: file.context) == "Hidden" })
        let references = SymbolicManglingIndex.shared.references(to: hidden.typeContextDescriptor.offset, in: file)
        #expect(!references.isEmpty, "\(SymbolicManglingIndex.shared.references(in: file).map { String($0.referencedOffset, radix: 16) })")
        #expect(SymbolicManglingIndex.shared.referentNode(forContextDescriptorAt: hidden.typeContextDescriptor.offset, in: file) != nil)
    }
}
