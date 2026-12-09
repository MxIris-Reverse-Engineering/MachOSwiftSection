import Foundation
import Testing
@testable import SwiftThunkAnalysis

/// An environment that, like `MachOThunkEnvironment`, answers a call target
/// it has no entry for by trying to recognize the function there as a
/// runtime helper copy — so recognition asks the environment about the
/// copy's own call, and may come back to the function it is recognizing.
private final class RecognizingEnvironment: ThunkEvaluationEnvironment {
    var callees: [UInt64: ThunkCallee] = [:]
    var functionsByAddress: [UInt64: [ThunkInstruction]] = [:]
    private let recognition = RuntimeHelperRecognition()
    private(set) var recognitionAttemptCount = 0

    func callee(at address: UInt64) -> ThunkCallee {
        if let callee = callees[address] { return callee }
        guard functionsByAddress[address] != nil else { return .unknown }
        recognitionAttemptCount += 1
        return recognition.callee(ofFunctionAt: address, in: self) ?? .unknown
    }

    func pointer(at address: UInt64) -> UInt64? { nil }
    func slotSymbolName(at address: UInt64) -> String? { nil }
    func instructions(ofFunctionAt address: UInt64) -> [ThunkInstruction]? { functionsByAddress[address] }
}

/// The compiler's per-image copies of
/// `__swift_instantiateConcreteTypeFromMangledName*` read without their
/// symbol: a stripped app calls a nameless function that loads a cache word
/// from `[x0]` and, when it is empty, calls one of the runtime's mangled-name
/// entry points with a null generic environment.
///
/// The four spellings are transcribed from real code. V2 is the copy in the
/// runtime-built probe (`-O`, macOS 15: a frame first, then the cache word,
/// `ccmp` and `b.eq`, then `swift_getTypeByMangledNameInContext2`);
/// AbstractV2 is RuntimeViewer's (the cache word first, the frame on the slow
/// path, `swift_getTypeByMangledNameInContextInMetadataState2` with request
/// `0xff`). V1 and Abstract are the same two shapes with the `tbnz #63` test
/// the version-1 cache layout (a relative offset and a negated length)
/// compiles to, calling the entry points without the `2`.
@Suite
struct RuntimeHelperShapesTests {
    private static let copyAddress: UInt64 = 0x5000
    private static let inContextEntry: UInt64 = 0x9000
    private static let inMetadataStateEntry: UInt64 = 0x9100
    private static let witnessTableLookup: UInt64 = 0x9200
    private static let cacheVariable: UInt64 = 0x40_0D48
    private static let mangledNameReference: UInt64 = 0x30_29E0

    private static func register(_ number: Int) -> ThunkRegister { ThunkRegister(number: number) }

    private static func sequence(_ operations: [ThunkOperation], startingAt startAddress: UInt64 = copyAddress) -> [ThunkInstruction] {
        operations.enumerated().map { index, operation in
            ThunkInstruction(address: startAddress + UInt64(index * 4), operation: operation, mnemonic: "test")
        }
    }

    private static func address(ofIndex index: Int) -> UInt64 { copyAddress + UInt64(index * 4) }

    /// One spelling of the helper: its instructions, given the call it
    /// makes and the two operations that null the generic environment.
    enum Spelling: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case version1
        case abstract
        case version2
        case abstractVersion2

        var testDescription: String { rawValue }

        var entryPoint: ThunkCallee.TypeByMangledNameEntryPoint {
            switch self {
            case .version1, .version2: .inContext
            case .abstract, .abstractVersion2: .inMetadataState
            }
        }

        var entryAddress: UInt64 {
            switch entryPoint {
            case .inContext: RuntimeHelperShapesTests.inContextEntry
            case .inMetadataState: RuntimeHelperShapesTests.inMetadataStateEntry
            }
        }

