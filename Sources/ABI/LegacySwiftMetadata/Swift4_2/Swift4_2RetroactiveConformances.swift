@_spi(Internals) import Demangling
import FoundationToolbox

extension Swift4_2MangledName {
    /// The name in a spelling Swift 5 reads.
    ///
    /// A generic argument whose conformance is declared neither with the type
    /// nor with the protocol has that conformance written behind the
    /// arguments. Swift 4.2 writes `<type><protocol><module>g_`, and Swift 5
    /// reads only `<type><protocol><module>yHCg_`. A Swift 5 compiler does not
    /// even mention such a conformance to a protocol from C, so it is left out
    /// where that is possible. It is not where something behind it goes by its
    /// place among all that was named before: that would then be something
    /// else, and the conformance stays, in the new spelling.
    ///
    /// Throws for a conformance that is not understood. A name that cannot be
    /// read for another reason is left as it is.
    func respellingRetroactiveConformances() throws -> Self {
        guard let spelling = try Spelling(respelling: text, of: .type) else { return self }
        return Self(address: address, text: spelling.text, references: spelling.referenceIndices.map { references[$0] }, isRespelled: true)
    }
}

/// Gives the symbols of a Swift 4.2 image names Swift 5 reads, where a
/// retroactive conformance is in the way (see
/// ``Swift4_2MangledName/respellingRetroactiveConformances()``). Without a name
/// that can be read, the member a symbol is all there is of would be gone.
@Loggable(.private, subsystem: "com.machoswiftsection.legacy-swift-metadata", category: "Swift4_2SymbolRespeller")
struct Swift4_2SymbolRespeller {
    /// What the names begin with in a file. It stays: Swift 5 reads it as its
    /// own, `_$s`.
    private static let symbolPrefix = "_$S"

    private struct Renaming {
        var currentNames: [String: String] = [:]
        var unreadableNameCount = 0
    }

    /// Renames the symbols and exports of `symbolTable`. A name that cannot be
    /// read in the new spelling either stays as it is; how many do is logged,
    /// and is no skipped record.
    func renameSymbols(in symbolTable: inout SymbolTableRewriter) {
        let imagePath = symbolTable.imagePath
        symbolTable.rename(definitionsWithPrefix: Self.symbolPrefix) { names in
            // One change of threads for all of them, where one is needed.
            let renaming = StackSafeExecutor.withLargeStack {
                names.reduce(into: Renaming()) { partialRenaming, name in
                    do {
                        partialRenaming.currentNames[name] = try Self.currentName(ofSymbol: name)
                    } catch {
                        partialRenaming.unreadableNameCount += 1
                    }
                }
            }
            if renaming.unreadableNameCount > 0 {
                #log(.info, "\(renaming.unreadableNameCount, privacy: .public) Swift symbols of \(imagePath, privacy: .public) keep their names, which have a retroactive conformance in them that is not understood")
            }
            return renaming.currentNames
        }
    }

    /// The name to give the symbol called `symbolName` in a file; `nil` for one
    /// without such a conformance, and for one that is read as it is or cannot
    /// be read for another reason. Throws for a conformance that is not
    /// understood.
    static func currentName(ofSymbol symbolName: String) throws -> String? {
        // A symbol has nothing to look a reference up in.
        guard symbolName.utf8.allSatisfy({ $0 > Spelling.highestControlByte }) else { return nil }
        return try Spelling(respelling: symbolName, of: .symbol)?.text
    }
}

/// The text of a mangled name while it is changed, which keeps track of the
/// references left in it.
private struct Spelling {
    enum Subject {
        /// A type as a record spells it, without a prefix.
        case type
        /// The symbol of any declaration, with its prefix.
        case symbol
    }

    private struct Element {
        let byte: UInt8
        /// Set for the control byte of a reference: which of the name's it is.
        let referenceIndex: Int?
    }

    static let highestControlByte: UInt8 = 0x1F
    private static let highestConformanceCount = 32
    /// Finding out where a conformance begins takes as many tries as there are
    /// characters in front of its end.
    private static let longestShortenedText = 1 << 10

    private let subject: Subject
    private var elements: [Element]
    /// Where each conformance completed here ends, in order.
    private var conformanceEnds: [Int] = []

