import Foundation
import Testing
import MachOKit
@_spi(Internals) import MachOCodeReferences
@_spi(Internals) import ObjCCodeReferences
@testable import CrossReferenceAnalysis
@testable import AnnotatedDisassembly
import CrossReferenceTestingSupport

/// What an address a disassembled instruction builds is, in a shared cache
/// whose builder rewrote or resolved it (step 6A of
/// `function-catalog-and-annotated-disassembly`). The addresses come from
/// `-[NSOperation start]`'s disassembly; the rest of the symbolication
/// tests, which need none, are `CrossReferenceAnalysisTests`'
/// `SymbolicationTests`.
@Suite
struct DisassemblySymbolicationTests {
    /// This Mac's shared cache, read in the process and from its file.
    private static var hostCacheAnalyzers: [(reader: String, analyzer: CrossReferenceAnalyzer)] {
        [("process", SharedAnalyzer.analyzer), ("file", RunningCacheFileAnalyzer.analyzer)].compactMap { reader, analyzer in analyzer.map { (reader, $0) } }
    }

    /// Foundation's `-[NSOperation start]`, which raises with its own
    /// `_cmd` when the operation is not ready: `adrp x8; add x1, x8, #…`,
    /// then `bl __NSMethodExceptionProem`.
    static func operationStart(in analyzer: CrossReferenceAnalyzer) throws -> FunctionDisassembly {
        let foundation = try #require(analyzer.imagePaths.firstIndex { $0.hasSuffix("/Foundation.framework/Versions/C/Foundation") })
        let function = try #require(analyzer.functions(inImageAt: foundation).first { $0.name == .symbol("-[NSOperation start]") }, "Foundation has no -[NSOperation start]")
        return try analyzer.disassembly(of: function)
    }

    /// The `add x1` that builds the `_cmd` `-[NSOperation start]` hands to
    /// `_NSMethodExceptionProem`.
    static func selectorArgumentAddress(in disassembly: FunctionDisassembly) throws -> UInt64 {
        let instructions = disassembly.instructions
        let call = try #require(instructions.firstIndex { $0.operandAddress?.role == .callTarget && $0.operandAddress?.function?.name == .symbol("__NSMethodExceptionProem") }, "no call to _NSMethodExceptionProem")
        let selectorInstruction = try #require(instructions[..<call].last { $0.mnemonic == "add" && $0.operandText.hasPrefix("x1,") })
        return try #require(selectorInstruction.operandAddress?.address)
    }

    /// The shared cache builder rewrites a selector reference's
    /// `adrp` / `ldr` into an `adrp` / `add` of the selector string, which
    /// a macOS 27 cache keeps with every other in libobjc's `__OBJC_RO` — a
    /// segment with no section. The address is the selector's characters,
    /// not the nearest symbol a hundred megabytes below.
    @Test(.enabled(if: SharedAnalyzer.analyzer != nil, "needs an arm64 process with a dyld shared cache"))
    func aSelectorStringACacheLoadWasRewrittenIntoIsASelector() throws {
        for (reader, analyzer) in Self.hostCacheAnalyzers {
            let address = try Self.selectorArgumentAddress(in: Self.operationStart(in: analyzer))
            let symbolication = analyzer.symbolication(of: address)
            #expect(symbolication.meaning == .cString("start"), "\(reader): \(symbolication)")
            #expect(symbolication.sectionName == nil, "\(reader)")
            #expect(symbolication.liesAmongSelectorStrings, "\(reader): \(symbolication)")
        }
    }

    /// A slot of the GOT a shared cache keeps outside every image holds the
    /// address of `___stack_chk_guard` — the cache builder resolved its bind
    /// — and names it, as a standalone file's slot binding by name does.
    @Test(.enabled(if: SharedAnalyzer.analyzer != nil, "needs an arm64 process with a dyld shared cache"))
    func aSlotHoldingADataSymbolNamesIt() throws {
        for (reader, analyzer) in Self.hostCacheAnalyzers {
            let disassembly = try Self.operationStart(in: analyzer)
            let slots = disassembly.instructions.compactMap { instruction -> (slot: UInt64, target: CodeReferenceTarget)? in
                guard let operandAddress = instruction.operandAddress, operandAddress.role == .load,
                      case .pointerSlot(.globalOffsetTable, let target) = operandAddress.symbolication.meaning
                else { return nil }
                return (operandAddress.address, target)
            }
            let guardSlot = try #require(slots.first { $0.target == .importedSymbol(name: "___stack_chk_guard") }, "\(reader): \(slots.map(\.target))")
            // What the slot holds, read without the analysis: libsystem_c's symbol.
            let slotContent = analyzer.memory.slotContent(at: analyzer.imageSet.images[0].runtimeAddress(ofUnslid: guardSlot.slot))
            guard case .address(let value)? = slotContent, let imageIndex = analyzer.imageSet.imageIndex(containingDataAddress: value) else {
                Issue.record("\(reader): \(String(describing: slotContent))")
                continue
            }
            #expect(analyzer.imagePaths[imageIndex].hasSuffix("/libsystem_c.dylib"), "\(reader)")
            #expect(analyzer.symbolication(of: analyzer.imageSet.images[imageIndex].unslidAddress(ofRuntime: value)).meaning == .symbol(name: "___stack_chk_guard", offset: 0), "\(reader)")
        }
    }
}
