import Foundation
import CrossReferenceAnalysis
import AnnotatedDisassembly
import SwiftSymbols

/// How `disassemble` picks a function.
public enum FunctionSelector: Sendable, Hashable {
    /// The function holding this unslid address — its first instruction or
    /// any later one.
    case address(UInt64)
    /// The function with this name: equal to it as the image spells it
    /// (`_CFRelease`, `$s…`, `-[NSOperation start]`) or as it prints
    /// demangled (`Foundation.Engine.reset()`), never only containing it.
    case name(String)
}

/// `swift-section disassemble`: functions decoded instruction by instruction,
/// with names in a comment at the end of each line — what a call or a
/// branch reaches, and every other address an instruction makes — and the
/// operands as Capstone prints them.
///
/// A dyld shared cache's images must be named for a function picked by
/// name; a function picked by address needs no image named, except in a set
/// of files where several hold a function at that address.
public struct DisassembleRequest: Sendable, Equatable {
    public var input: CrossReferenceInput
    /// The functions to disassemble, each printed in this order; at least
    /// one, or the request throws
    /// ``CrossReferenceRequestError/noFunctionSelected``.
    public var functions: [FunctionSelector]
    /// The images to look in, by path or file name; empty for every image of
    /// a set of files. A dyld shared cache input must name at least one when
    /// a function is picked by name.
    public var imageNames: [String]
    /// How a Swift name prints.
    public var swiftSymbolSpelling: SwiftSymbolSpelling
    /// How the text output lays out its lines; JSON always carries the
    /// aligned line in each instruction's `text`.
    public var textStyle: FunctionDisassembly.AnnotatedTextStyle
    public var format: CrossReferenceOutputFormat

    public init(
        input: CrossReferenceInput,
        functions: [FunctionSelector],
        imageNames: [String] = [],
        swiftSymbolSpelling: SwiftSymbolSpelling = .demangled,
        textStyle: FunctionDisassembly.AnnotatedTextStyle = .aligned,
        format: CrossReferenceOutputFormat = .text
    ) {
        self.input = input
        self.functions = functions
        self.imageNames = imageNames
        self.swiftSymbolSpelling = swiftSymbolSpelling
        self.textStyle = textStyle
        self.format = format
    }

    /// Finds and disassembles the functions, delivers them, and returns them.
    ///
    /// A function nothing names is headed with who calls it and where its
    /// address is taken, which takes a scan of its whole image's code.
    @discardableResult
    public func run(output: some SwiftSectionOutput) async throws -> DisassembleResult {
        // A usage mistake, told before the input is opened.
        guard !functions.isEmpty else { throw CrossReferenceRequestError.noFunctionSelected }
        switch input {
        case .dyldSharedCache, .systemDyldSharedCache:
            // Checked before the cache is opened, which takes seconds.
            let picksByName = functions.contains { if case .name = $0 { true } else { false } }
            guard !picksByName || !imageNames.isEmpty else { throw CrossReferenceRequestError.imageRequired }
        case .files:
            break
        }
        return try await LargeStackTaskExecution.run {
            try disassemble(output: output)
        }
    }

