@_spi(Internals) import MachOCodeReferences
@_spi(Internals) import ObjCCodeReferences

/// Who calls a function nothing names, and where its address is taken: what
/// tells such a function apart once its symbol is gone.
///
/// A hot/cold-split `.cold.N` function is called from the one function it
/// was split from; a stack block's invoke function has its address taken in
/// the function building the block; a callback's, in the function handing
/// it on. None of that is claimed — without a symbol an outlined cold path
/// reads like any static function with one caller — only the callers and
/// the address takers are reported.
public struct UnnamedFunctionContext: Sendable, Hashable {
    /// The functions that call or tail-call it, in address order, each once;
    /// never the function itself.
    public let callers: [CodeFunction]
    /// The functions that build its address or read it from a slot, in
    /// address order, each once; never the function itself. A function
    /// that also calls it is in both lists.
    public let addressTakers: [CodeFunction]

    public init(callers: [CodeFunction], addressTakers: [CodeFunction]) {
        self.callers = callers
        self.addressTakers = addressTakers
    }
}

extension UnnamedFunctionContext {
    /// The context as one phrase: `only called from -[NSCache initWithName:]`,
    /// `called from 4 functions: _a, _b, _c, …`, `address taken in
    /// -[NSOperation start]`, both joined by `; `, or `no caller found`.
    ///
    /// The function list, the annotated text's header and RuntimeViewer
    /// print this one spelling. Names follow the annotated text's rule; a
    /// function nothing names prints as its address. Demangling runs on the
    /// calling thread.
    public func summary(swiftSymbols spelling: SwiftSymbolSpelling = .demangled) -> String {
        summary(spelledBy: DisplayNameSpeller(spelling: spelling))
    }

    /// How many functions a phrase names before it cuts the list with `…`.
    private static let maximumListedFunctionCount = 3

    package func summary(spelledBy speller: DisplayNameSpeller) -> String {
        var phrases: [String] = []
        if !callers.isEmpty {
            // Only with no address taken: whoever holds the address may
            // call it too.
            let leadingWords = callers.count == 1 && addressTakers.isEmpty ? "only called from" : "called from"
            phrases.append(Self.phrase(leadingWords, listing: callers, spelledBy: speller))
        }
        if !addressTakers.isEmpty {
            phrases.append(Self.phrase("address taken in", listing: addressTakers, spelledBy: speller))
        }
        return phrases.isEmpty ? "no caller found" : phrases.joined(separator: "; ")
    }

    /// `leadingWords` and the one function's name, or the number of
    /// functions and the first few names.
    private static func phrase(_ leadingWords: String, listing functions: [CodeFunction], spelledBy speller: DisplayNameSpeller) -> String {
        if functions.count == 1 {
            return leadingWords + " " + speller.displayName(of: functions[0])
        }
        var names = functions.prefix(maximumListedFunctionCount).map(speller.displayName(of:))
        if functions.count > maximumListedFunctionCount {
            names.append("…")
        }
        return "\(leadingWords) \(functions.count) functions: " + names.joined(separator: ", ")
    }
}

extension CrossReferenceAnalyzer {
    /// The callers and address takers of every function of the image that
    /// nothing names, keyed by the function's first instruction.
    ///
    /// A function nothing names is not exported, so whatever calls it or
    /// takes its address lies in the same image: one scan of the image finds
    /// them all. Every unnamed function has an entry, an empty one when
    /// nothing was found; named functions have none.
    ///
    /// The image's function table is built for the scan and dropped after
    /// it, unless the analyzer already holds it, as for
    /// ``referenceTable(ofImageAt:)``; only the references to unnamed
    /// functions are kept, not the image's whole table.
    public func unnamedFunctionContexts(inImageAt imageIndex: Int) -> [CodeLocation: UnnamedFunctionContext] {
        let table = imageSet.transientFunctionTable(ofImageAt: imageIndex)
        let imageFunctions = table.starts.indices.map { codeFunction(at: $0, in: table) }
        let unnamedKeys = Set(imageFunctions.compactMap { $0.name == nil ? CodeReferenceTable.Key.function($0.location) : nil })
        let references = scan(table, keeping: unnamedKeys) { scanner, _ in
            for index in table.starts.indices {
                scanner.scanFunction(at: index)
            }
        }

        var callerStartsByFunction: [CodeLocation: Set<UInt64>] = [:]
        var addressTakerStartsByFunction: [CodeLocation: Set<UInt64>] = [:]
        for reference in references {
            guard case .function(let location) = reference.target, unnamedKeys.contains(.function(location)) else { continue }
            // A recursive function's call to itself, or a reference to its
            // own address, says nothing about who else reaches it.
            guard reference.function != location else { continue }
            switch reference.kind {
            case .call, .tailCall:
                callerStartsByFunction[location, default: []].insert(reference.function.address)
            case .reference:
                addressTakerStartsByFunction[location, default: []].insert(reference.function.address)
            }
        }

        func functions(startingAt starts: Set<UInt64>?) -> [CodeFunction] {
            (starts ?? []).sorted().compactMap { start in
                table.functionIndex(containing: start).map { imageFunctions[$0] }
            }
        }
        var contexts: [CodeLocation: UnnamedFunctionContext] = [:]
        for case .function(let location) in unnamedKeys {
            contexts[location] = UnnamedFunctionContext(
                callers: functions(startingAt: callerStartsByFunction[location]),
                addressTakers: functions(startingAt: addressTakerStartsByFunction[location])
            )
        }
        return contexts
    }
}
