@_spi(Internals) import Demangling

// How Swift 4.0 mangled variables and their accessors. The rest of its grammar
// is read by the demangler of today, but these operators are not: a variable
// was `v` and is `vp`, a getter was `fg` and is `vg`, and so for every accessor.
// Those of a subscript were the same, with `subscript` for a name.

extension Swift3Mangling {
    /// More than any name of the archived systems needs, which is one.
    private static let largestRespellingCount = 16
    /// How many operators are tried for one that was read as another.
    private static let largestCandidateCount = 8

    private enum Reading {
        case node(Node)
        /// How many bytes were read when the name made no sense.
        case stopped(at: Int)
    }

    /// The tree of a whole mangled name as the demangler has it, whatever
    /// Swift 4.0 wrote for its accessors.
    ///
    /// The name is read as it is. Where the reading stops, the operator just
    /// read is written as today, and the name is read again. That way no part
    /// of an identifier is taken for an operator.
    static func demangledNode(of mangledName: String) throws -> Node {
        guard mangledName.hasPrefix(swift4Prefix) else {
            return try demangleAsNodeTransient(mangledName)
        }
        var bytes = Array(mangledName.utf8)
        var currentReading = reading(of: bytes)
        for _ in 0 ..< largestRespellingCount {
            guard case .stopped(let offset) = currentReading else { break }
            let respelling = candidateSpellings(of: bytes, readUpTo: offset).lazy
                .map { (bytes: $0, reading: Self.reading(of: $0)) }
                .first { candidate in
                    switch candidate.reading {
                    case .node: true
                    // Further on in the name, an inserted letter aside.
                    case .stopped(let newOffset): newOffset - candidate.bytes.count > offset - bytes.count
                    }
                }
            guard let respelling else { break }
            (bytes, currentReading) = respelling
        }
        guard case .node(let node) = currentReading else {
            throw UnreadableRecordError(reason: "'\(mangledName)' cannot be demangled")
        }
        return node
    }

    private static func reading(of bytes: [UInt8]) -> Reading {
        do throws(DemanglingError) {
            let node = try demangleAsNodeTransient(String(decoding: bytes, as: UTF8.self))
            return misreadAccessorOffset(in: bytes, readAs: node).map(Reading.stopped) ?? .node(node)
        } catch {
            return .stopped(at: error.offset ?? bytes.count)
        }
    }

    /// `fm` and `fW` are something else today, a macro and what a property
    /// wrapper is made with. Neither was there in Swift 4.0.
    private static func misreadAccessorOffset(in bytes: [UInt8], readAs node: Node) -> Int? {
        guard !offsets(ofMisreadAccessorsIn: bytes[...]).isEmpty else { return nil }
        let finder = MisreadAccessorFinder()
        _ = finder.rewrite(node)
        return finder.hasFoundAccessor ? bytes.count : nil
    }

    private static func offsets(ofMisreadAccessorsIn bytes: ArraySlice<UInt8>) -> [Int] {
        bytes.indices.dropLast().filter { index in
            bytes[index] == UInt8(ascii: "f") && (bytes[index + 1] == UInt8(ascii: "m") || bytes[index + 1] == UInt8(ascii: "W"))
        }
    }

    /// The name with one operator written as today, for each operator that can
    /// be the one the reading stopped for.
    private static func candidateSpellings(of bytes: [UInt8], readUpTo offset: Int) -> [[UInt8]] {
        guard offset >= 2, offset <= bytes.count else { return [] }
        let first = bytes[offset - 2]
        let second = bytes[offset - 1]
        var respellings: [[UInt8]] = []

        // `fg`, `fs`, `fG`, `fw`, and `fau` or `flu`, which are over after two
        // letters.
        if first == UInt8(ascii: "f"), "gsGwal".utf8.contains(second) {
            respellings.append(replacing(UInt8(ascii: "v"), at: offset - 2, in: bytes))
        }
        // `vWvd`, the offset of a stored property: `vW` is an accessor now, and
        // the next `v` a variable without a type.
        if offset >= 3, bytes[offset - 3] == UInt8(ascii: "v"), first == UInt8(ascii: "W"), second == UInt8(ascii: "v") {
            respellings.append(inserting(UInt8(ascii: "p"), at: offset - 2, in: bytes))
        }
        // A variable with something else than an accessor behind it, or nothing.
        if first == UInt8(ascii: "v") {
            respellings.append(inserting(UInt8(ascii: "p"), at: offset - 1, in: bytes))
        }
        if second == UInt8(ascii: "v"), offset == bytes.count {
            respellings.append(inserting(UInt8(ascii: "p"), at: offset, in: bytes))
        }
        // An accessor misread before, the last one first.
        for accessorOffset in offsets(ofMisreadAccessorsIn: bytes[..<offset]).suffix(largestCandidateCount).reversed() {
            respellings.append(replacing(UInt8(ascii: "v"), at: accessorOffset, in: bytes))
        }
        return respellings
    }

    private static func replacing(_ byte: UInt8, at offset: Int, in bytes: [UInt8]) -> [UInt8] {
        var bytes = bytes
        bytes[offset] = byte
        return bytes
    }

    private static func inserting(_ byte: UInt8, at offset: Int, in bytes: [UInt8]) -> [UInt8] {
        var bytes = bytes
        bytes.insert(byte, at: offset)
        return bytes
    }
}

/// Looks for what no name of Swift 4.0 can have, at each node once: the parts
/// of a name that are repeated are one node, which a walk along every path
/// would come by again and again.
private final class MisreadAccessorFinder: Node.Rewriter {
    private(set) var hasFoundAccessor = false

    override func visit(_ node: Node) -> Node {
        if node.kind == .macro || node.kind == .propertyWrapperInitFromProjectedValue {
            hasFoundAccessor = true
        }
        return node
    }
}

extension DemanglingError {
    /// How many bytes of the name were read, where the error says it.
    fileprivate var offset: Int? {
        switch self {
        case .unexpected(let offset), .matchFailed(_, let offset), .expectedInt(let offset), .endedPrematurely(_, let offset),
             .searchFailed(_, let offset), .integerOverflow(let offset):
            offset
        case .utf8ParseError, .punycodeParseError, .unimplementedFeature, .requiredNonOptional, .invalidSwiftMangledName:
            nil
        }
    }
}
