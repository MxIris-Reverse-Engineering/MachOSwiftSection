import Foundation
import Testing
import MachOKit
import MachOFoundation
@testable import SwiftSectionTestingSupport
import SwiftSectionFixtureSupport

/// How a position in the fixture is spelled in the walk's snapshots.
@Suite
final class FixturePositionSymbolizerTests: MachOSwiftSectionFixtureTests, @unchecked Sendable {
    private static let structTestDescriptorSymbol = "_$s15SymbolTestsCore7StructsO10StructTestVMn"

    private func symbolOffset(named name: String) throws -> Int {
        try #require(machOFile.symbols.first { $0.name == name && $0.nlist.flags?.stab == nil }).offset
    }

    private func section(named name: String) throws -> Section64 {
        try #require(machOFile.sections64.first { $0.sectionName == name })
    }

    @Test func aRecordWithItsOwnSymbolReadsAsThatSymbol() throws {
        let symbolizer = try FixturePositionSymbolizer(machOFile: machOFile, recordStarts: [:])
        let offset = try symbolOffset(named: Self.structTestDescriptorSymbol)

        #expect(symbolizer.position(ofOffset: offset) == .symbol(name: Self.structTestDescriptorSymbol, delta: 0))
    }

    @Test func aTrailingRecordReadsAsItsOwnersSymbolPlusDelta() throws {
        let symbolizer = try FixturePositionSymbolizer(machOFile: machOFile, recordStarts: [:])
        let offset = try symbolOffset(named: Self.structTestDescriptorSymbol)

        #expect(symbolizer.position(ofOffset: offset + 0x10) == .symbol(name: Self.structTestDescriptorSymbol, delta: 0x10))
        #expect(symbolizer.position(ofOffset: offset + 0x10).description == "\(Self.structTestDescriptorSymbol) + 0x10")
    }

    @Test func aRecordOfASectionWithoutSymbolsReadsAsItsIndex() throws {
        let capture = try section(named: "__swift5_capture")
        let symbolizer = try FixturePositionSymbolizer(
            machOFile: machOFile,
            recordStarts: ["__swift5_capture": [capture.address, capture.address + 0x20]]
        )

        #expect(symbolizer.position(ofOffset: capture.address + 0x24) == .sectionRecord(section: "__swift5_capture", index: 1, delta: 4))
        #expect(symbolizer.position(ofOffset: capture.address).description == "__swift5_capture[0]")
    }

    @Test func aSymbolBeforeTheHoldingRecordDoesNotNameIt() throws {
        let offset = try symbolOffset(named: Self.structTestDescriptorSymbol)
        let constant = try section(named: "__constg_swiftt")
        let symbolizer = try FixturePositionSymbolizer(
            machOFile: machOFile,
            recordStarts: ["__constg_swiftt": [offset + 0x8]]
        )

        #expect(symbolizer.position(ofOffset: offset + 0xc) == .sectionRecord(section: constant.sectionName, index: 0, delta: 4))
    }

    @Test func aZeroOffsetReadsAsNone() throws {
        let symbolizer = try FixturePositionSymbolizer(machOFile: machOFile, recordStarts: [:])

        #expect(symbolizer.position(ofOffset: 0) == .none)
        #expect(symbolizer.position(ofOffset: 0).description == "none")
    }
}
