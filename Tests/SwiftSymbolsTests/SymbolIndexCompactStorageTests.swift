@_spi(Internals) import MachOSymbols
import Foundation
import Testing
import MachOKit
@_spi(Internals) @_spi(Storage) import Demangling
@_spi(Internals) @testable import SwiftSymbols
@testable import SwiftSectionTestingSupport
import SwiftSectionFixtureSupport
import OrderedCollections

/// Pins the compact storage of a symbol index (RuntimeViewer's
/// index-memory-slimming proposal) to what the storage it replaced answered:
/// the offset index flattened into a sorted table, each row's root node kept
/// as a raw `UInt32`, and the per-kind row lists rebuilt to their element
/// count. Each test derives the old answer independently — from the sweep,
/// from a walk over the table's entries, from every row's own tree — and
/// compares the store's answer with it.
@Suite
final class SymbolIndexCompactStorageTests: MachOFileTests, @unchecked Sendable {
    override class var fileName: MachOFileName { .SwiftFixture }

    private var storage: SwiftSymbolIndexStore.Storage {
        get throws {
            try #require(SwiftSymbolIndexStore.shared.storage(in: machOFile))
        }
    }

    // MARK: - Offset table

    /// The store keeps the table the sweep froze, offset for offset and row
    /// for row: the offsets ascending, each offset's rows in the order the
    /// sweep filed them.
    @Test func offsetTableIsTheSweepsTable() throws {
        let storage = try storage
        let sweptTable = SymbolSweep(sweeping: machOFile, routing: SwiftSymbolTableRouting())[.swift].rowOffsetTable
        #expect(storage.symbolRowsByOffset.offsetCount == sweptTable.offsetCount)
        #expect(storage.symbolRowsByOffset.offsets == sweptTable.offsets)
        #expect(storage.symbolRowsByOffset.offsets == storage.symbolRowsByOffset.offsets.sorted())
        for ((storedOffset, storedRows), (sweptOffset, sweptRows)) in zip(storage.symbolRowsByOffset, sweptTable) {
            #expect(storedOffset == sweptOffset)
            #expect(Array(storedRows) == Array(sweptRows), "offset \(storedOffset)")
        }
    }

    /// `offset(ofSymbolNamed:in:)` answers through the table's binary search;
    /// the answer must be the one a walk over every entry of the table
    /// gives: the row's canonical offset when the row is filed there, and
    /// `nil` when a later symbol of the same name moved the row's offset
    /// away from where it is filed.
    @Test func offsetOfSymbolNamedAgreesWithAWalkOverTheTable() throws {
        let storage = try storage
        struct FiledRow: Hashable {
            let offset: Int
            let row: UInt32
        }
        var filedRows: Set<FiledRow> = []
        for (offset, rows) in storage.symbolRowsByOffset {
            for row in rows {
                filedRows.insert(FiledRow(offset: offset, row: row))
            }
        }
        try #require(!filedRows.isEmpty)

        var checkedRowCount = 0
        for row in 0 ..< UInt32(storage.symbolTable.rowCount) {
            let name = storage.symbolTable.materializedName(atRow: row)
            let canonicalOffset = storage.symbolTable.canonicalOffset(atRow: row)
            let expectedOffset: Int? = filedRows.contains(FiledRow(offset: canonicalOffset, row: row)) ? canonicalOffset : nil
            #expect(SwiftSymbolIndexStore.shared.offset(ofSymbolNamed: name, in: machOFile) == expectedOffset, "row \(row) (\(name))")
            checkedRowCount += 1
        }
        #expect(checkedRowCount > 0)
    }

    /// An offset no row is filed under answers no symbols, as a missing
    /// dictionary key did.
    @Test func anOffsetWithoutRowsAnswersNothing() throws {
        let storage = try storage
        let offsets = storage.symbolRowsByOffset.offsets
        let lastOffset = try #require(offsets.last)
        let offsetsBeforeAGap = zip(offsets, offsets.dropFirst()).filter { pair in pair.1 - pair.0 > 1 }.prefix(10).map { pair in pair.0 }
        try #require(!offsetsBeforeAGap.isEmpty)
        let unfiledOffsets = [-1, lastOffset + 1] + offsetsBeforeAGap.map { $0 + 1 }
        for unfiledOffset in unfiledOffsets {
            #expect(storage.symbolRowsByOffset.rows(atOffset: unfiledOffset).isEmpty)
            #expect(SwiftSymbolIndexStore.shared.symbols(for: unfiledOffset, in: machOFile) == nil, "offset \(unfiledOffset)")
        }
    }

    // MARK: - Root node indexes

