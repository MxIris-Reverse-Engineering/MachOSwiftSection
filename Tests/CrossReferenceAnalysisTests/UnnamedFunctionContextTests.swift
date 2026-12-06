import Foundation
import Testing
import MachOKit
import SwiftSectionFixtureSupport
@testable import CrossReferenceAnalysis

/// What tells apart a function nothing names: who calls it and where its
/// address is taken (evolution proposal
/// `function-catalog-and-annotated-disassembly`, step 6).
///
/// The fixture is compiled with its local symbols and then stripped of
/// them: the copy keeps every function at the address the original named
/// it at, so the tests find the unnamed ones by their old names.
@Suite
struct UnnamedFunctionContextTests {
    /// `helper` has one caller and `callback` none — its address goes to
    /// `dispatch_async_f`. The block captures `value`, so it is built on the
    /// stack in `scheduleBlock`, which takes its invoke function's address.
    /// `recurse` calls itself twice, which no optimization turns into a
    /// loop, and is called from `callRecurse` alone.
    private static let source = """
    #include <dispatch/dispatch.h>
    extern void consume(int value);
    static __attribute__((noinline)) int helper(int value) { consume(value); return value * 3; }
    int callHelper(int value) { return helper(value) + 1; }
    static __attribute__((noinline)) int recurse(int value) { if (value < 2) { consume(value); return value; } return recurse(value - 1) * value + recurse(value - 2); }
    int callRecurse(int value) { return recurse(value) + 1; }
    static __attribute__((noinline)) void callback(void *context) { consume((int)(long)context); }
    void scheduleCallback(void) { dispatch_async_f(dispatch_get_main_queue(), 0, callback); }
    void scheduleBlock(int value) { dispatch_async(dispatch_get_main_queue(), ^{ consume(value); }); }
    """

    private struct Fixture {
        /// The library as compiled, local symbols included.
        let named: CrossReferenceAnalyzer
        /// The same library stripped of its local symbols.
        let stripped: CrossReferenceAnalyzer
        let contexts: [CodeLocation: UnnamedFunctionContext]

        /// The function the original names `symbol`, as the stripped copy
        /// reads it.
        func strippedFunction(named symbol: String) throws -> CodeFunction {
            let original = try #require(named.functions(inImageAt: 0).first { $0.name == .symbol(symbol) }, "no \(symbol)")
            return try #require(stripped.function(containing: original.location))
        }

        func strippedFunction(namedWithPrefix prefix: String) throws -> CodeFunction {
            let original = try #require(named.functions(inImageAt: 0).first { $0.name?.spelling.hasPrefix(prefix) == true }, "no \(prefix)…")
            return try #require(stripped.function(containing: original.location))
        }
    }

    private static func fixture() throws -> Fixture {
        let library = try FixtureCompiler.shared.dynamicLibrary(
            named: "UnnamedFunctionContexts",
            language: .c,
            sourceFiles: [FixtureSourceFile(name: "UnnamedFunctionContexts.c", contents: source)],
            arguments: ["-arch", "arm64", "-O", "-fblocks", "-Wl,-undefined,dynamic_lookup"]
        )
        let stripped = try CrossReferenceAnalyzer(machOFiles: [MachOFile(url: CompiledFixtureCopies.strippedCopy(of: library))])
        return Fixture(
            named: try CrossReferenceAnalyzer(machOFiles: [MachOFile(url: library)]),
            stripped: stripped,
            contexts: stripped.unnamedFunctionContexts(inImageAt: 0)
        )
    }

    // MARK: - Contexts

    @Test func aStaticFunctionWithOneCallerNamesIt() throws {
        let fixture = try Self.fixture()
        let helper = try fixture.strippedFunction(named: "_helper")
        try #require(helper.name == nil, "stripping left \(String(describing: helper.name))")
        let callHelper = try fixture.strippedFunction(named: "_callHelper")
        let context = try #require(fixture.contexts[helper.location])
        #expect(context.callers == [callHelper])
        #expect(context.addressTakers.isEmpty)
        #expect(context.summary() == "only called from _callHelper")
    }

    /// A function calling itself is not its own caller: a recursive static
    /// function called from one other function is called from that one
    /// alone.
    @Test func aRecursiveFunctionIsNotItsOwnCaller() throws {
        let fixture = try Self.fixture()
        let recurse = try fixture.strippedFunction(named: "_recurse")
        try #require(recurse.name == nil)
        // The scan does read the recursion as a call to the function itself.
        #expect(fixture.stripped.references(madeBy: recurse).contains { $0.target == .function(recurse.location) && $0.kind != .reference })
        let callRecurse = try fixture.strippedFunction(named: "_callRecurse")
        let context = try #require(fixture.contexts[recurse.location])
        #expect(context.callers == [callRecurse])
        #expect(context.addressTakers.isEmpty)
        #expect(context.summary() == "only called from _callRecurse")
    }

    @Test func aCallbackNamesTheFunctionTakingItsAddress() throws {
        let fixture = try Self.fixture()
        let callback = try fixture.strippedFunction(named: "_callback")
        try #require(callback.name == nil)
        let scheduleCallback = try fixture.strippedFunction(named: "_scheduleCallback")
        let context = try #require(fixture.contexts[callback.location])
        #expect(context.callers.isEmpty)
        #expect(context.addressTakers == [scheduleCallback])
        #expect(context.summary() == "address taken in _scheduleCallback")
    }

