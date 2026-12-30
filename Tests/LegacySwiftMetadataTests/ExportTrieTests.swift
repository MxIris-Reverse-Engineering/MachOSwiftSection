import Foundation
@testable import LegacySwiftMetadata
@_spi(Support) import MachOKit
import Testing

/// What MachOKit reads of an export, for comparing two of them.
struct ExportDescription: Hashable {
    let name: String
    var offset: Int?
    let flags: Int32
    let ordinal: UInt?
    let importedName: String?
    let stub: UInt?
    let resolverOffset: UInt?

    init(_ export: ExportedSymbol) {
        name = export.name
        offset = export.offset
        flags = export.flags.rawValue
        ordinal = export.ordinal
        importedName = export.importedName
        stub = export.stub
        resolverOffset = export.resolverOffset
    }
}

@Suite
struct ExportTrieTests {
    /// A trie as a linker may write it, with every name on a branch from the
    /// root, short enough for offsets of one byte.
    private static func trie(_ exports: [(name: String, content: [UInt8])]) throws -> [UInt8] {
        var nodeOffset = 2 + exports.reduce(0) { $0 + $1.name.utf8.count + 2 }
        var root: [UInt8] = [0, UInt8(exports.count)]
        var nodes: [UInt8] = []
        for export in exports {
            root += Array(export.name.utf8) + [0, UInt8(nodeOffset)]
            let node = [UInt8(export.content.count)] + export.content + [0]
            nodes += node
            nodeOffset += node.count
        }
        try #require(nodeOffset < 0x80)
        return root + nodes
    }

    private static func exportsMachOKitReads(in trie: [UInt8]) -> [ExportDescription] {
        DataTrieTree<ExportTrieNodeContent>(data: Data(trie)).exportedSymbols.map(ExportDescription.init)
    }

    static let nameLists: [[String]] = {
        let longBranch = (1 ... 200).map { length in "_" + String(repeating: "a", count: length) }
        // As many branches as ASCII has names for.
        let shortNames = (1 ..< 128).map { character in "_" + String(UnicodeScalar(UInt8(character))) }
        // Offsets of three bytes.
        let manyNames = (0 ..< 20_000).map { index in "_$S7Drawing6CanvasC6member\(index)yyF" }
        let beginningsOfOneAnother = ["_draw", "_drawing", "_drawings", "_dr", "_erase"]
        return [[], ["_draw"], beginningsOfOneAnother, longBranch, shortNames, manyNames]
    }()

    @Test("A trie holds the names it was made from, whatever they have in common", arguments: ExportTrieTests.nameLists)
    func names(names: [String]) throws {
        var trie = try ExportTrie([])
        for (index, name) in names.enumerated() {
            trie.add(name, at: UInt64(index * 0x101))
        }
        let bytes = trie.serialized()
        #expect(bytes.isEmpty == names.isEmpty)
        #expect(bytes.count.isMultiple(of: 8))

        let offsets = Dictionary(uniqueKeysWithValues: names.enumerated().map { ($0.element, $0.offset * 0x101) })
        let readExports = Self.exportsMachOKitReads(in: bytes)
        #expect(readExports.count == names.count)
        #expect(readExports.allSatisfy { $0.flags == 0 && offsets[$0.name] == $0.offset })
        #expect(Set(readExports.map(\.name)) == Set(names))

        let readTrie = try ExportTrie(bytes)
        #expect(readTrie.exports.count == names.count)
        #expect(readTrie.exports.allSatisfy { export in
            export.imageOffset == offsets[String(decoding: export.name, as: UTF8.self)].map { UInt64($0) }
        })
        #expect(!readTrie.isChanged)
    }

    @Test("Of two exports with one name, the first stays")
    func repeatedName() throws {
        var trie = try ExportTrie([])
        trie.add("_draw", at: 1)
        trie.add("_draw", at: 2)
        #expect(Self.exportsMachOKitReads(in: trie.serialized()).map(\.offset) == [1])
    }

    @Test("Only a definition moves; what else the trie says stays")
    func specialExports() throws {
        let bytes = try Self.trie([
            ("_plain", [0x00, 0x50]),
            ("_weak", [0x04, 0x50]),
            ("_thread", [0x01, 0x50]),
            ("_staying", [0x00, 0x51]),
            // The same number, for something else.
            ("_absolute", [0x02, 0x50]),
            ("_reexported", [0x08, 0x02] + Array("_free".utf8) + [0]),
            ("_same_name", [0x08, 0x50, 0]),
            ("_resolved", [0x10, 0x50, 0x20]),
        ])
        let originalExports = Self.exportsMachOKitReads(in: bytes)
        try #require(originalExports.count == 8)
        try #require(originalExports.first { $0.name == "_reexported" }?.importedName == "_free")
        try #require(originalExports.first { $0.name == "_resolved" }?.resolverOffset == 0x20)

        var trie = try ExportTrie(bytes)
        #expect(Set(Self.exportsMachOKitReads(in: trie.serialized())) == Set(originalExports))

        trie.move { $0 == 0x50 ? 0x12345 : nil }
        #expect(trie.isChanged)
        let movedNames: Set = ["_plain", "_weak", "_thread"]
        let expectedExports = originalExports.map { export in
            var export = export
            if movedNames.contains(export.name) {
                export.offset = 0x12345
            }
            return export
        }
        #expect(Set(Self.exportsMachOKitReads(in: trie.serialized())) == Set(expectedExports))
    }

    /// Every node's contents run to the end of the trie, over the nodes behind
    /// it. A small trie comes to any size that way.
    @Test("A trie whose nodes lie on top of one another throws")
    func overlappingNodes() {
        // Two bytes for any number, as no linker would spend on a small one.
        func twoByteNumber(_ value: Int) -> [UInt8] {
            [UInt8(value & 0x7F) | 0x80, UInt8(value >> 7)]
        }
        let nodeCount = 200
        let fillerSize = 1000
        let nodeSize = 2
        let rootSize = 2 + nodeCount * 4
        let size = rootSize + nodeCount * nodeSize + fillerSize
        var root: [UInt8] = [0, UInt8(nodeCount)]
        var nodes: [UInt8] = []
        for index in 0 ..< nodeCount {
            let nodeOffset = rootSize + index * nodeSize
            root += [UInt8(index + 1), 0] + twoByteNumber(nodeOffset)
            nodes += twoByteNumber(size - nodeOffset - nodeSize)
        }
        let bytes: [UInt8] = root + nodes + Array(repeating: 1, count: fillerSize)
        #expect(throws: UnreadableRecordError.self) { try ExportTrie(bytes) }
    }

    @Test("A damaged trie throws", arguments: [
        // A branch back to the root, and one to a node already on another.
        [0, 1, 0x5F, 0, 0],
        [0, 2, 0x5F, 0, 8, 0x60, 0, 8, 0, 0],
        // Cut off in a node's contents, in a label, before and in an offset.
        [0x7F],
        [0, 1, 0x5F],
        [0, 1, 0x5F, 0],
        [0, 1, 0x5F, 0, 0x80],
        // A branch out of the trie.
        [0, 1, 0x5F, 0, 0x7F],
        // More than 64 bits.
        [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x7F, 0],
        // A definition without a place, and nothing but the start of its flags.
        [1, 0, 0],
        [1, 0x80, 0],
    ] as [[UInt8]])
    func damagedTrie(bytes: [UInt8]) {
        #expect(throws: UnreadableRecordError.self) { try ExportTrie(bytes) }
    }
}