    /// A row's root node index reads back as it was recorded, and a row
    /// never recorded reads as `nil`.
    @Test func rootNodeIndexesRoundTripThroughTheirRawValues() {
        var table = RootNodeIndexTable(rowCount: 5)
        let recordedRawValues: [Int: UInt32] = [0: 0, 2: 41, 4: UInt32.max - 1]
        for (row, rawValue) in recordedRawValues {
            table.setRootNodeIndex(NodeStore.NodeIndex(rawValue: rawValue), forRow: row)
        }
        #expect(table.count == 5)
        for row in 0 ..< 5 {
            #expect(table[row]?.rawValue == recordedRawValues[row], "row \(row)")
        }
        #expect(table[0] == NodeStore.NodeIndex(rawValue: 0))
        #expect(table[1] == nil)
        #expect(table[3] == nil)
    }

    /// Four bytes a row, half of what a `[NodeStore.NodeIndex?]` spent.
    @Test func rootNodeIndexesTakeFourBytesARow() throws {
        let rootNodeIndexes = try storage.rootNodeIndexByTableRow
        try #require(rootNodeIndexes.count > 0)
        let freshlyAllocatedCapacity = [UInt32](repeating: 0, count: rootNodeIndexes.count).capacity
        #expect(rootNodeIndexes.retainedByteCount == freshlyAllocatedCapacity * MemoryLayout<UInt32>.stride)
        #expect(MemoryLayout<NodeStore.NodeIndex?>.stride == 8)
    }

    /// Every row's stored root is the tree of the row's own name, through
    /// the index the store hands out: a rejected name has none, and the
    /// rest read the same node they were interned as.
    @Test func everyStoredRootIsTheTreeOfItsRowsName() throws {
        let storage = try storage
        let symbolTable = storage.symbolTable
        #expect(storage.rootNodeIndexByTableRow.count == symbolTable.rowCount)
        var comparedTreeCount = 0
        var mismatchedRows: [Int] = []
        for row in 0 ..< symbolTable.rowCount {
            let expectedTree = try? demangleAsNodeTransient(symbolTable.materializedName(atRow: UInt32(row)))
            switch (storage.rootNodeIndexByTableRow[row], expectedTree) {
            case (nil, nil):
                continue
            case (let rootNodeIndex?, let expectedTree?):
                if storage.nodeStore.reference(at: rootNodeIndex).structurallyEquals(expectedTree) {
                    comparedTreeCount += 1
                } else {
                    mismatchedRows.append(row)
                }
            default:
                mismatchedRows.append(row)
            }
        }
        #expect(comparedTreeCount > 0)
        #expect(mismatchedRows.isEmpty, "rows whose stored root is not their own name's tree: \(mismatchedRows.prefix(20))")
    }

    // MARK: - Rows by kind

    /// The per-kind lists hold what the sweep always filed — every row whose
    /// tree is a `global`, under the kind of the global's first child, the
    /// kinds in the order first met and each list in row order — so
    /// `allSymbols`, `symbolsByKind`, `symbols(of:)` and the import order
    /// read from them are unchanged.
    @Test func rowsByKindListWhatTheSweepFiled() throws {
        let storage = try storage
        var expectedRowsByKind: OrderedDictionary<Node.Kind, [UInt32]> = [:]
        for row in 0 ..< storage.rootNodeIndexByTableRow.count {
            guard let rootNodeIndex = storage.rootNodeIndexByTableRow[row] else { continue }
            let rootNode = storage.nodeStore.reference(at: rootNodeIndex)
            guard rootNode.kind == .global, let firstChild = rootNode.children.first else { continue }
            expectedRowsByKind[firstChild.kind, default: []].append(UInt32(row))
        }
        try #require(!expectedRowsByKind.isEmpty)
        #expect(Array(storage.symbolRowsByKind.keys) == Array(expectedRowsByKind.keys))
        for (kind, expectedRows) in expectedRowsByKind {
            #expect(storage.symbolRowsByKind[kind] == expectedRows, "kind \(kind)")
        }
    }

    /// Each per-kind list keeps no more room than a list of its length
    /// allocated afresh: the slack its appends doubled into is gone.
    @Test func rowsByKindKeepNoSlack() throws {
        let storage = try storage
        try #require(!storage.symbolRowsByKind.isEmpty)
        for (kind, rows) in storage.symbolRowsByKind {
            let freshlyAllocatedCapacity = [UInt32](repeating: 0, count: rows.count).capacity
            #expect(rows.capacity == freshlyAllocatedCapacity, "kind \(kind): \(rows.count) rows, capacity \(rows.capacity), fresh \(freshlyAllocatedCapacity)")
        }
    }

    /// The copy keeps the elements and their order, and drops the slack.
    @Test func compactingAnArrayKeepsItsElements() {
        var grownRows: [UInt32] = []
        for row in 0 ..< UInt32(1_000) {
            grownRows.append(row * 3)
        }
        let compactedRows = grownRows.compactedToCount()
        #expect(compactedRows == grownRows)
        #expect(compactedRows.capacity == [UInt32](repeating: 0, count: grownRows.count).capacity)
        #expect([UInt32]().compactedToCount().isEmpty)
    }
}
