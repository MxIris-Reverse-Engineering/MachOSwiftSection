import Foundation
import Testing
import MachOKit
import MachOKitExtensions
import CrossReferenceAnalysis
import SwiftSectionKit
import SwiftSectionFixtureSupport

/// `functions` as a host runs it (evolution proposal
/// `function-catalog-and-annotated-disassembly`, step 7): over compiled
/// fixtures, one of them stripped of its local symbols, and over the running
/// system's dyld shared cache.
@Suite
struct FunctionsRequestTests {
    /// `helper` has one caller and `callback` none — its address goes to
    /// `dispatch_async_f`. Stripped of its local symbols, both are unnamed.
    private static let cSource = """
    #include <dispatch/dispatch.h>
    extern void consume(int value);
    static __attribute__((noinline)) int helper(int value) { consume(value); return value * 3; }
    int callHelper(int value) { return helper(value) + 1; }
    static __attribute__((noinline)) void callback(void *context) { consume((int)(long)context); }
    void scheduleCallback(void) { dispatch_async_f(dispatch_get_main_queue(), 0, callback); }
    void scheduleBlock(int value) { dispatch_async(dispatch_get_main_queue(), ^{ consume(value); }); }
    """

    private static let swiftSource = """
    public struct Engine {
        public init() {}
        @inline(never) public func reset() { print("reset") }
        @inline(never) public func resetAll() { print("resetAll") }
    }
    @inline(never) public func startEngine() { Engine().reset() }
    """

    /// `scaled` is private: stripped of its local symbols, it is unnamed,
    /// and its one caller is a Swift function.
    private static let swiftContextSource = """
    @inline(never) private func scaled(_ value: Int) -> Int { value &* 3 }
    @inline(never) public func callScaled(_ value: Int) -> Int { scaled(value) &+ 1 }
    """

    /// The C fixture as compiled, and its copy stripped of local symbols.
    private static func cFixture() throws -> (named: URL, stripped: URL) {
        let library = try FixtureCompiler.shared.dynamicLibrary(
            named: "FunctionsRequestFixture",
            language: .c,
            sourceFiles: [FixtureSourceFile(name: "FunctionsRequestFixture.c", contents: cSource)],
            arguments: ["-arch", "arm64", "-O", "-fblocks", "-Wl,-undefined,dynamic_lookup"]
        )
        return (library, try CompiledFixtureCopies.strippedCopy(of: library))
    }

    private static func swiftFixture() throws -> URL {
        try FixtureCompiler.shared.dynamicLibrary(
            named: "FunctionsRequestSwiftFixture",
            language: .swift,
            sourceFiles: [FixtureSourceFile(name: "FunctionsRequestSwiftFixture.swift", contents: swiftSource)]
        )
    }

    /// The address the compiled library names `symbol` at.
    private static func address(of symbol: String, in library: URL) throws -> UInt64 {
        let analyzer = try CrossReferenceAnalyzer(machOFiles: [MachOFile(url: library)])
        return try #require(analyzer.functions(inImageAt: 0).first { $0.name == .symbol(symbol) }, "no \(symbol)").location.address
    }

    private static func filesInput(_ url: URL) -> CrossReferenceInput {
        .files(paths: [url.path], architecture: nil)
    }

    // MARK: - Listing

    @Test func listsAnImageInAddressOrder() async throws {
        let fixture = try Self.cFixture()
        let output = RecordingOutput()
        let result = try await FunctionsRequest(input: Self.filesInput(fixture.named)).run(output: output)

        let addresses = result.rows.map(\.function.location.address)
        #expect(addresses.count >= 6)
        #expect(addresses == addresses.sorted())
        #expect(Set(addresses).count == addresses.count)
        #expect(result.rows.allSatisfy { $0.imagePath == fixture.named.path })
        #expect(!result.isTruncated)

        let callHelper = try #require(result.rows.first { $0.function.name == .symbol("_callHelper") })
        #expect(callHelper.displayName == "_callHelper")
        #expect(callHelper.context == nil)

        let lines = output.printedProduct.split(separator: "\n").map(String.init)
        #expect(lines.count == result.rows.count)
        #expect(lines.allSatisfy { $0.hasPrefix("0x") })
        let callHelperLine = try #require(lines.first { $0.hasSuffix("  _callHelper") })
        let columns = callHelperLine.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        #expect(columns == ["0x" + String(callHelper.function.location.address, radix: 16), "\(callHelper.function.size)", "symbol", "_callHelper"])
        #expect(output.messages(of: .note).count == 1)
    }

