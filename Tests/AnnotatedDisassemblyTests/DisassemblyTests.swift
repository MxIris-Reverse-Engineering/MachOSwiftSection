import Foundation
import Testing
import MachOKit
import SwiftSectionFixtureSupport
@_spi(Internals) import MachOCodeReferences
@_spi(Internals) import ObjCCodeReferences
@testable import CrossReferenceAnalysis
@testable import AnnotatedDisassembly
import CrossReferenceTestingSupport

/// The facade's disassembly of one function: Capstone's instructions, the
/// address each one's operands make — symbolicated, its function named —
/// and the scan's references on the instructions that made them (evolution
/// proposal `function-catalog-and-annotated-disassembly`, step 4).
@Suite
struct DisassemblyTests {
    /// A call to a function of the library, one through a stub to `puts`, a
    /// C string built by `adrp` / `add`, and a send of a message whose
    /// selector the scan names.
    private static let source = """
    #import <Foundation/Foundation.h>
    #include <stdio.h>
    __attribute__((noinline)) int disassemblyCallee(int value) { return value * 3; }
    __attribute__((noinline)) const char *disassemblyString(void) { return "disassembled characters"; }
    int disassemblyCaller(id object, int value) {
        puts(disassemblyString());
        [object removeAllObjects];
        return disassemblyCallee(value) + 1;
    }
    """

    private func fixtureAnalyzer() throws -> CrossReferenceAnalyzer {
        try Self.fixtureAnalyzer()
    }

    private static func fixtureAnalyzer() throws -> CrossReferenceAnalyzer {
        let library = try FixtureCompiler.shared.dynamicLibrary(
            named: "Disassembly",
            language: .c,
            sourceFiles: [FixtureSourceFile(name: "Disassembly.m", contents: Self.source)],
            arguments: ["-arch", "arm64", "-O1", "-fobjc-arc", "-framework", "Foundation"]
        )
        return try CrossReferenceAnalyzer(machOFiles: [MachOFile(url: library)], recordingStringReferences: true)
    }

    private func function(named name: String, in analyzer: CrossReferenceAnalyzer) throws -> CodeFunction {
        try #require(analyzer.functions(inImageAt: 0).first { $0.name == .symbol(name) }, "no function \(name)")
    }

    /// Every word of the function is one instruction, in address order, and
    /// every reference the scan records for the function sits on the
    /// instruction at its address, in the scan's order: the call, the send,
    /// the string.
    @Test func referencesAreAttachedToTheirInstructions() throws {
        let analyzer = try fixtureAnalyzer()
        let caller = try function(named: "_disassemblyCaller", in: analyzer)
        let callee = try function(named: "_disassemblyCallee", in: analyzer)
        let disassembly = try analyzer.disassembly(of: caller)

        #expect(disassembly.function == caller)
        #expect(disassembly.imagePath == analyzer.imagePaths[0])
        #expect(disassembly.instructions.map(\.address) == Array(stride(from: caller.location.address, to: caller.location.address + UInt64(caller.size), by: 4)))

        let references = analyzer.references(madeBy: caller)
        try #require(references.count >= 3, "\(references.map(\.target))")
        #expect(disassembly.instructions.flatMap(\.references) == references)
        for instruction in disassembly.instructions {
            #expect(instruction.references.allSatisfy { $0.instructionAddress == instruction.address }, "0x\(String(instruction.address, radix: 16))")
        }

        let calleeCall = try #require(disassembly.instructions.first { $0.references.contains { $0.target == .function(callee.location) } })
        #expect(calleeCall.mnemonic == "bl")
        #expect(calleeCall.operandAddress?.role == .callTarget)
        #expect(calleeCall.operandAddress?.address == callee.location.address)
        #expect(calleeCall.operandAddress?.function == callee)
        let send = disassembly.instructions.first { instruction in
            instruction.references.contains { if case .messageSend("removeAllObjects", _) = $0.target { true } else { false } }
        }
        #expect(send?.operandAddress?.role == .callTarget || send?.operandAddress?.role == .branchTarget)

        // The string's own function: `adrp` carries nothing, the `add`
        // completing it carries the address, the string and the reference.
        let stringFunction = try analyzer.disassembly(of: function(named: "_disassemblyString", in: analyzer))
        let completion = try #require(stringFunction.instructions.first { $0.references.contains { $0.target == .cString("disassembled characters") } })
        #expect(completion.mnemonic == "add")
        #expect(completion.operandAddress?.role == .materialized)
        #expect(completion.operandAddress?.symbolication.meaning == .cString("disassembled characters"))
        #expect(completion.operandAddress?.function == nil)
        let page = try #require(stringFunction.instructions.first { $0.address == completion.address - 4 })
        #expect(page.mnemonic == "adrp")
        #expect(page.operandAddress == nil)
    }

