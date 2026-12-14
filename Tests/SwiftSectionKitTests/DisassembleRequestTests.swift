import Foundation
import Testing
import MachOKit
import MachOKitExtensions
import CrossReferenceAnalysis
import AnnotatedDisassembly
import SwiftSectionKit
import SwiftSectionFixtureSupport

/// `disassemble` as a host runs it (evolution proposal
/// `function-catalog-and-annotated-disassembly`, step 8): functions picked
/// by an address inside them or by name, over compiled fixtures — one of
/// them stripped of its local symbols — and over the running system's dyld
/// shared cache.
@Suite
struct DisassembleRequestTests {
    /// `helper` has one caller. The two `twin`s are static functions of one
    /// name in two files, which only their addresses tell apart.
    private static let firstCSource = """
    extern void consume(int value);
    static __attribute__((noinline)) int helper(int value) { consume(value); return value * 3; }
    int callHelper(int value) { return helper(value) + 1; }
    static __attribute__((noinline)) int twin(int value) { consume(value + 1); return value; }
    int callFirstTwin(int value) { return twin(value) + 2; }
    """

    private static let secondCSource = """
    extern void consume(int value);
    static __attribute__((noinline)) int twin(int value) { consume(value * 2); return value - 1; }
    int callSecondTwin(int value) { return twin(value) * 5; }
    """

    private static let swiftSource = """
    public struct Engine {
        public init() {}
        @inline(never) public func reset() { print("reset") }
        @inline(never) public func resetAll() { print("resetAll") }
    }
    """

    /// A C++ function catching a type, then everything.
    private static let cPlusPlusSource = """
    #include <stdexcept>
    extern "C" __attribute__((noinline)) void requestThrower(int value) {
        if (value > 0) throw std::runtime_error("thrown");
    }
    extern "C" int requestCatches(int value) {
        try {
            requestThrower(value);
        } catch (const std::runtime_error &) {
            return 1;
        } catch (...) {
            return 2;
        }
        return 0;
    }
    """

    private static func cPlusPlusFixture() throws -> URL {
        try FixtureCompiler.shared.dynamicLibrary(
            named: "DisassembleRequestCPlusPlusFixture",
            language: .cPlusPlus,
            source: cPlusPlusSource,
            arguments: ["-arch", "arm64", "-O1"]
        )
    }

    /// The C fixture as compiled, and its copy stripped of local symbols.
    private static func cFixture() throws -> (named: URL, stripped: URL) {
        let library = try FixtureCompiler.shared.dynamicLibrary(
            named: "DisassembleRequestFixture",
            language: .c,
            sourceFiles: [
                FixtureSourceFile(name: "DisassembleRequestFirst.c", contents: firstCSource),
                FixtureSourceFile(name: "DisassembleRequestSecond.c", contents: secondCSource),
            ],
            arguments: ["-arch", "arm64", "-O", "-Wl,-undefined,dynamic_lookup"]
        )
        return (library, try CompiledFixtureCopies.strippedCopy(of: library))
    }

    private static func swiftFixture() throws -> URL {
        try FixtureCompiler.shared.dynamicLibrary(
            named: "DisassembleRequestSwiftFixture",
            language: .swift,
            sourceFiles: [FixtureSourceFile(name: "DisassembleRequestSwiftFixture.swift", contents: swiftSource)]
        )
    }

    /// The functions the compiled library names `symbol`, in address order.
    private static func functions(named symbol: String, in library: URL) throws -> [CodeFunction] {
        let analyzer = try CrossReferenceAnalyzer(machOFiles: [MachOFile(url: library)])
        return analyzer.functions(inImageAt: 0).filter { $0.name == .symbol(symbol) }
    }

    private static func address(of symbol: String, in library: URL) throws -> UInt64 {
        try #require(try functions(named: symbol, in: library).first, "no \(symbol)").location.address
    }

    private static func filesInput(_ url: URL) -> CrossReferenceInput {
        .files(paths: [url.path], architecture: nil)
    }

