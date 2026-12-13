import Foundation
import Testing
import MachOKit
import SwiftSectionFixtureSupport
@_spi(Internals) import MachOCodeReferences
@_spi(Internals) import ObjCCodeReferences
@_spi(Internals) import ARM64InstructionDecoding
@testable import CrossReferenceAnalysis
@testable import AnnotatedDisassembly
import CrossReferenceTestingSupport

/// The two readers of a function's machine code agree: the hand decoder the
/// cross-reference scan runs, and Capstone, which the disassembly decodes
/// with — each tracking the registers on its own, by rules copied from the
/// scanner (`OperandAddressTracking` in MachOKitExtensions'
/// `MachODisassembly`). A change to the scanner's register rules — what an
/// instruction writes, what a call forgets, how paths meet where they join,
/// what a loop's head knows — that is not made to the copy shows in
/// `registerBuiltAddressesAgreeWithTheScanner` and
/// `handWrittenPathsAgreeWithTheScanner`, which run the scanner itself and
/// compare the address every address-building instruction and every load
/// it reads makes, both ways (evolution proposal
/// `function-catalog-and-annotated-disassembly`, step 4). Compiled code
/// rarely reads a register one path leaves unknown, so a rule that only
/// keeps more than the scanner shows in the hand-written functions, not in
/// the sample.
///
/// The sample is `callSitesMatchCapstone`'s: some 400 functions spread over
/// AppKit, read in the test process.
@Suite(.enabled(if: SharedAnalyzer.analyzer != nil, "needs an arm64 process with a dyld shared cache"))
struct DisassemblyScanAgreementTests {
    private var analyzer: CrossReferenceAnalyzer { SharedAnalyzer.analyzer! }

