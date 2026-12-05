import Foundation
import MachOKit

/// Spells a position in the SymbolTestsCore fixture as a ``FixturePosition``.
///
/// The rule, for a position inside a section:
///
/// 1. Find the record of that section holding the position, when the walk
///    recorded where that section's records start (``init(machOFile:recordStarts:)``).
/// 2. Find the nearest symbol of the same section at or before the position,
///    a Swift (`$s`) name preferred over another name at the same address,
///    assembler-local labels (`ltmp…`, `l_…`, `___unnamed_…`) never used.
/// 3. That symbol names the position when it lies inside the holding record
///    (or when the section's records were not recorded): `symbol + delta`.
///    Otherwise the holding record does: `section[index] + delta`.
///
/// A position is the offset the readers report; the fixture is a dylib whose
/// every segment lies at the same offset in the file as in memory, which the
/// initializer checks, so a symbol's address is such an offset too.
package struct FixturePositionSymbolizer: Sendable {
    private struct SectionRange: Sendable {
        let name: String
        let range: Range<Int>
        /// Symbol addresses of this section, ascending.
        let symbolAddresses: [Int]
        /// The name each of `symbolAddresses` spells.
        let symbolNames: [String]
        /// Record starts of this section, ascending, when the walk recorded them.
        let recordStarts: [Int]?
    }

    package enum SymbolizerError: Error, CustomStringConvertible {
        case segmentNotMappedAtItsFileOffset(segment: String, address: Int, fileOffset: Int)

        package var description: String {
            switch self {
            case .segmentNotMappedAtItsFileOffset(let segment, let address, let fileOffset):
                return "segment \(segment) lies at 0x\(String(address, radix: 16)) in memory but 0x\(String(fileOffset, radix: 16)) in the file; positions and symbol addresses would not agree"
            }
        }
    }

    private let sections: [SectionRange]

    /// - Parameter recordStarts: the offsets at which the walk found each
    ///   record, by section name (`__swift5_capture`).
    package init(machOFile: MachOFile, recordStarts: [String: [Int]]) throws {
        for segment in machOFile.segments64 where segment.fileSize > 0 && segment.segmentName != "__LINKEDIT" {
            guard segment.virtualMemoryAddress == segment.fileOffset else {
                throw SymbolizerError.segmentNotMappedAtItsFileOffset(
                    segment: segment.segmentName,
                    address: segment.virtualMemoryAddress,
                    fileOffset: segment.fileOffset
                )
            }
        }

        var symbolsByAddress: [Int: String] = [:]
        for symbol in machOFile.symbols {
            guard symbol.nlist.flags?.stab == nil, symbol.nlist.sectionNumber != nil else { continue }
            let name = symbol.name
            guard Self.isMeaningful(name) else { continue }
            let address = symbol.offset
            if let existing = symbolsByAddress[address], Self.prefers(existing, over: name) { continue }
            symbolsByAddress[address] = name
        }
        let sortedSymbols = symbolsByAddress.sorted { $0.key < $1.key }

        sections = machOFile.sections64.map { section in
            let range = section.address ..< section.address + section.size
            let symbols = sortedSymbols.filter { range.contains($0.key) }
            return SectionRange(
                name: section.sectionName,
                range: range,
                symbolAddresses: symbols.map(\.key),
                symbolNames: symbols.map(\.value),
                recordStarts: recordStarts[section.sectionName].map { Array(Set($0)).sorted() }
            )
        }
    }

    package func position(ofOffset offset: Int) -> FixturePosition {
        guard offset != 0 else { return .none }
        guard let section = sections.first(where: { $0.range.contains(offset) }) else {
            return .outsideSections(offset: offset)
        }
        let symbol = Self.lastIndex(of: section.symbolAddresses, atOrBefore: offset).map { index in
            (address: section.symbolAddresses[index], name: section.symbolNames[index])
        }

        if let recordStarts = section.recordStarts,
           let recordIndex = Self.lastIndex(of: recordStarts, atOrBefore: offset) {
            let recordStart = recordStarts[recordIndex]
            if let symbol, symbol.address >= recordStart {
                return .symbol(name: symbol.name, delta: offset - symbol.address)
            }
            return .sectionRecord(section: section.name, index: recordIndex, delta: offset - recordStart)
        }
        if let symbol {
            return .symbol(name: symbol.name, delta: offset - symbol.address)
        }
        return .section(name: section.name, delta: offset - section.range.lowerBound)
    }

    // MARK: - Symbol choice

    private static func isMeaningful(_ name: String) -> Bool {
        !(name.hasPrefix("ltmp") || name.hasPrefix("l_") || name.hasPrefix("L") || name.hasPrefix("___unnamed_"))
    }

    /// Whether `existing` stays the name of an address `candidate` also names:
    /// a Swift name beats any other, then the shorter, then the lesser.
    private static func prefers(_ existing: String, over candidate: String) -> Bool {
        let existingIsSwift = existing.hasPrefix("_$s")
        let candidateIsSwift = candidate.hasPrefix("_$s")
        if existingIsSwift != candidateIsSwift { return existingIsSwift }
        if existing.count != candidate.count { return existing.count < candidate.count }
        return existing < candidate
    }

    // MARK: - Searching sorted arrays

    private static func lastIndex(of sortedValues: [Int], atOrBefore value: Int) -> Int? {
        var lowerBound = 0
        var upperBound = sortedValues.count
        while lowerBound < upperBound {
            let middle = (lowerBound + upperBound) / 2
            if sortedValues[middle] <= value { lowerBound = middle + 1 } else { upperBound = middle }
        }
        return lowerBound == 0 ? nil : lowerBound - 1
    }

}
