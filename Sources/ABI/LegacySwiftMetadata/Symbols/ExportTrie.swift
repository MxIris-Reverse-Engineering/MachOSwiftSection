import Foundation

/// The names an image exports, read out of its export trie and written back
/// as one.
///
/// What an export says is kept as stored, but for the address of a definition
/// in the image. Reading checks everything and throws an
/// ``UnreadableRecordError`` for a trie no linker writes.
struct ExportTrie {
    struct Export {
        private static let kindMask: UInt64 = 0x3
        private static let absoluteKind: UInt64 = 0x2
        private static let reexportFlag: UInt64 = 0x8
        private static let stubAndResolverFlag: UInt64 = 0x10

        /// Without a terminator.
        fileprivate(set) var name: [UInt8]
        let flags: UInt64
        /// Where the definition is, counted from the image's header; `nil`
        /// for what has no single place in the image: the export of another
        /// image's symbol, of a constant, or of a function its resolver picks.
        fileprivate(set) var imageOffset: UInt64?
        /// What follows, as stored.
        private let trailingContent: [UInt8]

        /// A plain definition.
        fileprivate init(name: [UInt8], imageOffset: UInt64) {
            self.name = name
            flags = 0
            self.imageOffset = imageOffset
            trailingContent = []
        }

        /// Reads what the trie says of `name`.
        fileprivate init(name: [UInt8], content: [UInt8]) throws {
            self.name = name
            var cursor = ExportTrieCursor(bytes: content)
            flags = try cursor.unsignedLEB128()
            let isElsewhere = flags & (Self.reexportFlag | Self.stubAndResolverFlag) != 0 || flags & Self.kindMask == Self.absoluteKind
            imageOffset = try isElsewhere ? nil : cursor.unsignedLEB128()
            trailingContent = cursor.remainingBytes
        }

        fileprivate var content: [UInt8] {
            var content: [UInt8] = []
            content.appendUnsignedLEB128(flags)
            if let imageOffset {
                content.appendUnsignedLEB128(imageOffset)
            }
            return content + trailingContent
        }
    }

    /// The most bytes all names may come to. In a damaged trie every node of
    /// one long branch may be an export, each repeating the names before it.
    private static let largestNameSize = LegacyImage.largestAppendedSize

    private(set) var exports: [Export] = []
    private(set) var isChanged = false

    // MARK: - Reading

    /// Reads a trie; no bytes are one without exports.
    init(_ bytes: [UInt8]) throws {
        guard !bytes.isEmpty else { return }
        var pendingNodes: [(offset: Int, name: [UInt8])] = [(0, [])]
        var visitedOffsets: Set<Int> = []
        var nameSize = 0
        var contentSize = 0
        while let node = pendingNodes.popLast() {
            // A tree has one way to each node; with two, it may loop.
            guard visitedOffsets.insert(node.offset).inserted else {
                throw UnreadableRecordError(reason: "two branches of the export trie lead to the node at \(node.offset)")
            }
            var cursor = ExportTrieCursor(bytes: bytes, offset: node.offset)
            let content = try cursor.nextBytes(count: cursor.unsignedLEB128())
            contentSize += content.count
            // The nodes have the trie to themselves, a part each.
            guard contentSize <= bytes.count else {
                throw UnreadableRecordError(reason: "the nodes of the export trie lie on top of one another")
            }
            if !content.isEmpty {
                try exports.append(Export(name: node.name, content: content))
            }
            // A last node without children may lack even their number.
            guard !cursor.isAtEnd else { continue }

            var children: [(offset: Int, name: [UInt8])] = []
            for _ in try 0 ..< cursor.nextByte() {
                let name: [UInt8] = try node.name + cursor.nullTerminatedBytes()
                guard let offset = try Int(exactly: cursor.unsignedLEB128()), offset < bytes.count else {
                    throw UnreadableRecordError(reason: "a branch of the export trie leads out of it")
                }
                nameSize += name.count
                guard nameSize <= Self.largestNameSize else {
                    throw UnreadableRecordError(reason: "the names in the export trie are too long")
                }
                children.append((offset, name))
            }
            pendingNodes.append(contentsOf: children.reversed())
        }
    }

    // MARK: - Changing