    @Test func aStackBlockInvokeNamesTheFunctionBuildingTheBlock() throws {
        let fixture = try Self.fixture()
        let invoke = try fixture.strippedFunction(namedWithPrefix: "___scheduleBlock_block_invoke")
        try #require(invoke.name == nil)
        let scheduleBlock = try fixture.strippedFunction(named: "_scheduleBlock")
        let context = try #require(fixture.contexts[invoke.location])
        #expect(context.callers.isEmpty)
        #expect(context.addressTakers == [scheduleBlock])
    }

    /// Every unnamed function has an entry, and only they do.
    @Test func namedFunctionsAreLeftOut() throws {
        let fixture = try Self.fixture()
        let functions = fixture.stripped.functions(inImageAt: 0)
        let unnamedLocations = Set(functions.filter { $0.name == nil }.map(\.location))
        try #require(unnamedLocations.count >= 3)
        #expect(Set(fixture.contexts.keys) == unnamedLocations)
    }

    // MARK: - Summary

    private static func function(at address: UInt64, _ name: CodeFunction.Name?) -> CodeFunction {
        CodeFunction(location: CodeLocation(imageIndex: 0, address: address), size: 16, name: name, foldedSymbolNames: [], isRuntimeHelper: false)
    }

    private static let initWithName = function(at: 0x1000, .objectiveCMethod(className: "NSCache", selector: "initWithName:", isClassMethod: false))
    private static let start = function(at: 0x2000, .symbol("-[NSOperation start]"))

    @Test func aSummaryNamesTheOnlyCaller() {
        #expect(UnnamedFunctionContext(callers: [Self.initWithName], addressTakers: []).summary() == "only called from -[NSCache initWithName:]")
    }

    /// Up to three callers are named; more are counted and cut with `…`.
    @Test func aSummaryCountsSeveralCallersAndNamesTheFirstThree() {
        let callers = (1...4).map { Self.function(at: UInt64($0) * 0x100, .symbol("_caller\($0)")) }
        #expect(UnnamedFunctionContext(callers: Array(callers.prefix(2)), addressTakers: []).summary() == "called from 2 functions: _caller1, _caller2")
        #expect(UnnamedFunctionContext(callers: Array(callers.prefix(3)), addressTakers: []).summary() == "called from 3 functions: _caller1, _caller2, _caller3")
        #expect(UnnamedFunctionContext(callers: callers, addressTakers: []).summary() == "called from 4 functions: _caller1, _caller2, _caller3, …")
    }

    @Test func aSummaryNamesWhereTheAddressIsTaken() {
        #expect(UnnamedFunctionContext(callers: [], addressTakers: [Self.start]).summary() == "address taken in -[NSOperation start]")
        #expect(UnnamedFunctionContext(callers: [], addressTakers: [Self.start, Self.initWithName]).summary()
            == "address taken in 2 functions: -[NSOperation start], -[NSCache initWithName:]")
    }

    /// A function whose address is taken is not called only from its
    /// callers: whoever holds the address may call it too.
    @Test func aSummaryWithCallersAndAddressTakersSaysBoth() {
        #expect(UnnamedFunctionContext(callers: [Self.initWithName], addressTakers: [Self.start]).summary()
            == "called from -[NSCache initWithName:]; address taken in -[NSOperation start]")
    }

    @Test func aSummaryWithNothingFoundSaysSo() {
        #expect(UnnamedFunctionContext(callers: [], addressTakers: []).summary() == "no caller found")
    }

    /// Names follow the annotated text's rule: a Swift name demangled with
    /// its module unless the mangled spelling is asked for, a function
    /// nothing names by its address.
    @Test func aSummarySpellsNamesLikeTheAnnotatedText() {
        let reset = Self.function(at: 0x3000, .symbol("$s10Calculator6EngineC5resetyyF"))
        let unnamed = Self.function(at: 0x4abc, nil)
        let context = UnnamedFunctionContext(callers: [reset, unnamed], addressTakers: [])
        #expect(context.summary() == "called from 2 functions: Calculator.Engine.reset(), 0x4abc")
        #expect(context.summary(swiftSymbols: .mangled) == "called from 2 functions: $s10Calculator6EngineC5resetyyF, 0x4abc")
    }

    /// The one public spelling of a name, which `swift-section functions`
    /// prints: the rule the summary and the annotated text follow.
    @Test func aNameIsSpelledLikeTheAnnotatedText() {
        let reset = CodeFunction.Name.symbol("$s10Calculator6EngineC5resetyyF")
        #expect(reset.displayName() == "Calculator.Engine.reset()")
        #expect(reset.displayName(swiftSymbols: .mangled) == "$s10Calculator6EngineC5resetyyF")
        #expect(CodeFunction.Name.swiftMetadata(mangledName: "$s10Calculator6EngineCMa").displayName() == "type metadata accessor for Calculator.Engine")
        #expect(CodeFunction.Name.objectiveCMethod(className: "NSCache", selector: "initWithName:", isClassMethod: false).displayName() == "-[NSCache initWithName:]")
        #expect(CodeFunction.Name.symbol("_CFCacheCreate").displayName() == "_CFCacheCreate")
        #expect(CodeFunction.Name.symbol("_$sNotAMangling").displayName() == "_$sNotAMangling")
    }
}
