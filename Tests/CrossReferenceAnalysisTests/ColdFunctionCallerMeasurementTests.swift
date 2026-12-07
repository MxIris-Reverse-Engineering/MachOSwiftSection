import Foundation
import Testing
import MachOKit
import SwiftSectionFixtureSupport
@testable import CrossReferenceAnalysis

/// How often an unnamed function's context names what its lost symbol said:
/// a hot/cold-split `….cold.N` function, stripped of its name, should be
/// only called from the function the name was split from (evolution
/// proposal `function-catalog-and-annotated-disassembly`, step 6). A spike on
/// Xcode 27.2's `DVTFoundation` measured 94% from `otool -tV` text.
///
/// Opt-in: set `CROSS_REFERENCE_COLD_CALLER_INPUT` to a thin arm64 file that
/// keeps its local symbols, such as
/// `/Applications/Xcode.app/Contents/SharedFrameworks/DVTFoundation.framework/Versions/A/DVTFoundation`.
/// The file is read with its symbols for the answer, and a copy stripped of
/// them (`strip -x`) is what the contexts are computed on. The counts go to
/// standard error.
@Suite(.enabled(if: ColdFunctionCallerMeasurementEnvironment.inputPath != nil, "set CROSS_REFERENCE_COLD_CALLER_INPUT"))
struct ColdFunctionCallerMeasurementTests {
    @Test func strippedColdFunctionsAreOnlyCalledFromTheFunctionTheirNameSplitFrom() throws {
        let input = URL(fileURLWithPath: try #require(ColdFunctionCallerMeasurementEnvironment.inputPath))
        let named = try CrossReferenceAnalyzer(machOFiles: [MachOFile(url: input)])

        var startsBySymbol: [String: UInt64] = [:]
        var coldFunctions: [(start: UInt64, splitFrom: String)] = []
        for function in named.functions(inImageAt: 0) {
            let symbols = (function.name.map { [$0.spelling] } ?? []) + function.foldedSymbolNames
            for symbol in symbols {
                startsBySymbol[symbol] = function.location.address
                if let range = symbol.range(of: ".cold.", options: .backwards), symbol[range.upperBound...].allSatisfy(\.isNumber) {
                    coldFunctions.append((function.location.address, String(symbol[..<range.lowerBound])))
                }
            }
        }
        try #require(!coldFunctions.isEmpty, "\(input.path) has no .cold.N symbols")

        let stripped = try CrossReferenceAnalyzer(machOFiles: [MachOFile(url: CompiledFixtureCopies.strippedCopy(of: input))])
        let contexts = stripped.unnamedFunctionContexts(inImageAt: 0)
        let matchingCount = coldFunctions.count { coldFunction in
            guard let context = contexts[CodeLocation(imageIndex: 0, address: coldFunction.start)],
                  context.callers.count == 1,
                  let splitFromStart = startsBySymbol[coldFunction.splitFrom]
            else { return false }
            return context.callers[0].location.address == splitFromStart
        }
        let share = Double(matchingCount) / Double(coldFunctions.count)
        let line = "\(input.lastPathComponent): \(matchingCount) of \(coldFunctions.count) .cold functions (\(String(format: "%.1f", share * 100))%) have exactly one caller, the function their name was split from; \(contexts.count) unnamed functions in the stripped copy\n"
        fputs(line, stderr)
        #expect((0.92...0.96).contains(share), "\(line)")
    }
}

enum ColdFunctionCallerMeasurementEnvironment {
    static let inputPath = ProcessInfo.processInfo.environment["CROSS_REFERENCE_COLD_CALLER_INPUT"]
}