    private func disassemble(output: some SwiftSectionOutput) throws -> DisassembleResult {
        let analyzer = try input.makeAnalyzer()
        var functionsByName: [String: [CodeFunction]]?
        var selected: [(selector: FunctionSelector, function: CodeFunction)] = []
        for selector in functions {
            switch selector {
            case .address(let address):
                selected.append((selector, try analyzer.function(holding: address, inImagesNamed: imageNames, input: input)))
            case .name(let name):
                // Every name is looked for in one pass over the images.
                if functionsByName == nil {
                    functionsByName = try functionsNamed(names, analyzer: analyzer)
                }
                let matches = functionsByName?[name] ?? []
                guard let function = matches.first else { throw CrossReferenceRequestError.functionNameNotFound(name: name) }
                guard matches.count == 1 else {
                    throw CrossReferenceRequestError.ambiguousFunctionName(
                        name: name,
                        candidates: matches.map { .init(address: $0.location.address, imagePath: analyzer.imagePaths[$0.location.imageIndex]) }
                    )
                }
                selected.append((selector, function))
            }
        }

        var contextsByImage: [Int: [CodeLocation: UnnamedFunctionContext]] = [:]
        for imageIndex in Set(selected.filter { $0.function.name == nil }.map(\.function.location.imageIndex)).sorted() {
            contextsByImage[imageIndex] = analyzer.unnamedFunctionContexts(inImageAt: imageIndex)
        }
        let entries = try selected.map { selector, function in
            DisassembleResult.Entry(
                selector: selector,
                disassembly: try analyzer.disassembly(of: function),
                context: function.name == nil
                    ? contextsByImage[function.location.imageIndex]?[function.location] ?? UnnamedFunctionContext(callers: [], addressTakers: [])
                    : nil
            )
        }
        let result = DisassembleResult(entries: entries)

        switch format {
        case .text:
            for (position, entry) in entries.enumerated() {
                if position > 0 { output.write(.text("")) }
                output.write(.text(Self.text(of: entry, spelling: swiftSymbolSpelling, style: textStyle)))
            }
        case .json:
            output.write(.data(try document(of: result, analyzer: analyzer).encoded()))
        }
        return result
    }

    /// The names the selectors look for.
    private var names: Set<String> {
        Set(functions.compactMap { if case .name(let name) = $0 { name } else { nil } })
    }

    /// The functions of the images looked in whose name — as the image
    /// spells it, or as it prints demangled — is one of `names`, by that
    /// name, in image and address order.
    private func functionsNamed(_ names: Set<String>, analyzer: CrossReferenceAnalyzer) throws -> [String: [CodeFunction]] {
        // An Objective-C method's name prints as it is spelled, and no
        // demangled Swift name starts as one does.
        let looksForDemangledNames = names.contains { !$0.hasPrefix("-[") && !$0.hasPrefix("+[") }
        var functionsByName: [String: [CodeFunction]] = [:]
        for imageIndex in try analyzer.imageIndices(named: imageNames) {
            for function in analyzer.functions(inImageAt: imageIndex) {
                guard let name = function.name else { continue }
                let spelling = name.spelling
                // One request may name a function both ways, so a match on
                // the spelling does not end the search: each name records
                // the function once.
                if names.contains(spelling) {
                    functionsByName[spelling, default: []].append(function)
                }
                guard looksForDemangledNames else { continue }
                let displayName = name.displayName(swiftSymbols: .demangled)
                if displayName != spelling, names.contains(displayName) {
                    functionsByName[displayName, default: []].append(function)
                }
            }
        }
        return functionsByName
    }

    // MARK: - Output

    /// The annotated text, without the newline after its last line: the
    /// output adds one.
    private static func text(of entry: DisassembleResult.Entry, spelling: SwiftSymbolSpelling, style: FunctionDisassembly.AnnotatedTextStyle) -> String {
        var text = entry.disassembly.annotatedText(swiftSymbols: spelling, style: style, context: entry.context)
        if text.hasSuffix("\n") { text.removeLast() }
        return text
    }

    private func document(of result: DisassembleResult, analyzer: CrossReferenceAnalyzer) -> CrossReferenceJSONValue {
        var inputMembers = input.jsonDescription
        inputMembers["imageCount"] = .integer(analyzer.imageCount)
        let queryMembers: [String: CrossReferenceJSONValue] = [
            "selections": .array(functions.map { selector in
                switch selector {
                case .address(let address): .object(["address": .address(address)])
                case .name(let name): .object(["name": .string(name)])
                }
            }),
            "images": .array(imageNames.map { .string($0) }),
            "swiftSymbols": .string(swiftSymbolSpelling == .demangled ? "demangled" : "mangled"),
        ]
        let naming = CrossReferenceTargetNaming(analyzer: analyzer)
        return .object([
            "query": .object(queryMembers),
            "input": .object(inputMembers),
            "functions": .array(result.entries.map { entry in json(of: entry, naming: naming) }),
        ])
    }