    private func sampledAppKitFunctions(count: Int = 400) throws -> [CodeFunction] {
        let appKit = try #require(analyzer.imagePaths.firstIndex { $0.hasSuffix("/AppKit.framework/Versions/C/AppKit") }, "no AppKit")
        let functions = analyzer.functions(inImageAt: appKit)
        return stride(from: 0, to: functions.count, by: max(1, functions.count / count)).map { functions[$0] }.filter { $0.size >= 4 }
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

    /// Every reference the scan reaches through a register — an address
    /// `adr` or `adrp` / `add` built, a slot loaded through such an address,
    /// a literal load — lies on an instruction the disassembly gives an
    /// address built the same way; where the reference says the address —
    /// a function's or an Objective-C class's, built — it is the same.
    @Test func registerReachedReferencesHaveTheirAddressInTheDisassembly() throws {
        let registerRoutes: Set<CodeReference.Route> = [.addressMaterialization, .pointerSlot, .literalLoad]
        let registerRoles: Set<OperandAddress.Role> = [.materialized, .load, .literalLoad]
        var comparedReferenceCount = 0
        var comparedAddressCount = 0
        var counterexamples: [String] = []
        for function in try sampledAppKitFunctions() {
            let instructionsByAddress = Dictionary(uniqueKeysWithValues: try analyzer.disassembly(of: function).instructions.map { ($0.address, $0) })
            for reference in analyzer.references(madeBy: function) where registerRoutes.contains(reference.route) {
                comparedReferenceCount += 1
                let instruction = instructionsByAddress[reference.instructionAddress]
                func record(_ problem: String) {
                    if counterexamples.count < 5 { counterexamples.append("\(Self.describe(function)), 0x\(String(reference.instructionAddress, radix: 16)) (\(instruction.map { "\($0.mnemonic) \($0.operandText)" } ?? "no instruction")): \(problem)") }
                }
                guard let operandAddress = instruction?.operandAddress, registerRoles.contains(operandAddress.role) else {
                    record("no built address in the disassembly for \(reference.route) \(reference.target)")
                    continue
                }
                guard reference.route == .addressMaterialization else { continue }
                let expectedAddress: UInt64? = switch reference.target {
                case .function(let location): location.address
                case .objectiveCClass(_, let location): location.address
                default: nil
                }
                guard let expectedAddress else { continue }
                comparedAddressCount += 1
                if operandAddress.address != expectedAddress {
                    record("the scan builds 0x\(String(expectedAddress, radix: 16)) (\(reference.target)), the disassembly 0x\(String(operandAddress.address, radix: 16))")
                }
            }
        }
        #expect(counterexamples.isEmpty, "\(counterexamples)")
        // 477 references, 94 addresses compared on macOS 27.2.
        #expect(comparedReferenceCount > 300, "\(comparedReferenceCount) references, \(comparedAddressCount) addresses compared")
    }

    /// The addresses the scanner's own register rules reach, instruction by
    /// instruction, are the disassembly's, both ways, over the sample: see
    /// ``builtAddressDisagreements(in:of:)``.
    @Test func registerBuiltAddressesAgreeWithTheScanner() throws {
        let comparison = try Self.builtAddressDisagreements(in: try sampledAppKitFunctions(), of: analyzer)
        #expect(comparison.counterexamples.isEmpty, "\(comparison.counterexamples)")
        // 3,709 instructions, 1,446 with an address on macOS 27.2.
        #expect(comparison.comparedInstructionCount > 2500, "\(comparison.comparedInstructionCount) instructions, \(comparison.addressCount) with an address")
        #expect(comparison.addressCount > 1000, "\(comparison.addressCount) addresses")
    }

    // MARK: - Hand-written paths

    /// Each function puts one register rule to the test, which compiled
    /// code rarely does: it never reads a register one path leaves unknown.
    /// `_first` and `_second` are data, so every address built is the
    /// scanner's to report.
    private static let pathsSource = #"""
    __attribute__((used)) long first[4];
    __attribute__((used)) long second[4];
    extern void consume(void);

    // Two paths build different addresses into x8 and meet: nothing known.
    __attribute__((naked)) void joinOfTwoAddresses(void) {
        __asm__("adrp x8, _first@PAGE\n add x8, x8, _first@PAGEOFF\n cbz x0, 1f\n"
                "adrp x8, _second@PAGE\n add x8, x8, _second@PAGEOFF\n"
                "1: ldr x1, [x8, #8]\n ret\n");
    }
    // Two paths build the same address into x8 and meet: still known.
    __attribute__((naked)) void joinOfOneAddress(void) {
        __asm__("adrp x8, _first@PAGE\n add x8, x8, _first@PAGEOFF\n cbz x0, 1f\n"
                "adrp x8, _first@PAGE\n add x8, x8, _first@PAGEOFF\n"
                "1: ldr x1, [x8, #8]\n ret\n");
    }
    // A loop's head forgets the caller-saved x8, keeps the callee-saved x19.
    __attribute__((naked)) void loopHead(void) {
        __asm__("adrp x8, _first@PAGE\n add x8, x8, _first@PAGEOFF\n"
                "adrp x19, _second@PAGE\n add x19, x19, _second@PAGEOFF\n"
                "1: ldr x1, [x8, #8]\n ldr x2, [x19, #8]\n subs x0, x0, #1\n b.ne 1b\n ret\n");
    }
    // Code after an unconditional branch that no branch targets forgets
    // x8; the branch's own target, reached only by the branch, knows it.
    __attribute__((naked)) void afterATransfer(void) {
        __asm__("adrp x8, _first@PAGE\n add x8, x8, _first@PAGEOFF\n b 1f\n"
                "ldr x1, [x8, #8]\n ret\n"
                "1: ldr x2, [x8, #16]\n ret\n");
    }
    // A call forgets x8 and keeps x19.
    __attribute__((naked)) void acrossACall(void) {
        __asm__("adrp x8, _first@PAGE\n add x8, x8, _first@PAGEOFF\n"
                "adrp x19, _second@PAGE\n add x19, x19, _second@PAGEOFF\n"
                "bl _consume\n ldr x1, [x8, #8]\n ldr x2, [x19, #8]\n ret\n");
    }
    """#

    /// The rules the scanner reads registers by — how two paths meet, what
    /// a loop's head, an unreached instruction and a call forget — agree
    /// with the copy, on functions written to exercise each: both report
    /// the same address at every instruction, or neither does. The loads
    /// pin what each rule leaves known, so that the agreement is not two
    /// sides knowing nothing.
    @Test func handWrittenPathsAgreeWithTheScanner() throws {
        let library = try FixtureCompiler.shared.dynamicLibrary(
            named: "DisassemblyScanAgreementPaths",
            language: .c,
            source: Self.pathsSource,
            arguments: ["-arch", "arm64", "-O", "-Wl,-undefined,dynamic_lookup"]
        )
        let machOFile = try MachOFile(url: library)
        let fixtureAnalyzer = try CrossReferenceAnalyzer(machOFiles: [machOFile])
        let functions = fixtureAnalyzer.functions(inImageAt: 0)
        func function(_ name: String) throws -> CodeFunction {
            try #require(functions.first { $0.name == .symbol(name) }, "no \(name)")
        }
        let comparison = try Self.builtAddressDisagreements(in: try ["_joinOfTwoAddresses", "_joinOfOneAddress", "_loopHead", "_afterATransfer", "_acrossACall"].map(function), of: fixtureAnalyzer)
        #expect(comparison.counterexamples.isEmpty, "\(comparison.counterexamples)")

        /// The address the disassembly gives each load, in order.
        func loadAddresses(of name: String) throws -> [UInt64?] {
            try fixtureAnalyzer.disassembly(of: try function(name)).instructions.filter { $0.mnemonic == "ldr" }.map { $0.operandAddress?.address }
        }
        // A dylib's symbol value is its unslid address.
        let first = UInt64(try #require(machOFile.symbols.first { $0.name == "_first" }).offset)
        let second = UInt64(try #require(machOFile.symbols.first { $0.name == "_second" }).offset)
        #expect(try loadAddresses(of: "_joinOfTwoAddresses") == [nil])
        #expect(try loadAddresses(of: "_joinOfOneAddress") == [first + 8])
        #expect(try loadAddresses(of: "_loopHead") == [nil, second + 8])
        #expect(try loadAddresses(of: "_afterATransfer") == [nil, first + 16])
        #expect(try loadAddresses(of: "_acrossACall") == [nil, second + 8])
    }

    // MARK: - Comparing with the scanner

    /// Compares, instruction by instruction, the addresses the scanner's
    /// own register rules reach with the disassembly's, both ways: at every
    /// `adr` and every `add` — an address built — and every load the
    /// scanner reads, a 64-bit `ldr`, a 32-bit one and the literal ones.
    /// The scanner runs with one recognition session that watches every
    /// address, so it hears of each address the scanner builds or loads
    /// through, where a real session hears only of those it looks for.
    ///
    /// One address the disassembly alone gives is allowed: a load at
    /// displacement 0 the scanner is silent at. The scanner reports a
    /// watched address where an `add` builds it and marks the register, and
    /// says nothing more at a load through it at displacement 0; it says
    /// nothing either where it does not know the register, which the
    /// comparison cannot tell apart. Every other instruction is compared
    /// whole, so a change to how either side meets two paths, or to what it
    /// knows at a loop's head, after an unreached instruction or after a
    /// call, shows wherever code reads the register next.
    private static func builtAddressDisagreements(in functions: [CodeFunction], of analyzer: CrossReferenceAnalyzer) throws -> (counterexamples: [String], comparedInstructionCount: Int, addressCount: Int) {
        let addressRoles: Set<OperandAddress.Role> = [.materialized, .load, .literalLoad]
        let table = analyzer.functionTable(ofImageAt: try #require(functions.first).location.imageIndex)
        let probe = BuiltAddressProbe(table: table)
        var scanner = ReferenceScanner(images: analyzer.imageSet, table: table, sessions: [probe], recording: probe)
        var comparedInstructionCount = 0
        var addressCount = 0
        var counterexamples: [String] = []
        func hexadecimal(_ address: UInt64) -> String { "0x" + String(address, radix: 16) }
        for function in functions {
            let functionIndex = try #require(table.functionIndex(containing: function.location.address))
            try #require(table.starts[functionIndex] == function.location.address)
            probe.addressesByInstruction.removeAll()
            scanner.scanFunction(at: functionIndex)
            for instruction in try analyzer.disassembly(of: function).instructions {
                let word = instruction.word
                let materialization = ARM64InstructionWord.addressMaterialization(word, at: instruction.address)
                let buildsAnAddress = materialization.map { !$0.isPageAddress } ?? (ARM64InstructionWord.addImmediate(word) != nil)
                let isLiteralLoad = ARM64InstructionWord.loadLiteral(word, at: instruction.address) != nil || ARM64InstructionWord.wordLoadLiteral(word, at: instruction.address) != nil
                let loadDisplacement = ARM64InstructionWord.load(word)?.displacement ?? ARM64InstructionWord.wordLoad(word)?.displacement
                let scanned = probe.addressesByInstruction[instruction.address] ?? []
                func record(_ problem: String) {
                    if counterexamples.count < 5 { counterexamples.append("\(describe(function)), \(hexadecimal(instruction.address)) (\(instruction.mnemonic) \(instruction.operandText)): \(problem)") }
                }
                guard buildsAnAddress || isLiteralLoad || loadDisplacement != nil else {
                    if !scanned.isEmpty { record("the scanner reaches \(scanned.map(hexadecimal)) at an instruction that builds and loads nothing") }
                    continue
                }
                comparedInstructionCount += 1
                let tracked = instruction.operandAddress.flatMap { addressRoles.contains($0.role) ? $0.address : nil }
                if tracked != nil { addressCount += 1 }
                if scanned.count <= 1, scanned.first == tracked { continue }
                if scanned.isEmpty, tracked != nil, loadDisplacement == 0 { continue }
                record("the scanner reaches \(scanned.map(hexadecimal)), the disassembly \(tracked.map(hexadecimal) ?? "nothing")")
            }
        }
        return (counterexamples, comparedInstructionCount, addressCount)
    }
}

/// A recognition session that watches every address, so that the scanner
/// reports each address its register rules reach: every address an `adr`
/// or an `add` builds — one outside `__text` as a watched slot's, one in it
/// as an address reference — and every slot a load reads through a built
/// address or by its literal. It records nothing.
private final class BuiltAddressProbe: CodeReferenceRecognitionSession, CodeReferenceRecording {
    let table: ImageFunctionTable
    var addressesByInstruction: [UInt64: [UInt64]] = [:]

    init(table: ImageFunctionTable) {
        self.table = table
    }

    private func note(_ address: UInt64, at site: ScanSite) {
        addressesByInstruction[site.instructionAddress, default: []].append(address)
    }

    var referenceSlotRanges: [Range<UInt64>] { [] }
    var watchedSlotRanges: [Range<UInt64>] { [0 ..< UInt64.max] }
    var looksForAddressReferences: Bool { true }
    func enterFunction(at functionIndex: Int, registers: RegisterFile) {}
    func claimCallTarget(at target: UInt64) -> CallTargetClaim? { nil }
    func role(of target: ResolvedCallTarget) -> CalleeRole? { nil }
    func recordCallStandIn(_ call: ScannedCall, registers: RegisterFile) -> Bool { false }
    func noteCallMade(_ call: ScannedCall, registers: RegisterFile) -> UInt32 { 0 }

    func recordAddressReference(toRuntimeAddress address: UInt, isCode: Bool, at site: ScanSite) -> Bool {
        note(table.unslidAddress(ofRuntime: address), at: site)
        return true
    }

    func recordSlotReference(holding value: UInt, at site: ScanSite) -> Bool { false }

    func noteWatchedSlotLoad(from slot: UInt64, at site: ScanSite) {
        note(slot, at: site)
    }

    func recordCall(to target: ResolvedCallTarget, targetAddress: UInt64, at site: ScanSite, isRuntimeHelperCall: Bool) {}
    func recordIndirectCall(_ evidence: IndirectCallEvidence, at site: ScanSite) {}
    func recordString(_ string: StringLiteralReference, at site: ScanSite) {}
    func recordImportedSymbolReference(named name: String, at site: ScanSite) {}
    func recordFunctionAddressReference(to function: CodeLocation, at site: ScanSite) {}
}