    private static func hexadecimal(_ value: UInt64) -> String {
        "0x" + String(value, radix: 16)
    }

    // MARK: - Selecting by address

    @Test func anAddressInsideAFunctionSelectsIt() async throws {
        let fixture = try Self.cFixture()
        let callHelperAddress = try Self.address(of: "_callHelper", in: fixture.named)
        let output = RecordingOutput()
        let result = try await DisassembleRequest(input: Self.filesInput(fixture.named), functions: [.address(callHelperAddress + 4)]).run(output: output)

        let entry = try #require(result.entries.first)
        #expect(result.entries.count == 1)
        #expect(entry.selector == .address(callHelperAddress + 4))
        #expect(entry.disassembly.function.location.address == callHelperAddress)
        #expect(entry.disassembly.function.name == .symbol("_callHelper"))
        #expect(entry.context == nil)

        let lines = output.printedProduct.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        #expect(lines.first?.hasPrefix("_callHelper  libDisassembleRequestFixture.dylib  \(Self.hexadecimal(callHelperAddress))  ") == true)
        // Header, one line an instruction, and the newline after the last.
        #expect(lines.count == entry.disassembly.instructions.count + 2)
        // The call to `helper` keeps its address and names it in the comment.
        #expect(lines.contains { $0.contains("  bl    0x") && $0.hasSuffix("; _helper") })
    }