    /// The spelling Swift 5 reads of a name it does not, for the sake of its
    /// retroactive conformances; `nil` when these are not what is wrong with
    /// it, or nothing is.
    init?(respelling text: String, of subject: Subject) throws {
        guard Self.mayHaveRetroactiveConformance(text) else { return nil }
        self.init(text, of: subject)
        guard let node = try completeConformances() else { return nil }
        if text.utf8.count <= Self.longestShortenedText {
            removeConformances(from: node)
        }
    }

    private init(_ text: String, of subject: Subject) {
        self.subject = subject
        var referenceCount = 0
        elements = text.utf8.map { byte in
            guard byte <= Self.highestControlByte else { return Element(byte: byte, referenceIndex: nil) }
            defer { referenceCount += 1 }
            return Element(byte: byte, referenceIndex: referenceCount)
        }
    }

    /// Whether there is a `g` with an index behind it.
    private static func mayHaveRetroactiveConformance(_ text: String) -> Bool {
        var isIndex = false
        for byte in text.utf8 {
            switch byte {
            case UInt8(ascii: "g"): isIndex = true
            case UInt8(ascii: "_") where isIndex: return true
            case UInt8(ascii: "0") ... UInt8(ascii: "9"): break
            default: isIndex = false
            }
        }
        return false
    }

    var text: String {
        String(decoding: elements.map(\.byte), as: UTF8.self)
    }

    var referenceIndices: [Int] {
        elements.compactMap(\.referenceIndex)
    }

    private func demangled() throws(DemanglingError) -> Node {
        guard subject == .type else { return try demangleAsNodeTransient(text) }
        // Named after the reference, not after its place, which changes.
        let placeholders = referenceIndices.map { referenceIndex in
            Swift4_2MangledName.Placeholder(name: String(referenceIndex), nestingDepth: Swift4_2MangledName.deepestNesting)
        }
        return try Swift4_2MangledName.typeNode(of: text, placeholders: placeholders)
    }

    /// Writes `yHC` in front of each conformance's index and returns what the
    /// name then stands for; `nil` when it had none to complete.
    private mutating func completeConformances() throws -> Node? {
        let currentOperator = "yHC".utf8.map { Element(byte: $0, referenceIndex: nil) }
        while true {
            do throws(DemanglingError) {
                let node = try demangled()
                return conformanceEnds.isEmpty ? nil : node
            } catch {
                // The demangler stops right behind the index.
                guard case .unexpected(let position) = error, let start = startOfConformanceIndex(endingAt: position), conformanceEnds.count < Self.highestConformanceCount else {
                    guard !conformanceEnds.isEmpty else { return nil }
                    throw UnreadableRecordError(reason: "the mangled name has a retroactive conformance in it that is not understood")
                }
                elements.insert(contentsOf: currentOperator, at: start)
                conformanceEnds.append(position + currentOperator.count)
            }
        }
    }

    /// Where the `g` is of the `g_` or `g0_` in front of `position`.
    private func startOfConformanceIndex(endingAt position: Int) -> Int? {
        guard position > 0, position <= elements.count, elements[position - 1].byte == UInt8(ascii: "_") else { return nil }
        let digits = UInt8(ascii: "0") ... UInt8(ascii: "9")
        guard let start = elements[..<(position - 1)].lastIndex(where: { !digits.contains($0.byte) }), elements[start].byte == UInt8(ascii: "g") else { return nil }
        return start
    }

    /// Takes out the conformances without which the name still stands for
    /// `node`. Where one begins only shows in what is left without it.
    private mutating func removeConformances(from node: Node) {
        let remover = RetroactiveConformanceRemover()
        let intendedNode = remover.rewrite(node)
        // From the last, so that the places of the others stay. It may have
        // some of them inside.
        while let end = conformanceEnds.popLast() {
            for start in (0 ..< end).reversed() {
                var shortenedSpelling = self
                shortenedSpelling.elements.removeSubrange(start ..< end)
                guard let shortenedNode = try? shortenedSpelling.demangled(), remover.rewrite(shortenedNode) == intendedNode else { continue }
                elements = shortenedSpelling.elements
                conformanceEnds.removeAll { $0 > start }
                break
            }
        }
    }
}

/// Leaves a bound generic type its type and its arguments.
private final class RetroactiveConformanceRemover: Node.Rewriter {
    override func visit(_ node: Node) -> Node {
        let children = node.children.filter { child in
            !(child.kind == .typeList && child.children.first?.kind == .retroactiveConformance)
        }
        return children.count == node.children.count ? node : .createTransient(kind: node.kind, children: children)
    }
}