    /// A function that is no function of the analyzer's — an address no
    /// image maps, an address inside a function's body — is refused, not
    /// read.
    @Test func unmappedFunctionThrows() throws {
        let analyzer = try fixtureAnalyzer()
        let callee = try function(named: "_disassemblyCallee", in: analyzer)
        let unmapped = CodeFunction(location: CodeLocation(imageIndex: 0, address: 0x7FFF_0000_0000), size: 16, name: nil, foldedSymbolNames: [], isRuntimeHelper: false)
        let inside = CodeFunction(location: CodeLocation(imageIndex: 0, address: callee.location.address + 4), size: 4, name: nil, foldedSymbolNames: [], isRuntimeHelper: false)
        for function in [unmapped, inside] {
            let error = try #require(throws: CrossReferenceAnalyzer.DisassemblyError.self) {
                try analyzer.disassembly(of: function)
            }
            #expect(error.code == .noFunctionStart)
            #expect(error.function == function.location)
        }
    }

    /// A function of an image the analyzer does not have is refused like
    /// any other function that is not its own, not read out of bounds. Run
    /// in a child process: the out-of-bounds read it guards against traps.
    @Test func aFunctionOfAnotherImageThrows() async {
        await #expect(processExitsWith: .success) {
            do {
                let analyzer = try Self.fixtureAnalyzer()
                let location = CodeLocation(imageIndex: analyzer.imageCount, address: 0x4000)
                let foreign = CodeFunction(location: location, size: 4, name: nil, foldedSymbolNames: [], isRuntimeHelper: false)
                _ = try analyzer.disassembly(of: foreign)
                exit(2)
            } catch let error as CrossReferenceAnalyzer.DisassemblyError {
                exit(error.code == .noFunctionStart && error.function == CodeLocation(imageIndex: 1, address: 0x4000) ? EXIT_SUCCESS : 3)
            } catch {
                exit(EXIT_FAILURE)
            }
        }
    }

    /// Where a branch, a call or a materialized address lands in a
    /// function, the function is named as `function(containing:)` names it:
    /// from the symbol table (AppKit), the export trie and the Swift
    /// metadata (SiriAppIntents, whose symbol table holds two entries), and
    /// the Objective-C method lists (Matter, whose methods carry no
    /// symbols). The images are those `FallbackNamingTests` picked for
    /// what macOS 27.2 strips from them.
    @Test(.enabled(if: SharedAnalyzer.analyzer != nil, "needs an arm64 process with a dyld shared cache"))
    func targetFunctionsAreNamedFromFourSources() throws {
        let analyzer = try #require(SharedAnalyzer.analyzer)
        enum NameSource: String, CaseIterable {
            case symbolTable, exportTrie, objectiveCMethodList, swiftMetadata
        }
        var found: [NameSource: String] = [:]
        var mismatches: [String] = []
        var checkedTargetCount = 0
        let images: [(suffix: String, sources: Set<NameSource>)] = [
            ("/AppKit.framework/Versions/C/AppKit", [.symbolTable]),
            ("/SiriAppIntents.framework/Versions/A/SiriAppIntents", [.exportTrie, .swiftMetadata]),
            ("/Matter.framework/Versions/A/Matter", [.objectiveCMethodList]),
        ]
        for (suffix, sources) in images {
            let imageIndex = try #require(analyzer.imagePaths.firstIndex { $0.hasSuffix(suffix) }, "no image ending with \(suffix)")
            let functions = analyzer.functions(inImageAt: imageIndex)
            for function in stride(from: 0, to: functions.count, by: max(1, functions.count / 3000)).map({ functions[$0] }) {
                if sources.isSubset(of: Set(found.keys)) { break }
                for instruction in try analyzer.disassembly(of: function).instructions {
                    guard let operandAddress = instruction.operandAddress, let target = operandAddress.function else { continue }
                    checkedTargetCount += 1
                    let expected = analyzer.function(containing: CodeLocation(imageIndex: target.location.imageIndex, address: operandAddress.address))
                    if target != expected || operandAddress.role == .load || operandAddress.role == .store || operandAddress.role == .literalLoad {
                        if mismatches.count < 5 { mismatches.append("0x\(String(instruction.address, radix: 16)) \(operandAddress.role): \(target) / \(String(describing: expected))") }
                        continue
                    }
                    let expectedMeaning = AddressSymbolication.Meaning.function(start: target.location, name: target.name?.spelling, offset: operandAddress.address - target.location.address)
                    if operandAddress.symbolication.meaning != expectedMeaning, mismatches.count < 5 {
                        mismatches.append("0x\(String(instruction.address, radix: 16)): \(operandAddress.symbolication.meaning) / \(expectedMeaning)")
                    }
                    let source: NameSource? = switch target.name {
                    case .symbol(let name)?:
                        Self.symbolTableNames(target, in: analyzer) ? .symbolTable : (name.isEmpty ? nil : .exportTrie)
                    case .objectiveCMethod?: .objectiveCMethodList
                    case .swiftMetadata?: .swiftMetadata
                    case nil: nil
                    }
                    if let source, found[source] == nil { found[source] = "\(target.name!.spelling) from 0x\(String(instruction.address, radix: 16))" }
                }
            }
        }
        #expect(mismatches.isEmpty, "\(mismatches)")
        // Each image is read only until its sources turn up: a few dozen targets.
        #expect(checkedTargetCount >= NameSource.allCases.count, "\(checkedTargetCount) targets checked")
        #expect(Set(found.keys) == Set(NameSource.allCases), "found \(found)")
    }

    /// Whether the symbol table, rather than a fallback source, names the
    /// function.
    private static func symbolTableNames(_ function: CodeFunction, in analyzer: CrossReferenceAnalyzer) -> Bool {
        let table = analyzer.functionTable(ofImageAt: function.location.imageIndex)
        guard let index = table.functionIndex(containing: function.location.address) else { return false }
        return table.primaryName(ofFunctionAt: index) != nil
    }
}