    @Test func limitTruncatesAndSaysSo() async throws {
        let fixture = try Self.cFixture()
        let whole = try await FunctionsRequest(input: Self.filesInput(fixture.named)).run(output: RecordingOutput())
        let output = RecordingOutput()
        let limited = try await FunctionsRequest(input: Self.filesInput(fixture.named), limit: 2).run(output: output)
        #expect(limited.isTruncated)
        #expect(limited.rows == Array(whole.rows.prefix(2)))
        #expect(output.printedProduct.split(separator: "\n").count == 2)
        #expect(output.messages(of: .note).first?.contains("the first 2 of \(whole.rows.count)") == true)
    }

    /// A limit below 1 reports nothing and is a usage mistake — the CLI
    /// says so in `validate()`, and a library caller is told the same
    /// rather than stopping the process. Checked before the input is
    /// opened.
    @Test(arguments: [0, -1])
    func nonPositiveLimitIsRejected(limit: Int) async throws {
        let fixture = try Self.cFixture()
        await #expect(throws: CrossReferenceRequestError.limitNotPositive(limit: limit)) {
            try await FunctionsRequest(input: Self.filesInput(fixture.named), limit: limit).run(output: RecordingOutput())
        }
        await #expect(throws: CrossReferenceRequestError.limitNotPositive(limit: limit)) {
            try await FunctionsRequest(input: .dyldSharedCache(path: "/nonexistent/dyld_shared_cache_arm64e"), imageNames: ["Foundation"], limit: limit).run(output: RecordingOutput())
        }
    }

    // MARK: - Unnamed functions

    @Test func unnamedOnlyPrintsContexts() async throws {
        let fixture = try Self.cFixture()
        let helperAddress = try Self.address(of: "_helper", in: fixture.named)
        let callbackAddress = try Self.address(of: "_callback", in: fixture.named)
        let callHelperAddress = try Self.address(of: "_callHelper", in: fixture.named)

        let output = RecordingOutput()
        let result = try await FunctionsRequest(input: Self.filesInput(fixture.stripped), listsOnlyUnnamedFunctions: true).run(output: output)

        #expect(!result.rows.isEmpty)
        #expect(result.rows.allSatisfy { $0.function.name == nil && $0.displayName == nil && $0.context != nil })
        let helper = try #require(result.rows.first { $0.function.location.address == helperAddress })
        #expect(helper.context?.callers.map(\.location.address) == [callHelperAddress])
        #expect(result.rows.contains { $0.function.location.address == callbackAddress })

        let lines = output.printedProduct.split(separator: "\n").map(String.init)
        #expect(lines.count == result.rows.count)
        let helperLine = try #require(lines.first { $0.hasPrefix("0x" + String(helperAddress, radix: 16) + " ") })
        #expect(helperLine.hasSuffix("  -        (only called from _callHelper)"))
        let callbackLine = try #require(lines.first { $0.hasPrefix("0x" + String(callbackAddress, radix: 16) + " ") })
        #expect(callbackLine.hasSuffix("(address taken in _scheduleCallback)"))
        #expect(lines.allSatisfy { $0.hasSuffix(")") })
    }

    /// A listing that names every function needs no context, and computes none.
    @Test func namedRowsCarryNoContext() async throws {
        let fixture = try Self.cFixture()
        let result = try await FunctionsRequest(input: Self.filesInput(fixture.stripped)).run(output: RecordingOutput())
        #expect(result.rows.contains { $0.function.name == nil })
        #expect(result.rows.allSatisfy { ($0.function.name == nil) == ($0.context != nil) })
    }

    // MARK: - Matching

    @Test func matchingFiltersByDisplayName() async throws {
        let library = try Self.swiftFixture()
        let demangled = try await FunctionsRequest(input: Self.filesInput(library), displayNameSubstring: "Engine.reset").run(output: RecordingOutput())
        let names = demangled.rows.compactMap(\.displayName)
        #expect(names.count == demangled.rows.count)
        #expect(names.contains("FunctionsRequestSwiftFixture.Engine.reset()"))
        #expect(names.contains("FunctionsRequestSwiftFixture.Engine.resetAll()"))
        #expect(names.allSatisfy { $0.contains("Engine.reset") })

        // The mangled spelling is what is matched when it is what is printed.
        let mangledSpelling = try await FunctionsRequest(input: Self.filesInput(library), displayNameSubstring: "Engine.reset", swiftSymbolSpelling: .mangled).run(output: RecordingOutput())
        #expect(mangledSpelling.rows.isEmpty)
        let mangled = try await FunctionsRequest(input: Self.filesInput(library), displayNameSubstring: "6EngineV5reset", swiftSymbolSpelling: .mangled).run(output: RecordingOutput())
        #expect(mangled.rows.contains { $0.displayName == "_$s28FunctionsRequestSwiftFixture6EngineV5resetyyF" })
        #expect(mangled.rows.allSatisfy { $0.displayName == $0.function.name?.spelling && $0.displayName?.contains("6EngineV5reset") == true })

        // Unnamed functions have no name to match.
        let fixture = try Self.cFixture()
        let unnamed = try await FunctionsRequest(input: Self.filesInput(fixture.stripped), displayNameSubstring: "0x", listsOnlyUnnamedFunctions: true).run(output: RecordingOutput())
        #expect(unnamed.rows.isEmpty)
        let scheduled = try await FunctionsRequest(input: Self.filesInput(fixture.stripped), displayNameSubstring: "schedule").run(output: RecordingOutput())
        #expect(Set(scheduled.rows.compactMap(\.displayName)) == ["_scheduleCallback", "_scheduleBlock"])
    }

    // MARK: - Inputs

    /// A shared cache's thousands of images make no useful list: one must
    /// be named, and that is checked before the cache is opened.
    @Test func cacheInputWithoutImageIsRejected() async throws {
        await #expect(throws: CrossReferenceRequestError.imageRequired) {
            try await FunctionsRequest(input: .dyldSharedCache(path: "/nonexistent/dyld_shared_cache_arm64e")).run(output: RecordingOutput())
        }
        await #expect(throws: CrossReferenceRequestError.imageRequired) {
            try await FunctionsRequest(input: .systemDyldSharedCache).run(output: RecordingOutput())
        }
    }

    /// Several files are listed image by image, each line naming its image.
    @Test func severalFilesAreListedImageByImage() async throws {
        let fixture = try Self.cFixture()
        let library = try Self.swiftFixture()
        let output = RecordingOutput()
        let result = try await FunctionsRequest(input: .files(paths: [fixture.named.path, library.path], architecture: nil)).run(output: output)
        let imagePaths = result.rows.map(\.imagePath)
        let firstSwiftRow = try #require(imagePaths.firstIndex(of: library.path))
        #expect(imagePaths[..<firstSwiftRow].allSatisfy { $0 == fixture.named.path })
        #expect(imagePaths[firstSwiftRow...].allSatisfy { $0 == library.path })
        let lines = output.printedProduct.split(separator: "\n").map(String.init)
        #expect(lines.count == result.rows.count)
        #expect(lines.first?.split(separator: " ", omittingEmptySubsequences: true)[1] == "libFunctionsRequestFixture.dylib")

        let onlyOne = try await FunctionsRequest(input: .files(paths: [fixture.named.path, library.path], architecture: nil), imageNames: [library.lastPathComponent]).run(output: RecordingOutput())
        #expect(!onlyOne.rows.isEmpty)
        #expect(onlyOne.rows.allSatisfy { $0.imagePath == library.path })
    }

    /// A macOS cache's local symbols are read too, so a small image has
    /// almost no unnamed function; Foundation has thousands.
    @Test(.enabled(if: FullDyldCache.cachedHost != nil, "needs the running system's dyld shared cache"))
    func listsAnImageOfTheSystemCache() async throws {
        let output = RecordingOutput()
        let result = try await FunctionsRequest(input: .systemDyldSharedCache, imageNames: ["Foundation"], listsOnlyUnnamedFunctions: true, limit: 20).run(output: output)
        #expect(result.rows.count == 20)
        #expect(result.isTruncated)
        #expect(result.rows.allSatisfy { $0.imagePath.hasSuffix("/Foundation") && $0.context != nil })
        let lines = output.printedProduct.split(separator: "\n")
        #expect(lines.count == 20)
        #expect(lines.allSatisfy { $0.hasSuffix(")") })
    }

    // MARK: - JSON

    @Test func jsonAddressesAreHexStrings() async throws {
        let fixture = try Self.cFixture()
        let helperAddress = try Self.address(of: "_helper", in: fixture.named)
        let callHelperAddress = try Self.address(of: "_callHelper", in: fixture.named)
        let output = RecordingOutput()
        let result = try await FunctionsRequest(input: Self.filesInput(fixture.stripped), format: .json).run(output: output)
        guard case .data(let data)? = output.products.first, output.products.count == 1 else {
            Issue.record("expected one JSON document, got \(output.products.count) pieces")
            return
        }
        let document = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(document["isTruncated"] as? Bool == false)
        #expect((document["input"] as? [String: Any])?["files"] as? [String] == [fixture.stripped.path])
        let functions = try #require(document["functions"] as? [[String: Any]])
        #expect(functions.count == result.rows.count)
        for function in functions {
            #expect((function["address"] as? String)?.hasPrefix("0x") == true)
            #expect(function["image"] as? String == fixture.stripped.path)
            #expect((function["size"] as? Int).map { $0 > 0 } == true)
        }
        let callHelper = try #require(functions.first { $0["name"] as? String == "_callHelper" })
        #expect(callHelper["nameSource"] as? String == "symbol")
        #expect(callHelper["displayName"] as? String == "_callHelper")
        #expect(callHelper["context"] is NSNull)

        let helper = try #require(functions.first { $0["address"] as? String == "0x" + String(helperAddress, radix: 16) })
        #expect(helper["name"] is NSNull)
        #expect(helper["nameSource"] is NSNull)
        let context = try #require(helper["context"] as? [String: Any])
        #expect(context["summary"] as? String == "only called from _callHelper")
        let callers = try #require(context["callers"] as? [[String: Any]])
        #expect(callers.count == 1)
        #expect(callers.first?["address"] as? String == "0x" + String(callHelperAddress, radix: 16))
        #expect(callers.first?["name"] as? String == "_callHelper")
        #expect(callers.first?["displayName"] as? String == "_callHelper")
        #expect((context["addressTakers"] as? [Any])?.isEmpty == true)
    }

    /// A caller or an address taker in a context reads as a function row
    /// does: `name` as the image spells it, `displayName` as printed — a
    /// Swift caller's mangled symbol and its demangled name.
    @Test func jsonContextFunctionsCarryBothSpellings() async throws {
        let library = try FixtureCompiler.shared.dynamicLibrary(
            named: "FunctionsRequestSwiftContextFixture",
            language: .swift,
            sourceFiles: [FixtureSourceFile(name: "FunctionsRequestSwiftContextFixture.swift", contents: Self.swiftContextSource)]
        )
        let stripped = try CompiledFixtureCopies.strippedCopy(of: library)
        let callerName = "_$s35FunctionsRequestSwiftContextFixture10callScaledyS2iF"
        let output = RecordingOutput()
        try await FunctionsRequest(input: Self.filesInput(stripped), format: .json).run(output: output)
        guard case .data(let data)? = output.products.first, output.products.count == 1 else {
            Issue.record("expected one JSON document, got \(output.products.count) pieces")
            return
        }
        let document = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let functions = try #require(document["functions"] as? [[String: Any]])
        let callers = functions.compactMap { ($0["context"] as? [String: Any])?["callers"] as? [[String: Any]] }.flatMap { $0 }
        let caller = try #require(callers.first { $0["name"] as? String == callerName }, "no context names \(callerName) as a caller")
        #expect(caller["displayName"] as? String == "FunctionsRequestSwiftContextFixture.callScaled(_:)")
    }
}
