import Foundation
import Testing
import MachOKit
@_spi(Internals) import MachOCodeReferences
@_spi(Internals) import ObjCCodeReferences
@testable import CrossReferenceAnalysis

/// The two readers of a function's machine code agree: the hand decoder the
/// cross-reference scan runs, and Capstone, which the disassembly decodes
/// with — each tracking the registers on its own, by rules copied from the
/// scanner (`OperandAddressTracking` in MachOKitExtensions'
/// `MachODisassembly`). A change to the scanner's register rules that is not
/// made to the copy shows here (evolution proposal
/// `function-catalog-and-annotated-disassembly`, step 4).
///
/// The sample is `callSitesMatchCapstone`'s: some 400 functions spread over
/// AppKit, read in the test process.
@Suite(.enabled(if: SharedAnalyzer.analyzer != nil, "needs an arm64 process with a dyld shared cache"))
struct DisassemblyScanAgreementTests {
    private var analyzer: CrossReferenceAnalyzer { SharedAnalyzer.analyzer! }

    private func sampledAppKitFunctions() throws -> [CodeFunction] {
        let appKit = try #require(analyzer.imagePaths.firstIndex { $0.hasSuffix("/AppKit.framework/Versions/C/AppKit") }, "no AppKit")
        let functions = analyzer.functions(inImageAt: appKit)
        return stride(from: 0, to: functions.count, by: max(1, functions.count / 400)).map { functions[$0] }.filter { $0.size >= 4 }
    }

    private static func describe(_ function: CodeFunction) -> String {
        "\(function.name?.spelling ?? "unnamed") at 0x\(String(function.location.address, radix: 16))"
    }

    /// Every reference the scan records for a function lies on an
    /// instruction the disassembly decoded.
    @Test func everyReferenceLiesOnADecodedInstruction() throws {
        var comparedReferenceCount = 0
        var counterexamples: [String] = []
        for function in try sampledAppKitFunctions() {
            let decodedAddresses = Set(try analyzer.disassembly(of: function).instructions.map(\.address))
            for reference in analyzer.references(madeBy: function) {
                comparedReferenceCount += 1
                if !decodedAddresses.contains(reference.instructionAddress), counterexamples.count < 5 {
                    counterexamples.append("\(Self.describe(function)): reference at 0x\(String(reference.instructionAddress, radix: 16)) to \(reference.target)")
                }
            }
        }
        #expect(counterexamples.isEmpty, "\(counterexamples)")
        #expect(comparedReferenceCount > 1000, "\(comparedReferenceCount) references")
    }

    /// Every call and tail call the scan reads as going straight to its
    /// target is a call or a branch in the disassembly, to the same place:
    /// the function the scan names starts where the disassembly's target
    /// function does, or at the very address the instruction makes.
    @Test func directCallTargetsAgreeWithTheScan() throws {
        var comparedCallCount = 0
        var comparedFunctionTargetCount = 0
        var counterexamples: [String] = []
        for function in try sampledAppKitFunctions() {
            let instructionsByAddress = Dictionary(uniqueKeysWithValues: try analyzer.disassembly(of: function).instructions.map { ($0.address, $0) })
            for reference in analyzer.references(madeBy: function) where reference.route == .direct && reference.kind != .reference {
                comparedCallCount += 1
                let instruction = instructionsByAddress[reference.instructionAddress]
                func record(_ problem: String) {
                    if counterexamples.count < 5 { counterexamples.append("\(Self.describe(function)), 0x\(String(reference.instructionAddress, radix: 16)) (\(instruction.map { "\($0.mnemonic) \($0.operandText)" } ?? "no instruction")): \(problem)") }
                }
                guard let operandAddress = instruction?.operandAddress, operandAddress.role == .callTarget || operandAddress.role == .branchTarget else {
                    record("no call or branch target in the disassembly for \(reference.target)")
                    continue
                }
                switch reference.target {
                case .function(let location):
                    comparedFunctionTargetCount += 1
                    if operandAddress.function?.location != location, operandAddress.address != location.address {
                        record("the scan calls \(location), the disassembly 0x\(String(operandAddress.address, radix: 16)) in \(operandAddress.function.map(Self.describe) ?? "no function")")
                    }
                case .unrecognized(let address):
                    if operandAddress.address != address {
                        record("the scan reaches 0x\(String(address, radix: 16)), the disassembly 0x\(String(operandAddress.address, radix: 16))")
                    }
                default:
                    break
                }
            }
        }
        #expect(counterexamples.isEmpty, "\(counterexamples)")
        // AppKit sends most of its calls through stubs: 356 of the sample go
        // straight to their target on macOS 27.2.
        #expect(comparedCallCount > 200, "\(comparedCallCount) calls, \(comparedFunctionTargetCount) to functions")
        #expect(comparedFunctionTargetCount > 100)
    }
}