    @Test func anAddressInNoFunctionIsRejected() async throws {
        let fixture = try Self.cFixture()
        let address: UInt64 = 0xDEAD_0000_0000
        await #expect(throws: CrossReferenceRequestError.noFunction(address: address)) {
            try await DisassembleRequest(input: Self.filesInput(fixture.named), functions: [.address(address)]).run(output: RecordingOutput())
        }
    }

    /// A function nothing names is headed with what is known of it: who
    /// calls it.
    @Test func anUnnamedFunctionsHeaderSaysWhoCallsIt() async throws {
        let fixture = try Self.cFixture()
        let helperAddress = try Self.address(of: "_helper", in: fixture.named)
        let output = RecordingOutput()
        let result = try await DisassembleRequest(input: Self.filesInput(fixture.stripped), functions: [.address(helperAddress)]).run(output: output)

        let entry = try #require(result.entries.first)
        #expect(entry.disassembly.function.name == nil)
        #expect(entry.context?.callers.map(\.name) == [.symbol("_callHelper")])
        let header = try #require(output.printedProduct.split(separator: "\n").first)
        #expect(header.hasPrefix(Self.hexadecimal(helperAddress) + "  libDisassembleRequestFixture.dylib  "))
        #expect(header.hasSuffix("(no name; only called from _callHelper)"))
    }

    // MARK: - Selecting by name

    @Test func aNameSelectsByExactOrDemangledSpelling() async throws {
        let library = try Self.swiftFixture()
        let analyzer = try CrossReferenceAnalyzer(machOFiles: [MachOFile(url: library)])
        let reset = try #require(analyzer.functions(inImageAt: 0).first { $0.name?.spelling.hasSuffix("6EngineV5resetyyF") == true })
        let mangledName = try #require(reset.name?.spelling)

        let byMangledName = try await DisassembleRequest(input: Self.filesInput(library), functions: [.name(mangledName)]).run(output: RecordingOutput())
        #expect(byMangledName.entries.map(\.disassembly.function.location) == [reset.location])

        let output = RecordingOutput()
        let byDisplayName = try await DisassembleRequest(input: Self.filesInput(library), functions: [.name("DisassembleRequestSwiftFixture.Engine.reset()")]).run(output: output)
        #expect(byDisplayName.entries.map(\.disassembly.function.location) == [reset.location])
        #expect(output.printedProduct.hasPrefix("DisassembleRequestSwiftFixture.Engine.reset()  libDisassembleRequestSwiftFixture.dylib  "))

        // Equal, not contained: a part of the name selects nothing, and
        // neither does `resetAll`'s name select `reset`.
        for partialName in ["Engine.reset()", "reset", "DisassembleRequestSwiftFixture.Engine.reset"] {
            await #expect(throws: CrossReferenceRequestError.functionNameNotFound(name: partialName)) {
                try await DisassembleRequest(input: Self.filesInput(library), functions: [.name(partialName)]).run(output: RecordingOutput())
            }
        }
        let resetAll = try await DisassembleRequest(input: Self.filesInput(library), functions: [.name("DisassembleRequestSwiftFixture.Engine.resetAll()")]).run(output: RecordingOutput())
        #expect(resetAll.entries.count == 1)
        #expect(resetAll.entries.first?.disassembly.function.location != reset.location)

        // The C symbol, with its leading underscore.
        let fixture = try Self.cFixture()
        let callHelper = try await DisassembleRequest(input: Self.filesInput(fixture.named), functions: [.name("_callHelper")]).run(output: RecordingOutput())
        #expect(callHelper.entries.first?.disassembly.function.name == .symbol("_callHelper"))
    }

    /// One request naming a function both ways finds it under each name —
    /// a match on the spelling must not keep the demangled name from being
    /// recorded too — and neither name reads as ambiguous.
    @Test func oneRequestSelectsAFunctionByBothSpellings() async throws {
        let library = try Self.swiftFixture()
        let analyzer = try CrossReferenceAnalyzer(machOFiles: [MachOFile(url: library)])
        let reset = try #require(analyzer.functions(inImageAt: 0).first { $0.name?.spelling.hasSuffix("6EngineV5resetyyF") == true })
        let mangledName = try #require(reset.name?.spelling)
        let displayName = "DisassembleRequestSwiftFixture.Engine.reset()"

        for selectors in [[FunctionSelector.name(mangledName), .name(displayName)], [.name(displayName), .name(mangledName)]] {
            let result = try await DisassembleRequest(input: Self.filesInput(library), functions: selectors).run(output: RecordingOutput())
            #expect(result.entries.map(\.selector) == selectors)
            #expect(result.entries.map(\.disassembly.function.location) == [reset.location, reset.location])
        }
    }

    @Test func anAmbiguousNameListsTheCandidates() async throws {
        let fixture = try Self.cFixture()
        let twins = try Self.functions(named: "_twin", in: fixture.named)
        #expect(twins.count == 2)
        let expected = CrossReferenceRequestError.ambiguousFunctionName(
            name: "_twin",
            candidates: twins.map { CrossReferenceRequestError.FunctionCandidate(address: $0.location.address, imagePath: fixture.named.path) }
        )
        await #expect(throws: expected) {
            try await DisassembleRequest(input: Self.filesInput(fixture.named), functions: [.name("_twin")]).run(output: RecordingOutput())
        }
        #expect(expected.errorDescription?.contains(Self.hexadecimal(twins[0].location.address)) == true)
        #expect(expected.errorDescription?.contains(Self.hexadecimal(twins[1].location.address)) == true)
    }

    /// Thousands of images make a name ambiguous by default: a cache needs
    /// the image named, and that is checked before the cache is opened.
    @Test func aNameInACacheNeedsAnImage() async throws {
        await #expect(throws: CrossReferenceRequestError.imageRequired) {
            try await DisassembleRequest(input: .dyldSharedCache(path: "/nonexistent/dyld_shared_cache_arm64e"), functions: [.address(0x1000), .name("_main")]).run(output: RecordingOutput())
        }
    }

    /// A request picking no function is a usage mistake, not an empty
    /// answer — the CLI says so in `validate()`, and a library caller is
    /// told the same. Checked before the input is opened.
    @Test func aRequestPickingNoFunctionIsRejected() async throws {
        let fixture = try Self.cFixture()
        let inputs: [CrossReferenceInput] = [Self.filesInput(fixture.named), .dyldSharedCache(path: "/nonexistent/dyld_shared_cache_arm64e")]
        for input in inputs {
            let error = await #expect(throws: CrossReferenceRequestError.self) {
                try await DisassembleRequest(input: input, functions: []).run(output: RecordingOutput())
            }
            #expect(error.map { "\($0)" } == "noFunctionSelected")
        }
    }

    // MARK: - Several functions

    @Test func severalFunctionsPrintInOrder() async throws {
        let fixture = try Self.cFixture()
        let helperAddress = try Self.address(of: "_helper", in: fixture.named)
        let callHelperAddress = try Self.address(of: "_callHelper", in: fixture.named)
        let callFirstTwinAddress = try Self.address(of: "_callFirstTwin", in: fixture.named)
        let selectors: [FunctionSelector] = [.name("_callFirstTwin"), .address(helperAddress), .name("_callHelper")]
        let output = RecordingOutput()
        let result = try await DisassembleRequest(input: Self.filesInput(fixture.named), functions: selectors).run(output: output)

        #expect(result.entries.map(\.selector) == selectors)
        #expect(result.entries.map(\.disassembly.function.location.address) == [callFirstTwinAddress, helperAddress, callHelperAddress])

        // One block a function, a blank line between two.
        let blocks = output.printedProduct.components(separatedBy: "\n\n")
        #expect(blocks.count == 3)
        let headerNames: [String] = blocks.map { block in
            let header = block.split(separator: "\n").first ?? ""
            return String(header.split(separator: " ").first ?? "")
        }
        #expect(headerNames == ["_callFirstTwin", "_helper", "_callHelper"])
        for (block, entry) in zip(blocks, result.entries) {
            #expect(block.split(separator: "\n").count == entry.disassembly.instructions.count + 1)
        }
    }

    // MARK: - Text style

    /// The compact style prints the library's compact text: each line
    /// starting with its offset into the function, the call to `helper`
    /// keeping its address and its name.
    @Test func compactTextStyleShapesTheTextOutput() async throws {
        let fixture = try Self.cFixture()
        let output = RecordingOutput()
        let result = try await DisassembleRequest(input: Self.filesInput(fixture.named), functions: [.name("_callHelper")], textStyle: .compact).run(output: output)
        let entry = try #require(result.entries.first)

        var expected = entry.disassembly.annotatedText(style: .compact)
        if expected.hasSuffix("\n") { expected.removeLast() }
        #expect(output.printedProduct == expected + "\n")
        #expect(output.printedProduct != entry.disassembly.annotatedText())

        let lines = output.printedProduct.split(separator: "\n").map(String.init)
        #expect(lines.first == entry.disassembly.annotatedText().split(separator: "\n").first.map(String.init))
        #expect(lines.dropFirst().first?.hasPrefix("+0x0 ") == true)
        #expect(lines.dropFirst().allSatisfy { $0.hasPrefix("+0x") })
        #expect(lines.contains { $0.contains(" bl 0x") && $0.hasSuffix(" ; _helper") })
    }

    /// JSON gives every instruction its fields, and its `text` is the
    /// aligned line whichever style the text output would use.
    @Test func jsonIgnoresTheTextStyle() async throws {
        let fixture = try Self.cFixture()
        let alignedOutput = RecordingOutput()
        try await DisassembleRequest(input: Self.filesInput(fixture.named), functions: [.name("_callHelper")], format: .json).run(output: alignedOutput)
        let compactOutput = RecordingOutput()
        try await DisassembleRequest(input: Self.filesInput(fixture.named), functions: [.name("_callHelper")], textStyle: .compact, format: .json).run(output: compactOutput)
        guard case .data(let alignedData)? = alignedOutput.products.first, case .data(let compactData)? = compactOutput.products.first else {
            Issue.record("expected one JSON document from each request")
            return
        }
        #expect(compactData == alignedData)
        let document = try #require(try JSONSerialization.jsonObject(with: compactData) as? [String: Any])
        let instructions = try #require((document["functions"] as? [[String: Any]])?.first?["instructions"] as? [[String: Any]])
        #expect(!instructions.isEmpty)
        #expect(instructions.allSatisfy { ($0["text"] as? String)?.hasPrefix("0x") == true })
    }

    // MARK: - JSON

    @Test func jsonCarriesInstructionsAndReferences() async throws {
        let fixture = try Self.cFixture()
        let callHelperAddress = try Self.address(of: "_callHelper", in: fixture.named)
        let helperAddress = try Self.address(of: "_helper", in: fixture.named)
        let output = RecordingOutput()
        let result = try await DisassembleRequest(input: Self.filesInput(fixture.named), functions: [.name("_callHelper"), .name("_helper")], format: .json).run(output: output)
        guard case .data(let data)? = output.products.first, output.products.count == 1 else {
            Issue.record("expected one JSON document, got \(output.products.count) pieces")
            return
        }
        let document = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect((document["input"] as? [String: Any])?["files"] as? [String] == [fixture.named.path])
        let query = try #require(document["query"] as? [String: Any])
        #expect(query["selections"] as? [[String: String]] == [["name": "_callHelper"], ["name": "_helper"]])

        let functions = try #require(document["functions"] as? [[String: Any]])
        #expect(functions.count == 2)
        let callHelper = try #require(functions.first)
        let function = try #require(callHelper["function"] as? [String: Any])
        #expect(function["address"] as? String == Self.hexadecimal(callHelperAddress))
        #expect(function["image"] as? String == fixture.named.path)
        #expect(function["name"] as? String == "_callHelper")
        #expect(function["displayName"] as? String == "_callHelper")
        #expect(function["nameSource"] as? String == "symbol")
        #expect(function["context"] is NSNull)

        let instructions = try #require(callHelper["instructions"] as? [[String: Any]])
        #expect(instructions.count == result.entries.first?.disassembly.instructions.count)
        let textLines = try #require(result.entries.first?.disassembly.annotatedText()).split(separator: "\n").dropFirst().map(String.init)
        for (instruction, textLine) in zip(instructions, textLines) {
            #expect((instruction["address"] as? String)?.hasPrefix("0x") == true)
            #expect((instruction["word"] as? String)?.count == 10)
            #expect(instruction["mnemonic"] is String)
            #expect(instruction["operands"] is String)
            #expect(instruction["text"] as? String == textLine)
            #expect(instruction["references"] is [Any])
            #expect(instruction["operandAddress"] is NSNull || instruction["operandAddress"] is [String: Any])
        }

        // The call to `helper`: its target, and what the scan recorded.
        let call = try #require(instructions.first { ($0["operandAddress"] as? [String: Any])?["address"] as? String == Self.hexadecimal(helperAddress) })
        #expect(call["mnemonic"] as? String == "bl")
        let operandAddress = try #require(call["operandAddress"] as? [String: Any])
        #expect(operandAddress["role"] as? String == "callTarget")
        let meaning = try #require(operandAddress["meaning"] as? [String: Any])
        #expect((meaning["function"] as? [String: Any])?["start"] as? String == Self.hexadecimal(helperAddress))
        let reference = try #require((call["references"] as? [[String: Any]])?.first)
        #expect(Set(reference.keys) == ["image", "function", "site", "kind", "route", "target", "isRuntimeHelperCall"])
        #expect(reference["kind"] as? String == "call")
        #expect(reference["site"] as? String == call["address"] as? String)
        #expect((reference["function"] as? [String: Any])?["name"] as? String == "_callHelper")
        let target = try #require((reference["target"] as? [String: Any])?["function"] as? [String: Any])
        #expect(target["address"] as? String == Self.hexadecimal(helperAddress))
    }

    /// Each function carries its exception ranges: where a range starts and
    /// ends, where it lands, and each handler — a catch of a type with
    /// where the type lies and what it is, as an operand address's meaning.
    @Test func theDocumentCarriesEachFunctionsExceptionRanges() async throws {
        let library = try Self.cPlusPlusFixture()
        let output = RecordingOutput()
        let result = try await DisassembleRequest(input: Self.filesInput(library), functions: [.name("_requestCatches")], format: .json).run(output: output)
        guard case .data(let data)? = output.products.first else {
            Issue.record("expected a JSON document")
            return
        }
        let document = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let function = try #require((document["functions"] as? [[String: Any]])?.first)
        let ranges = try #require(function["exceptionRanges"] as? [[String: Any]])
        let modelRanges = try #require(result.entries.first?.disassembly.exceptionRanges)
        try #require(!modelRanges.isEmpty)

        #expect(ranges.map { $0["start"] as? String } == modelRanges.map { Self.hexadecimal($0.addresses.lowerBound) })
        #expect(ranges.map { $0["end"] as? String } == modelRanges.map { Self.hexadecimal($0.addresses.upperBound) })
        #expect(ranges.map { $0["landingPad"] as? String } == modelRanges.map { Self.hexadecimal($0.landingPad) })
        let handlers = try #require(ranges.compactMap { $0["handlers"] as? [[String: Any]] }.first { $0.count == 2 }, "ranges: \(ranges)")
        #expect(handlers.map { $0["kind"] as? String } == ["catch", "catchAll"])
        let type = try #require(handlers[0]["type"] as? [String: Any])
        #expect((type["address"] as? String)?.hasPrefix("0x") == true)
        #expect(type["meaning"] is [String: Any])
    }

    /// A function with no exception ranges carries an empty array.
    @Test func aFunctionWithoutRangesCarriesAnEmptyArray() async throws {
        let fixture = try Self.cFixture()
        let output = RecordingOutput()
        _ = try await DisassembleRequest(input: Self.filesInput(fixture.named), functions: [.name("_callHelper")], format: .json).run(output: output)
        guard case .data(let data)? = output.products.first else {
            Issue.record("expected a JSON document")
            return
        }
        let document = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let function = try #require((document["functions"] as? [[String: Any]])?.first)
        #expect((function["exceptionRanges"] as? [Any])?.isEmpty == true)
    }

    /// An unnamed function's JSON carries its context, as `functions` does.
    @Test func jsonCarriesAnUnnamedFunctionsContext() async throws {
        let fixture = try Self.cFixture()
        let helperAddress = try Self.address(of: "_helper", in: fixture.named)
        let output = RecordingOutput()
        try await DisassembleRequest(input: Self.filesInput(fixture.stripped), functions: [.address(helperAddress)], format: .json).run(output: output)
        guard case .data(let data)? = output.products.first else {
            Issue.record("expected one JSON document")
            return
        }
        let document = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let function = try #require((document["functions"] as? [[String: Any]])?.first?["function"] as? [String: Any])
        #expect(function["name"] is NSNull)
        let context = try #require(function["context"] as? [String: Any])
        #expect(context["summary"] as? String == "only called from _callHelper")
        let caller = try #require((context["callers"] as? [[String: Any]])?.first)
        #expect(caller["name"] as? String == "_callHelper")
        #expect(caller["displayName"] as? String == "_callHelper")
    }

    // MARK: - The system cache

    @Test(.enabled(if: FullDyldCache.cachedHost != nil, "needs the running system's dyld shared cache"))
    func disassemblesAMethodOfTheSystemCache() async throws {
        let output = RecordingOutput()
        let result = try await DisassembleRequest(input: .systemDyldSharedCache, functions: [.name("-[NSOperation start]")], imageNames: ["Foundation"]).run(output: output)
        let entry = try #require(result.entries.first)
        #expect(entry.disassembly.imagePath.hasSuffix("/Foundation"))
        let lines = output.printedProduct.split(separator: "\n").map(String.init)
        #expect(lines.first?.hasPrefix("-[NSOperation start]  Foundation  0x") == true)
        // Calls keep the address Capstone prints and are named in the comment.
        let calls = lines.filter { $0.contains("  bl    ") }
        #expect(!calls.isEmpty)
        #expect(calls.allSatisfy { ($0.components(separatedBy: "  bl    ").last ?? "").hasPrefix("0x") })
        #expect(calls.contains { $0.contains(" ; ") })
    }
}
