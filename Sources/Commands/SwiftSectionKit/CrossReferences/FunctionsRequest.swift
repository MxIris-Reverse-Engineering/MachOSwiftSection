import Foundation
import CrossReferenceAnalysis
import SwiftSymbols

/// `swift-section functions`: every function of an image — its start, its
/// size, its name and where the name came from — and, for a function
/// nothing names, who calls it and where its address is taken.
///
/// A dyld shared cache's images must be named; a set of files is listed
/// whole when none is.
public struct FunctionsRequest: Sendable, Equatable {
    public var input: CrossReferenceInput
    /// The images to list, by path or file name; empty for every image of a
    /// set of files. A dyld shared cache input must name at least one.
    public var imageNames: [String]
    /// When set, only the named functions whose display name — as printed,
    /// so demangled unless ``swiftSymbolSpelling`` is `.mangled` — contains
    /// these characters, case-sensitively. A function nothing names never
    /// matches.
    public var displayNameSubstring: String?
    /// Whether only the functions nothing names are listed.
    public var listsOnlyUnnamedFunctions: Bool
    /// At most this many functions are reported, the first in image and
    /// address order; ``FunctionsResult/isTruncated`` says whether there
    /// were more.
    public var limit: Int?
    /// How a Swift name prints, and so what ``displayNameSubstring`` is
    /// matched against.
    public var swiftSymbolSpelling: SwiftSymbolSpelling
    public var format: CrossReferenceOutputFormat

    public init(
        input: CrossReferenceInput,
        imageNames: [String] = [],
        displayNameSubstring: String? = nil,
        listsOnlyUnnamedFunctions: Bool = false,
        limit: Int? = nil,
        swiftSymbolSpelling: SwiftSymbolSpelling = .demangled,
        format: CrossReferenceOutputFormat = .text
    ) {
        self.input = input
        self.imageNames = imageNames
        self.displayNameSubstring = displayNameSubstring
        self.listsOnlyUnnamedFunctions = listsOnlyUnnamedFunctions
        self.limit = limit
        self.swiftSymbolSpelling = swiftSymbolSpelling
        self.format = format
    }

    /// Lists the functions, delivers them, and returns them.
    ///
    /// The contexts of the unnamed functions are worked out only for the
    /// images that have one among the functions reported: each takes a scan
    /// of the whole image's code.
    @discardableResult
    public func run(output: some SwiftSectionOutput) async throws -> FunctionsResult {
        switch input {
        case .dyldSharedCache, .systemDyldSharedCache:
            // Checked before the cache is opened, which takes seconds.
            guard !imageNames.isEmpty else { throw CrossReferenceRequestError.imageRequired }
        case .files:
            break
        }
        return try await LargeStackTaskExecution.run {
            try listFunctions(output: output)
        }
    }

    private func listFunctions(output: some SwiftSectionOutput) throws -> FunctionsResult {
        let analyzer = try input.makeAnalyzer()
        let scope = try analyzer.imageIndices(named: imageNames)

        var selected: [(function: CodeFunction, displayName: String?)] = []
        for imageIndex in scope {
            for function in analyzer.functions(inImageAt: imageIndex) {
                if listsOnlyUnnamedFunctions, function.name != nil { continue }
                // Names are spelled only when a filter reads them; the rest
                // are spelled once the limit has cut the list.
                let displayName = displayNameSubstring == nil ? nil : function.name?.displayName(swiftSymbols: swiftSymbolSpelling)
                if let displayNameSubstring {
                    guard let displayName, displayName.contains(displayNameSubstring) else { continue }
                }
                selected.append((function, displayName))
            }
        }
        let functionCount = selected.count
        let listedImageCount = Set(selected.map(\.function.location.imageIndex)).count
        let isTruncated = limit.map { functionCount > $0 } ?? false
        if let limit, isTruncated { selected = Array(selected.prefix(limit)) }

        var contextsByImage: [Int: [CodeLocation: UnnamedFunctionContext]] = [:]
        for imageIndex in Set(selected.filter { $0.function.name == nil }.map(\.function.location.imageIndex)).sorted() {
            contextsByImage[imageIndex] = analyzer.unnamedFunctionContexts(inImageAt: imageIndex)
        }
        let rows = selected.map { function, displayName in
            FunctionsResult.Row(
                function: function,
                imagePath: analyzer.imagePaths[function.location.imageIndex],
                displayName: displayName ?? function.name?.displayName(swiftSymbols: swiftSymbolSpelling),
                context: function.name == nil
                    ? contextsByImage[function.location.imageIndex]?[function.location] ?? UnnamedFunctionContext(callers: [], addressTakers: [])
                    : nil
            )
        }
        let result = FunctionsResult(rows: rows, isTruncated: isTruncated)

        switch format {
        case .text:
            let layout = TextLayout(rows: rows, namesImages: scope.count > 1)
            for row in rows {
                output.write(.text(layout.line(for: row, spelling: swiftSymbolSpelling)))
            }
        case .json:
            output.write(.data(try document(of: result, analyzer: analyzer).encoded()))
        }
        let truncation = isTruncated ? ", the first \(rows.count) of \(functionCount) reported" : ""
        output.reportNote("\(Self.counted(functionCount, "function")) in \(listedImageCount) of \(Self.counted(scope.count, "image"))\(truncation)")
        return result
    }