    /// One function: its heading, as `functions` lists it, its
    /// instructions, each with the line the text prints for it, and its
    /// exception ranges — empty for a function with none.
    private func json(of entry: DisassembleResult.Entry, naming: CrossReferenceTargetNaming) -> CrossReferenceJSONValue {
        let disassembly = entry.disassembly
        let function = disassembly.function
        // The text is one header line, then one line an instruction —
        // always the aligned line, whatever `textStyle` says: the fields
        // already give the instruction piece by piece.
        let lines = disassembly.annotatedText(swiftSymbols: swiftSymbolSpelling, style: .aligned, context: entry.context)
            .split(separator: "\n", omittingEmptySubsequences: false)
            .dropFirst()
            .map(String.init)
        let functionName = function.name?.spelling
        return .object([
            "function": CrossReferenceFormatting.functionJSON(
                function,
                imagePath: disassembly.imagePath,
                displayName: function.name?.displayName(swiftSymbols: swiftSymbolSpelling),
                context: entry.context,
                swiftSymbols: swiftSymbolSpelling
            ),
            "instructions": .array(disassembly.instructions.enumerated().map { position, instruction in
                .object([
                    "address": .address(instruction.address),
                    "word": .string(Self.word(instruction.word)),
                    "mnemonic": .string(instruction.mnemonic),
                    "operands": .string(instruction.operandText),
                    "text": .string(position < lines.count ? lines[position] : ""),
                    "operandAddress": instruction.operandAddress.map { operandAddress in
                        .object([
                            "address": .address(operandAddress.address),
                            "role": .string(Self.name(of: operandAddress.role)),
                            "meaning": naming.json(operandAddress.symbolication.meaning),
                        ])
                    } ?? .null,
                    "references": .array(instruction.references.map { naming.json(of: $0, functionName: functionName) }),
                ])
            }),
            "exceptionRanges": .array(disassembly.exceptionRanges.map { range in
                .object([
                    "start": .address(range.addresses.lowerBound),
                    "end": .address(range.addresses.upperBound),
                    "landingPad": .address(range.landingPad),
                    "handlers": .array(range.handlers.map { Self.json(of: $0, naming: naming) }),
                ])
            }),
        ])
    }

    /// One handler of a landing pad: its kind, and for a catch of a type,
    /// where the type lies and what it is, as an operand address's meaning
    /// is spelled.
    private static func json(of handler: ExceptionHandler, naming: CrossReferenceTargetNaming) -> CrossReferenceJSONValue {
        switch handler {
        case .cleanup:
            .object(["kind": .string("cleanup")])
        case .catchAll:
            .object(["kind": .string("catchAll")])
        case .catching(let type):
            .object([
                "kind": .string("catch"),
                "type": .object([
                    "address": .address(type.address),
                    "meaning": naming.json(type.symbolication.meaning),
                ]),
            ])
        case .exceptionSpecification:
            .object(["kind": .string("exceptionSpecification")])
        }
    }

    /// An instruction's word as `otool -t` and a `.long` show it: eight
    /// hexadecimal digits after `0x`.
    private static func word(_ word: UInt32) -> String {
        let digits = String(word, radix: 16)
        return "0x" + String(repeating: "0", count: max(0, 8 - digits.count)) + digits
    }

    private static func name(of role: OperandAddress.Role) -> String {
        switch role {
        case .branchTarget: "branchTarget"
        case .callTarget: "callTarget"
        case .materialized: "materialized"
        case .load: "load"
        case .store: "store"
        case .literalLoad: "literalLoad"
        }
    }
}

/// What `disassemble` found.
public struct DisassembleResult: Sendable {
    public struct Entry: Sendable {
        /// What picked the function.
        public let selector: FunctionSelector
        public let disassembly: FunctionDisassembly
        /// Who calls the function and where its address is taken, for a
        /// function nothing names — empty when nothing was found; `nil` for
        /// a named one.
        public let context: UnnamedFunctionContext?
    }

    /// In the order of ``DisassembleRequest/functions``.
    public let entries: [Entry]
}