    /// Moves every definition `newImageOffset` has another place for.
    mutating func move(_ newImageOffset: (UInt64) -> UInt64?) {
        for index in exports.indices {
            guard let imageOffset = exports[index].imageOffset.flatMap(newImageOffset) else { continue }
            exports[index].imageOffset = imageOffset
            isChanged = true
        }
    }

    /// The names of the definitions that begin with `prefix`.
    func definitionNames(withPrefix prefix: [UInt8]) -> [String] {
        exports.filter { $0.imageOffset != nil && $0.name.starts(with: prefix) }.map { String(decoding: $0.name, as: UTF8.self) }
    }

    /// Gives every definition the name `newNames` has for its own.
    mutating func rename(_ newNames: [String: String]) {
        for index in exports.indices where exports[index].imageOffset != nil {
            guard let newName = newNames[String(decoding: exports[index].name, as: UTF8.self)] else { continue }
            exports[index].name = Array(newName.utf8)
            isChanged = true
        }
    }

    /// Adds a definition.
    mutating func add(_ name: String, at imageOffset: UInt64) {
        exports.append(Export(name: Array(name.utf8), imageOffset: imageOffset))
        isChanged = true
    }

    // MARK: - Writing

    private struct Node {
        /// What leads here from the node above.
        let label: ArraySlice<UInt8>
        /// What is exported under the name up to here.
        var content: [UInt8] = []
        var children: [Int] = []

        /// How many bytes it takes without the offsets of its children.
        var sizeWithoutOffsets = 0
    }

    /// The exports as a trie, the first of several with one name; no bytes
    /// when there are none.
    ///
    /// The names are sorted once, which puts those with a common beginning
    /// next to one another, and each node stands for one such run.
    func serialized() -> [UInt8] {
        guard !exports.isEmpty else { return [] }
        var nodes = makeNodes()
        for index in nodes.indices {
            let contentSize = nodes[index].content.count
            let labelSize = nodes[index].children.reduce(0) { $0 + nodes[$1].label.count + 1 }
            nodes[index].sizeWithoutOffsets = [UInt8].unsignedLEB128Size(of: contentSize) + contentSize + 1 + labelSize
        }
        let offsets = Self.offsets(of: nodes)

        var bytes: [UInt8] = []
        for node in nodes {
            bytes.appendUnsignedLEB128(UInt64(node.content.count))
            bytes += node.content
            // No more than there are first bytes to tell them apart by.
            bytes.append(UInt8(truncatingIfNeeded: node.children.count))
            for child in node.children {
                bytes += nodes[child].label
                bytes.append(0)
                bytes.appendUnsignedLEB128(UInt64(offsets[child]))
            }
        }
        // Linkers pad the trie to the size of a pointer.
        bytes += repeatElement(0, count: (8 - bytes.count % 8) % 8)
        return bytes
    }

    /// Every node after the one leading to it, the root first.
    private func makeNodes() -> [Node] {
        let sortedExports = exportsSortedByName()
        var nodes = [Node(label: [])]
        // Runs of exports whose names agree in the first `depth` bytes.
        var pendingRuns = [(node: 0, exports: 0 ..< sortedExports.count, depth: 0)]
        while let run = pendingRuns.popLast() {
            var remainingExports = run.exports
            if let first = remainingExports.first, sortedExports[first].name.count == run.depth {
                nodes[run.node].content = sortedExports[first].content
                remainingExports.removeFirst()
            }
            while let first = remainingExports.first {
                let name = sortedExports[first].name
                let end = Self.endOfRun(in: remainingExports) { sortedExports[$0].name[run.depth] == name[run.depth] }
                // What the first and the last agree in, all between do.
                let lastName = sortedExports[end - 1].name
                var depth = run.depth + 1
                while depth < name.count, depth < lastName.count, name[depth] == lastName[depth] {
                    depth += 1
                }
                nodes[run.node].children.append(nodes.count)
                pendingRuns.append((nodes.count, first ..< end, depth))
                nodes.append(Node(label: name[run.depth ..< depth]))
                remainingExports = end ..< remainingExports.upperBound
            }
        }
        return nodes
    }

    /// By the bytes of their names, each name once.
    private func exportsSortedByName() -> [Export] {
        let sortedIndexes = exports.indices.sorted { left, right in
            let order = Self.order(exports[left].name, exports[right].name)
            return order == 0 ? left < right : order < 0
        }
        var sortedExports: [Export] = []
        sortedExports.reserveCapacity(sortedIndexes.count)
        for index in sortedIndexes where sortedExports.last?.name != exports[index].name {
            sortedExports.append(exports[index])
        }
        return sortedExports
    }

