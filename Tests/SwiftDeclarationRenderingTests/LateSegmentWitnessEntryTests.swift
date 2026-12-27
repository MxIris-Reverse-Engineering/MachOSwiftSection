import Foundation
import Testing
import MachOKit
import MachOFoundation
@_spi(Internals) import SwiftDeclarationRendering
import SwiftSectionFixtureSupport

/// An async function's record behind zero-filled memory. Its address, a witness
/// slot's, is a distance from the image's start; taken for a place in the file it
/// read other bytes, and named a function that is not the witness's.
@Suite
struct LateSegmentWitnessEntryTests {
    @Test func anAsyncFunctionsRecordLeadsToItsCode() throws {
        let file = try MachOFile(url: FixtureCompiler.shared.dynamicLibrary(
            named: "LateFunctionPointers",
            language: .swift,
            source: """
            public func run() async -> Int { 7 }
            nonisolated(unsafe) public var zeroFilledMemory = InlineArray<0x40000, UInt8>(repeating: 0)
            """,
            arguments: ["-swift-version", "5", "-target", "arm64-apple-macosx26.0", "-Xlinker", "-rename_section", "-Xlinker", "__TEXT", "-Xlinker", "__const", "-Xlinker", "__RODATA", "-Xlinker", "__const"]
        ))
        let late = try #require(file.segments64.first { $0.segmentName == "__RODATA" })
        try #require(late.virtualMemoryAddress != late.fileOffset, "the segment is not displaced, so this shows nothing")
        let record = try #require(file.symbols.first { $0.name.hasSuffix("3runSiyYaFTu") })
        try #require(record.offset >= late.virtualMemoryAddress, "the record does not lie in the displaced segment")
        let function = try #require(file.symbols.first { $0.name.hasSuffix("3runSiyYaF") })
        #expect(ConformanceWitnessSites.entryCandidates(forWitnessAt: UInt64(record.offset), recordKind: .asyncFunctionPointer, in: file) == [UInt64(function.offset)])
    }
}