    private static func counted(_ count: Int, _ noun: String) -> String {
        "\(count) \(noun)\(count == 1 ? "" : "s")"
    }

    // MARK: - Output

    /// What the name column says a name came from. The function model does
    /// not tell the symbol table from the export trie: both are `symbol`.
    static func nameSource(of name: CodeFunction.Name?) -> String? {
        switch name {
        case .symbol: "symbol"
        case .objectiveCMethod: "objc"
        case .swiftMetadata: "swift"
        case nil: nil
        }
    }

    /// The columns of the text rows: the address, the image's file name
    /// when several images are listed, the size, where the name came from,
    /// and the display name — or, for a function nothing names, its context
    /// in parentheses.
    private struct TextLayout {
        /// `symbol` is the longest name source.
        private static let nameSourceWidth = 7
        private static let minimumSizeWidth = 5
        let namesImages: Bool
        let addressWidth: Int
        let imageNameWidth: Int
        let sizeWidth: Int

        init(rows: [FunctionsResult.Row], namesImages: Bool) {
            self.namesImages = namesImages
            addressWidth = rows.map { CrossReferenceFormatting.hexadecimal($0.function.location.address).count }.max() ?? 0
            imageNameWidth = namesImages ? rows.map { CrossReferenceFormatting.imageName(ofPath: $0.imagePath).count }.max() ?? 0 : 0
            sizeWidth = max(Self.minimumSizeWidth, rows.map { String($0.function.size).count }.max() ?? 0)
        }

        func line(for row: FunctionsResult.Row, spelling: SwiftSymbolSpelling) -> String {
            var columns = [Self.leftAligned(CrossReferenceFormatting.hexadecimal(row.function.location.address), width: addressWidth)]
            if namesImages {
                columns.append(Self.leftAligned(CrossReferenceFormatting.imageName(ofPath: row.imagePath), width: imageNameWidth))
            }
            let size = String(row.function.size)
            columns.append(String(repeating: " ", count: max(0, sizeWidth - size.count)) + size)
            columns.append(Self.leftAligned(FunctionsRequest.nameSource(of: row.function.name) ?? "-", width: Self.nameSourceWidth))
            if let displayName = row.displayName {
                columns.append(displayName)
            } else {
                columns.append("(" + (row.context?.summary(swiftSymbols: spelling) ?? "") + ")")
            }
            return columns.joined(separator: "  ")
        }

        private static func leftAligned(_ text: String, width: Int) -> String {
            text.padding(toLength: max(width, text.count), withPad: " ", startingAt: 0)
        }
    }

    private func document(of result: FunctionsResult, analyzer: CrossReferenceAnalyzer) -> CrossReferenceJSONValue {
        var inputMembers = input.jsonDescription
        inputMembers["imageCount"] = .integer(analyzer.imageCount)
        var queryMembers: [String: CrossReferenceJSONValue] = [
            "images": .array(imageNames.map { .string($0) }),
            "unnamedOnly": .bool(listsOnlyUnnamedFunctions),
            "swiftSymbols": .string(swiftSymbolSpelling == .demangled ? "demangled" : "mangled"),
        ]
        if let displayNameSubstring { queryMembers["matching"] = .string(displayNameSubstring) }
        return .object([
            "query": .object(queryMembers),
            "input": .object(inputMembers),
            "isTruncated": .bool(result.isTruncated),
            "functions": .array(result.rows.map { row in
                .object([
                    "image": .string(row.imagePath),
                    "address": .address(row.function.location.address),
                    "size": .integer(row.function.size),
                    "name": .optionalString(row.function.name?.spelling),
                    "nameSource": .optionalString(Self.nameSource(of: row.function.name)),
                    "displayName": .optionalString(row.displayName),
                    "context": row.context.map { context in
                        .object([
                            "summary": .string(context.summary(swiftSymbols: swiftSymbolSpelling)),
                            "callers": .array(context.callers.map(functionJSON)),
                            "addressTakers": .array(context.addressTakers.map(functionJSON)),
                        ])
                    } ?? .null,
                ])
            }),
        ])
    }

    /// A caller or an address taker: where it starts and what names it.
    private func functionJSON(_ function: CodeFunction) -> CrossReferenceJSONValue {
        .object([
            "address": .address(function.location.address),
            "name": .optionalString(function.name?.displayName(swiftSymbols: swiftSymbolSpelling)),
        ])
    }
}

/// What `functions` found.
public struct FunctionsResult: Sendable {
    public struct Row: Sendable, Hashable {
        public let function: CodeFunction
        /// The path of the image the function lies in.
        public let imagePath: String
        /// The function's name as printed; `nil` when nothing names it.
        public let displayName: String?
        /// Who calls the function and where its address is taken, for a
        /// function nothing names — empty when nothing was found; `nil` for
        /// a named one.
        public let context: UnnamedFunctionContext?
    }

    /// In image order, then in address order.
    public let rows: [Row]
    /// Whether ``FunctionsRequest/limit`` left functions out.
    public let isTruncated: Bool
}