    /// Negative when `left` comes first, positive when `right` does.
    private static func order(_ left: [UInt8], _ right: [UInt8]) -> Int {
        left.withUnsafeBytes { leftBytes in
            right.withUnsafeBytes { rightBytes in
                guard let leftStart = leftBytes.baseAddress, let rightStart = rightBytes.baseAddress else {
                    return leftBytes.count - rightBytes.count
                }
                let order = Int(memcmp(leftStart, rightStart, min(leftBytes.count, rightBytes.count)))
                return order == 0 ? leftBytes.count - rightBytes.count : order
            }
        }
    }

    /// Where the run of exports `belongs` holds for ends. It starts with the
    /// first.
    private static func endOfRun(in exports: Range<Int>, where belongs: (Int) -> Bool) -> Int {
        var lastMember = exports.lowerBound
        var end = exports.upperBound
        while end - lastMember > 1 {
            let middle = lastMember + (end - lastMember) / 2
            if belongs(middle) {
                lastMember = middle
            } else {
                end = middle
            }
        }
        return end
    }

    /// Where each node starts. An offset is stored in as many bytes as it
    /// needs, so it depends on the size of the offsets before it: starting
    /// from none, they only grow, and settle in a few passes.
    private static func offsets(of nodes: [Node]) -> [Int] {
        var offsets = Array(repeating: 0, count: nodes.count)
        var isSettled = false
        while !isSettled {
            isSettled = true
            var offset = 0
            for index in nodes.indices {
                if offsets[index] != offset {
                    offsets[index] = offset
                    isSettled = false
                }
                offset += nodes[index].sizeWithoutOffsets
                for child in nodes[index].children {
                    offset += [UInt8].unsignedLEB128Size(of: offsets[child])
                }
            }
        }
        return offsets
    }
}

/// Reads the parts of a trie one after another.
private struct ExportTrieCursor {
    private let bytes: [UInt8]
    private var offset: Int

    init(bytes: [UInt8], offset: Int = 0) {
        self.bytes = bytes
        self.offset = offset
    }

    var isAtEnd: Bool {
        offset >= bytes.count
    }

    var remainingBytes: [UInt8] {
        Array(bytes[offset...])
    }

    private static var truncated: UnreadableRecordError {
        UnreadableRecordError(reason: "the export trie ends within a node")
    }

    mutating func nextByte() throws -> UInt8 {
        guard !isAtEnd else { throw Self.truncated }
        defer { offset += 1 }
        return bytes[offset]
    }

    mutating func nextBytes(count: UInt64) throws -> [UInt8] {
        guard count <= UInt64(bytes.count - offset) else { throw Self.truncated }
        defer { offset += Int(count) }
        return Array(bytes[offset ..< offset + Int(count)])
    }

    mutating func nullTerminatedBytes() throws -> ArraySlice<UInt8> {
        guard let end = bytes[offset...].firstIndex(of: 0) else { throw Self.truncated }
        defer { offset = end + 1 }
        return bytes[offset ..< end]
    }

    mutating func unsignedLEB128() throws -> UInt64 {
        var value: UInt64 = 0
        var shift: UInt64 = 0
        while true {
            let byte = try nextByte()
            let bits = UInt64(byte & 0x7F)
            guard shift < 64, (bits &<< shift) &>> shift == bits else {
                throw UnreadableRecordError(reason: "a number in the export trie is too large")
            }
            value |= bits &<< shift
            guard byte & 0x80 != 0 else { return value }
            shift += 7
        }
    }
}

extension [UInt8] {
    fileprivate static func unsignedLEB128Size(of value: Int) -> Int {
        var size = 1
        var remainingBits = value >> 7
        while remainingBits > 0 {
            size += 1
            remainingBits >>= 7
        }
        return size
    }

    fileprivate mutating func appendUnsignedLEB128(_ value: UInt64) {
        var remainingBits = value
        while remainingBits >= 0x80 {
            append(UInt8(truncatingIfNeeded: remainingBits) | 0x80)
            remainingBits >>= 7
        }
        append(UInt8(truncatingIfNeeded: remainingBits))
    }
}