        func operations(
            genericEnvironment: [ThunkOperation]? = nil,
            call: ThunkOperation? = nil
        ) -> [ThunkOperation] {
            let call = call ?? .call(target: entryAddress)
            let nullEnvironment = genericEnvironment ?? entryPoint.genericEnvironmentRegisters.map { .moveImmediate(destination: $0, value: 0) }
            switch self {
            case .version2:
                // The probe's copy, frame first.
                return [
                    .storePairToMemory(first: register(20), second: register(19), base: .stackPointer, displacement: -0x20, adjustsBase: true),
                    .storePairToMemory(first: register(29), second: register(30), base: .stackPointer, displacement: 0x10, adjustsBase: false),
                    .addImmediate(destination: register(29), source: .stackPointer, addend: 0x10),
                    .moveRegister(destination: register(19), source: register(0)),
                    .loadFromMemory(destination: register(0), base: register(0), displacement: 0),
                    .unmodelled(writtenRegisters: [register(8)]), // and x8, x0, #0x1
                    .compareImmediate(register: register(0), value: 0),
                    .unmodelled(writtenRegisters: []), // ccmp x8, #0x0, #0x0, ne
                    .conditionalBranchNotModelled(target: address(ofIndex: 17)), // b.eq epilogue
                    .loadFromMemory(destination: register(9), base: register(1), displacement: 0),
                    .unmodelled(writtenRegisters: [register(8)]), // asr x8, x9, #32
                    .unmodelled(writtenRegisters: [register(0)]), // add x0, x1, w9, sxtw
                    .moveRegister(destination: register(1), source: register(8)),
                ] + nullEnvironment + [
                    call,
                    .storeToMemory(source: register(0), base: register(19), displacement: 0),
                    .loadPairFromMemory(first: register(29), second: register(30), base: .stackPointer, displacement: 0x10, adjustsBase: false),
                    .loadPairFromMemory(first: register(20), second: register(19), base: .stackPointer, displacement: 0x20, adjustsBase: true),
                    .returnFromFunction,
                ]
            case .abstractVersion2:
                // RuntimeViewer's copy: the cached word first, the frame only
                // on the slow path.
                return [
                    .loadFromMemory(destination: register(8), base: register(0), displacement: 0),
                    .branchIfZero(register: register(8), target: address(ofIndex: 4)),
                    .unmodelled(writtenRegisters: [register(0)]), // and x0, x8, #0xfffffffffffffffe
                    .returnFromFunction,
                    .storePairToMemory(first: register(20), second: register(19), base: .stackPointer, displacement: -0x20, adjustsBase: true),
                    .storePairToMemory(first: register(29), second: register(30), base: .stackPointer, displacement: 0x10, adjustsBase: false),
                    .addImmediate(destination: register(29), source: .stackPointer, addend: 0x10),
                    .moveRegister(destination: register(19), source: register(0)),
                    .loadFromMemory(destination: register(8), base: register(1), displacement: 0),
                    .unmodelled(writtenRegisters: [register(2)]), // asr x2, x8, #32
                    .unmodelled(writtenRegisters: [register(1)]), // add x1, x1, w8, sxtw
                    .moveImmediate(destination: register(0), value: 0xFF),
                ] + nullEnvironment + [
                    call,
                    .unmodelled(writtenRegisters: [register(8)]), // orr x8, x0, #0x1
                    .storeToMemory(source: register(8), base: register(19), displacement: 0),
                    .loadPairFromMemory(first: register(29), second: register(30), base: .stackPointer, displacement: 0x10, adjustsBase: false),
                    .loadPairFromMemory(first: register(20), second: register(19), base: .stackPointer, displacement: 0x20, adjustsBase: true),
                    .unmodelled(writtenRegisters: [register(0)]), // and x0, x8, #0xfffffffffffffffe
                    .returnFromFunction,
                ]
            case .version1, .abstract:
                // The version-1 cache holds the name's relative offset and
                // its negated length until it is filled: negative means empty.
                let request: [ThunkOperation] = self == .abstract ? [.moveImmediate(destination: register(0), value: 0xFF)] : []
                return [
                    .loadFromMemory(destination: register(8), base: register(0), displacement: 0),
                    .conditionalBranchNotModelled(target: address(ofIndex: 4)), // tbnz x8, #63, slow path
                    .moveRegister(destination: register(0), source: register(8)),
                    .returnFromFunction,
                    .storePairToMemory(first: register(20), second: register(19), base: .stackPointer, displacement: -0x20, adjustsBase: true),
                    .storePairToMemory(first: register(29), second: register(30), base: .stackPointer, displacement: 0x10, adjustsBase: false),
                    .addImmediate(destination: register(29), source: .stackPointer, addend: 0x10),
                    .moveRegister(destination: register(19), source: register(0)),
                    .unmodelled(writtenRegisters: [register(9)]), // add x9, x0, w8, sxtw
                    .unmodelled(writtenRegisters: [register(8)]), // asr x8, x8, #32
                    .unmodelled(writtenRegisters: [register(8)]), // neg x8, x8
                ] + request + (self == .abstract ? [
                    .moveRegister(destination: register(1), source: register(9)),
                    .moveRegister(destination: register(2), source: register(8)),
                ] : [
                    .moveRegister(destination: register(0), source: register(9)),
                    .moveRegister(destination: register(1), source: register(8)),
                ]) + nullEnvironment + [
                    call,
                    .storeToMemory(source: register(0), base: register(19), displacement: 0),
                    .loadPairFromMemory(first: register(29), second: register(30), base: .stackPointer, displacement: 0x10, adjustsBase: false),
                    .loadPairFromMemory(first: register(20), second: register(19), base: .stackPointer, displacement: 0x20, adjustsBase: true),
                    .returnFromFunction,
                ]
            }
        }

        private func register(_ number: Int) -> ThunkRegister { ThunkRegister(number: number) }
        private func address(ofIndex index: Int) -> UInt64 { RuntimeHelperShapesTests.address(ofIndex: index) }
    }

    private func environment(copy operations: [ThunkOperation]) -> RecognizingEnvironment {
        let environment = RecognizingEnvironment()
        environment.callees = [
            Self.inContextEntry: .typeByMangledNameInContext(.inContext),
            Self.inMetadataStateEntry: .typeByMangledNameInContext(.inMetadataState),
            Self.witnessTableLookup: .witnessTableLookup,
        ]
        environment.functionsByAddress[Self.copyAddress] = Self.sequence(operations)
        return environment
    }

    private func isRecognized(_ operations: [ThunkOperation]) -> Bool {
        RuntimeHelperShapes.isMangledNameInstantiationCopy(Self.sequence(operations), environment: environment(copy: operations))
    }

    /// The thunk that calls the copy: the cache and the name reference in
    /// `x0` / `x1`, then a tail call.
    private var thunkCallingTheCopy: [ThunkInstruction] {
        Self.sequence([
            .materializePageAddress(destination: Self.register(0), pageBaseAddress: Self.cacheVariable & ~0xFFF),
            .addImmediate(destination: Self.register(0), source: Self.register(0), addend: Int64(Self.cacheVariable & 0xFFF)),
            .materializePageAddress(destination: Self.register(1), pageBaseAddress: Self.mangledNameReference & ~0xFFF),
            .addImmediate(destination: Self.register(1), source: Self.register(1), addend: Int64(Self.mangledNameReference & 0xFFF)),
            .branch(target: Self.copyAddress),
        ], startingAt: 0x1000)
    }

    // MARK: - Recognized

    /// The probe's stripped V2 copy is recognized, and a thunk that calls it
    /// then reads as the type its mangled name spells, through the
    /// existing mangled-name path: the cache and the reference it passed.
    @Test func strippedV2CopyIsRecognized() {
        let operations = Spelling.version2.operations()
        #expect(isRecognized(operations))

        let environment = environment(copy: operations)
        #expect(environment.callee(at: Self.copyAddress) == .mangledNameInstantiation)
        var evaluator = ThunkTypeEvaluator(environment: environment, instructions: thunkCallingTheCopy)
        let outcome = evaluator.run(policy: .assumeConditionFalse)
        #expect(outcome.result == .instantiatedFromMangledName(argumentAddresses: [Self.cacheVariable, Self.mangledNameReference]))
    }

    @Test(arguments: Spelling.allCases)
    func strippedCopiesOfAllFourSpellingsAreRecognized(spelling: Spelling) {
        #expect(isRecognized(spelling.operations()), "\(spelling)")
        #expect(environment(copy: spelling.operations()).callee(at: Self.copyAddress) == .mangledNameInstantiation, "\(spelling)")
    }

    // MARK: - Not recognized

    /// A generic environment or generic arguments handed over: the name is
    /// resolved against something the copy's caller chose, and is not the
    /// concrete type the helper instantiates.
    @Test(arguments: Spelling.allCases)
    func copyPassingAGenericEnvironmentIsNotRecognized(spelling: Spelling) {
        let registers = spelling.entryPoint.genericEnvironmentRegisters
        // The environment in a register the copy does not set to zero.
        let fromArgument: [ThunkOperation] = [
            .moveRegister(destination: registers[0], source: Self.register(19)),
            .moveImmediate(destination: registers[1], value: 0),
        ]
        #expect(!isRecognized(spelling.operations(genericEnvironment: fromArgument)), "\(spelling): environment from a register")
        // Generic arguments at an address.
        let atAnAddress: [ThunkOperation] = [
            .moveImmediate(destination: registers[0], value: 0),
            .materializePageAddress(destination: registers[1], pageBaseAddress: 0x40_0000),
        ]
        #expect(!isRecognized(spelling.operations(genericEnvironment: atAnAddress)), "\(spelling): arguments at an address")
        // Not written at all: whatever the caller left there.
        let unwritten: [ThunkOperation] = [.moveImmediate(destination: registers[0], value: 0)]
        #expect(!isRecognized(spelling.operations(genericEnvironment: unwritten)), "\(spelling): arguments not written")
    }

    /// The one call must reach a mangled-name entry point: the same shape
    /// calling an unknown function, another runtime entry, or the entry
    /// point the other spelling's registers belong to is not the helper.
    @Test(arguments: Spelling.allCases)
    func copyCallingAnythingElseIsNotRecognized(spelling: Spelling) {
        #expect(!isRecognized(spelling.operations(call: .call(target: 0x9F00))), "\(spelling): an unknown callee")
        #expect(!isRecognized(spelling.operations(call: .call(target: Self.witnessTableLookup))), "\(spelling): another runtime entry")
        #expect(!isRecognized(spelling.operations(call: .indirectCall(register: Self.register(16)))), "\(spelling): a call through a register")
        let otherEntry = spelling.entryPoint == .inContext ? Self.inMetadataStateEntry : Self.inContextEntry
        #expect(!isRecognized(spelling.operations(call: .call(target: otherEntry))), "\(spelling): the other entry point")

        // A second call besides the entry point.
        var twoCalls = spelling.operations()
        let callIndex = twoCalls.firstIndex(of: .call(target: spelling.entryAddress))!
        twoCalls.insert(.call(target: Self.witnessTableLookup), at: callIndex + 1)
        #expect(!isRecognized(twoCalls), "\(spelling): a second call")
    }

    /// The cache word must be the first thing read, from `[x0]` as the copy
    /// was entered: loaded from another register or offset, or after `x0`
    /// was overwritten, it is some other function.
    @Test func copyNotLoadingTheCacheWordFirstIsNotRecognized() {
        var fromAnotherRegister = Spelling.abstractVersion2.operations()
        fromAnotherRegister[0] = .loadFromMemory(destination: Self.register(8), base: Self.register(1), displacement: 0)
        #expect(!isRecognized(fromAnotherRegister))

        var atAnOffset = Spelling.abstractVersion2.operations()
        atAnOffset[0] = .loadFromMemory(destination: Self.register(8), base: Self.register(0), displacement: 8)
        #expect(!isRecognized(atAnOffset))

        var afterOverwritingTheArgument = Spelling.version2.operations()
        afterOverwritingTheArgument[3] = .moveRegister(destination: Self.register(0), source: Self.register(19))
        #expect(!isRecognized(afterOverwritingTheArgument))
    }

    // MARK: - Recursion

    /// Recognizing a function asks the environment what its call reaches,
    /// and the environment answers an unnamed address by recognizing the
    /// function there. A copy-shaped function whose call comes back to
    /// itself must not be recognized again while it is being recognized:
    /// the inner question answers `.unknown`, so the outer one is not the
    /// helper, and it ends.
    @Test func recognitionDoesNotRecurseIntoItself() {
        let operations = Spelling.version2.operations(call: .call(target: Self.copyAddress))
        let environment = environment(copy: operations)
        #expect(environment.callee(at: Self.copyAddress) == .unknown)
        #expect(environment.recognitionAttemptCount == 2, "attempts: \(environment.recognitionAttemptCount)")
    }
}
