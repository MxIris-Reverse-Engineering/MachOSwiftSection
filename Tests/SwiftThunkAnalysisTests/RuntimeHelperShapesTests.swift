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
    var pointers: [UInt64: UInt64] = [:]
    var slotSymbolNames: [UInt64: String] = [:]
    var cStrings: [UInt64: String] = [:]
    var importedFunctionNames: [UInt64: String] = [:]
    private let recognition = RuntimeHelperRecognition()
    private(set) var recognitionAttemptCount = 0

    func callee(at address: UInt64) -> ThunkCallee {
        if let callee = callees[address] { return callee }
        guard functionsByAddress[address] != nil else { return .unknown }
        recognitionAttemptCount += 1
        return recognition.callee(ofFunctionAt: address, in: self) ?? .unknown
    }

    func pointer(at address: UInt64) -> UInt64? { pointers[address] }
    func slotSymbolName(at address: UInt64) -> String? { slotSymbolNames[address] }
    func instructions(ofFunctionAt address: UInt64) -> [ThunkInstruction]? { functionsByAddress[address] }
    func cString(at address: UInt64) -> String? { cStrings[address] }
    func importedFunctionName(calledAt address: UInt64) -> String? { importedFunctionNames[address] }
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

    // MARK: - The cache address copied first

    /// Context 1.0.10's stripped Abstract copy (`0x10049faec`): the version-1
    /// cache layout, entered by copying the cache address into `x8` before
    /// anything else — `mov x8, x0` — which the slow path computes the name's
    /// address from (`add x1, x8, w0, sxtw`) and keeps in `x19` across the
    /// call. Context loads the cache word from `[x0]` after the copy;
    /// `cacheWordBase` lets the same copy load it through the copy, `[x8]`.
    private static func contextCopyOperations(cacheWordBase: ThunkRegister, prologue: [ThunkOperation]? = nil) -> [ThunkOperation] {
        let prologue = prologue ?? [.moveRegister(destination: register(8), source: register(0))]
        let slowPathIndex = prologue.count + 3
        return prologue + [
            .loadFromMemory(destination: register(0), base: cacheWordBase, displacement: 0),
            .conditionalBranchNotModelled(target: address(ofIndex: slowPathIndex)), // tbnz x0, #63, slow path
            .returnFromFunction,
            .storePairToMemory(first: register(20), second: register(19), base: .stackPointer, displacement: -0x20, adjustsBase: true),
            .storePairToMemory(first: register(29), second: register(30), base: .stackPointer, displacement: 0x10, adjustsBase: false),
            .addImmediate(destination: register(29), source: .stackPointer, addend: 0x10),
            .unmodelled(writtenRegisters: [register(2)]), // neg x2, x0, asr #32
            .unmodelled(writtenRegisters: [register(1)]), // add x1, x8, w0, sxtw
            .moveRegister(destination: register(19), source: register(8)),
            .moveImmediate(destination: register(0), value: 0xFF),
            .moveImmediate(destination: register(3), value: 0),
            .moveImmediate(destination: register(4), value: 0),
            .call(target: inMetadataStateEntry),
            .storeToMemory(source: register(0), base: register(19), displacement: 0),
            .loadPairFromMemory(first: register(29), second: register(30), base: .stackPointer, displacement: 0x10, adjustsBase: false),
            .loadPairFromMemory(first: register(20), second: register(19), base: .stackPointer, displacement: 0x20, adjustsBase: true),
            .returnFromFunction,
        ]
    }

    /// A copy that first copies the cache address into another register is
    /// the helper: the copy holds the address the caller passed, so the
    /// cache word read through it, or through `x0` beside it, is the one the
    /// caller's cache holds.
    @Test(arguments: [0, 8])
    func strippedCopyAliasingTheCacheArgumentIsRecognized(cacheWordBaseNumber: Int) {
        let operations = Self.contextCopyOperations(cacheWordBase: Self.register(cacheWordBaseNumber))
        #expect(isRecognized(operations))
        #expect(environment(copy: operations).callee(at: Self.copyAddress) == .mangledNameInstantiation)
    }

    /// A copy of the cache address counts only while it still holds it: a
    /// copy overwritten before the load, or `x0` overwritten before it was
    /// copied, leaves a register holding something else, and a load through
    /// it reads some other word.
    @Test func aliasOverwrittenBeforeTheLoadIsNotRecognized() {
        // The copy in a callee-saved register, which a frame set up may
        // otherwise write, overwritten from another argument.
        let calleeSavedCopyOverwritten = Self.contextCopyOperations(cacheWordBase: Self.register(19), prologue: [
            .moveRegister(destination: Self.register(19), source: Self.register(0)),
            .moveRegister(destination: Self.register(19), source: Self.register(1)),
        ])
        #expect(!isRecognized(calleeSavedCopyOverwritten))

        // The copy in `x8`, overwritten by an instruction the frame set up
        // does not include.
        let scratchCopyOverwritten = Self.contextCopyOperations(cacheWordBase: Self.register(8), prologue: [
            .moveRegister(destination: Self.register(8), source: Self.register(0)),
            .unmodelled(writtenRegisters: [Self.register(8)]),
        ])
        #expect(!isRecognized(scratchCopyOverwritten))

        // `x0` overwritten, then copied: the copy holds the other argument.
        let argumentOverwrittenFirst = Self.contextCopyOperations(cacheWordBase: Self.register(8), prologue: [
            .moveRegister(destination: Self.register(0), source: Self.register(1)),
            .moveRegister(destination: Self.register(8), source: Self.register(0)),
        ])
        #expect(!isRecognized(argumentOverwrittenFirst))

        // `x0` copied into a callee-saved register, then signed in place:
        // the copy still holds the address, but `x0` no longer does.
        let argumentSignedAfterTheCopy = Self.contextCopyOperations(cacheWordBase: Self.register(0), prologue: [
            .moveRegister(destination: Self.register(19), source: Self.register(0)),
            .signOrAuthenticatePointer(register: Self.register(0)),
        ])
        #expect(!isRecognized(argumentSignedAfterTheCopy))
    }

    // MARK: - Decoded from machine code

    /// Ducky's stripped version-1 copy, decoded from its machine code with
    /// the next function in the window — as the environment decodes a
    /// callee — is the one-call helper: its slow path ends in a `b` back to
    /// the epilogue, which ends the function before the next one's call.
    @Test func versionOneCopyDecodedFromItsMachineCodeIsRecognized() throws {
        let copyAddress = StrippedVersionOneCopyMachineCode.copyAddress
        let instructions = try CapstoneThunkDecoder.decodeFunction(
            machineCode: StrippedVersionOneCopyMachineCode.machineCode,
            startAddress: copyAddress,
            maximumInstructionCount: CapstoneThunkDecoder.constructionMaximumInstructionCount
        )
        let environment = RecognizingEnvironment()
        environment.callees = [
            StrippedVersionOneCopyMachineCode.typeByMangledNameStub: .typeByMangledNameInContext(.inMetadataState),
            StrippedVersionOneCopyMachineCode.witnessTableStub: .witnessTableLookup,
        ]
        environment.functionsByAddress[copyAddress] = instructions
        #expect(RuntimeHelperShapes.isMangledNameInstantiationCopy(instructions, environment: environment))
        #expect(environment.callee(at: copyAddress) == .mangledNameInstantiation)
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

/// The back-deployment shim `libswiftCompatibilityConcurrency.a` links into
/// an app for `swift_getFunctionTypeMetadataGlobalActor`, read without a
/// symbol: it hands its six arguments on, unchanged, to the function a slot
/// holds — the slot a `dispatch_once` block fills with what `dlsym` answers
/// for `swift_getFunctionTypeMetadataGlobalActor`, or else for
/// `…Standalone`.
///
/// Transcribed from Pasteboard Viewer 2.12.0 (`0x1001bc80c`) and Arc
/// 1.166.0 (`0x103582790`), which carry the same code: the inlined
/// `dispatch_once` fast path first (`ldr x8, [token]; cmn x8, #1; b.ne`),
/// then `ldr x6, [slot]; br x6`; the slow path saves `x0`–`x5` in
/// callee-saved registers, calls the outlined `dispatch_once(&token, ^{…})`,
/// restores them and branches back to the jump. The block's invoke
/// function calls `dlsym(RTLD_DEFAULT, …)` and stores the answer in the
/// slot, twice. The proposal described the slow path alone — the saves,
/// the call, the restores and a branch to the jump — and that writing is
/// recognized too.
@Suite
struct GlobalActorFunctionTypeShimTests {
    private static let shimAddress: UInt64 = 0x6000
    private static let onceFunction: UInt64 = 0x6100
    private static let initializer: UInt64 = 0x6200
    private static let dispatchOnceStub: UInt64 = 0x9300
    private static let dlsymStub: UInt64 = 0x9400
    private static let dataPage: UInt64 = 0x40_1000
    private static let slot: UInt64 = 0x40_1E98
    private static let token: UInt64 = 0x40_1EA0
    private static let otherSlot: UInt64 = 0x40_1EB0
    private static let blockLiteral: UInt64 = 0x40_2E18
    private static let namePage: UInt64 = 0x30_A000
    private static let entryPointNameAddress: UInt64 = 0x30_A184
    private static let standaloneNameAddress: UInt64 = 0x30_A1AD

    private static func register(_ number: Int) -> ThunkRegister { ThunkRegister(number: number) }

    private static func sequence(_ operations: [ThunkOperation], startingAt startAddress: UInt64) -> [ThunkInstruction] {
        operations.enumerated().map { index, operation in
            ThunkInstruction(address: startAddress + UInt64(index * 4), operation: operation, mnemonic: "test")
        }
    }

    private static func address(ofIndex index: Int) -> UInt64 { shimAddress + UInt64(index * 4) }

    /// How the shim is laid out.
    enum Writing: String, CaseIterable, Sendable, CustomTestStringConvertible {
        /// The two apps': the inlined `dispatch_once` fast path first.
        case inlinedOnceFastPath
        /// The proposal's: the slow path alone, ending in a branch to the
        /// jump through the slot.
        case slowPathOnly

        var testDescription: String { rawValue }
    }

    /// The `ldr x6, [slot]; br x6` the shim leaves through.
    private static func jumpThroughSlot(_ slot: UInt64) -> [ThunkOperation] {
        [
            .materializePageAddress(destination: register(8), pageBaseAddress: slot & ~0xFFF),
            .loadFromMemory(destination: register(6), base: register(8), displacement: Int64(slot & 0xFFF)),
            .indirectBranch(register: register(6)),
        ]
    }

    /// Saves `x0`–`x5`, makes the once call, restores them — `restores`
    /// replaces the six restoring moves — and branches to `jumpIndex`.
    private static func slowPath(onceCall: [ThunkOperation], restores: [ThunkOperation]?, jumpIndex: Int) -> [ThunkOperation] {
        let saves: [ThunkOperation] = [
            .storePairToMemory(first: register(24), second: register(23), base: .stackPointer, displacement: -0x40, adjustsBase: true),
            .storePairToMemory(first: register(22), second: register(21), base: .stackPointer, displacement: 0x10, adjustsBase: false),
            .storePairToMemory(first: register(20), second: register(19), base: .stackPointer, displacement: 0x20, adjustsBase: false),
            .storePairToMemory(first: register(29), second: register(30), base: .stackPointer, displacement: 0x30, adjustsBase: false),
            .addImmediate(destination: register(29), source: .stackPointer, addend: 0x30),
            .moveRegister(destination: register(19), source: register(5)),
            .moveRegister(destination: register(22), source: register(4)),
            .moveRegister(destination: register(20), source: register(3)),
            .moveRegister(destination: register(23), source: register(2)),
            .moveRegister(destination: register(21), source: register(1)),
            .moveRegister(destination: register(24), source: register(0)),
        ]
        let restoringMoves: [ThunkOperation] = restores ?? [
            .moveRegister(destination: register(0), source: register(24)),
            .moveRegister(destination: register(1), source: register(21)),
            .moveRegister(destination: register(2), source: register(23)),
            .moveRegister(destination: register(3), source: register(20)),
            .moveRegister(destination: register(4), source: register(22)),
            .moveRegister(destination: register(5), source: register(19)),
        ]
        return saves + onceCall + restoringMoves + [
            .loadPairFromMemory(first: register(29), second: register(30), base: .stackPointer, displacement: 0x30, adjustsBase: false),
            .loadPairFromMemory(first: register(20), second: register(19), base: .stackPointer, displacement: 0x20, adjustsBase: false),
            .loadPairFromMemory(first: register(22), second: register(21), base: .stackPointer, displacement: 0x10, adjustsBase: false),
            .loadPairFromMemory(first: register(24), second: register(23), base: .stackPointer, displacement: 0x40, adjustsBase: true),
            .branch(target: address(ofIndex: jumpIndex)),
        ]
    }

    private static func shim(
        writing: Writing,
        jumpSlot: UInt64 = slot,
        onceCall: [ThunkOperation] = [.call(target: onceFunction)],
        restores: [ThunkOperation]? = nil
    ) -> [ThunkInstruction] {
        let operations: [ThunkOperation]
        switch writing {
        case .inlinedOnceFastPath:
            let fastPath: [ThunkOperation] = [
                .materializePageAddress(destination: register(8), pageBaseAddress: token & ~0xFFF),
                .loadFromMemory(destination: register(8), base: register(8), displacement: Int64(token & 0xFFF)),
                .unmodelled(writtenRegisters: []), // cmn x8, #1
                .conditionalBranchNotModelled(target: address(ofIndex: 7)), // b.ne <slow path>
            ]
            operations = fastPath + jumpThroughSlot(jumpSlot) + slowPath(onceCall: onceCall, restores: restores, jumpIndex: fastPath.count)
        case .slowPathOnly:
            // The saves first; the branch lands on the jump right after.
            let slowPathCount = slowPath(onceCall: onceCall, restores: restores, jumpIndex: 0).count
            operations = slowPath(onceCall: onceCall, restores: restores, jumpIndex: slowPathCount) + jumpThroughSlot(jumpSlot)
        }
        return sequence(operations, startingAt: shimAddress)
    }

    /// `dispatch_once(&token, ^{…})` called from the shim itself rather than
    /// through an outlined function.
    private static let directOnceCall: [ThunkOperation] = [
        .materializePageAddress(destination: register(0), pageBaseAddress: token & ~0xFFF),
        .addImmediate(destination: register(0), source: register(0), addend: Int64(token & 0xFFF)),
        .materializePageAddress(destination: register(1), pageBaseAddress: blockLiteral & ~0xFFF),
        .addImmediate(destination: register(1), source: register(1), addend: Int64(blockLiteral & 0xFFF)),
        .call(target: dispatchOnceStub),
    ]

    /// The outlined `dispatch_once(&token, ^{…})`: the token and the block
    /// literal, then a tail call.
    private static func onceFunctionInstructions(tailCall target: UInt64 = dispatchOnceStub) -> [ThunkInstruction] {
        sequence([
            .materializePageAddress(destination: register(0), pageBaseAddress: token & ~0xFFF),
            .addImmediate(destination: register(0), source: register(0), addend: Int64(token & 0xFFF)),
            .materializePageAddress(destination: register(1), pageBaseAddress: blockLiteral & ~0xFFF),
            .addImmediate(destination: register(1), source: register(1), addend: Int64(blockLiteral & 0xFFF)),
            .branch(target: target),
        ], startingAt: onceFunction)
    }

    /// The block's invoke function: `dlsym` for the entry point, stored in
    /// `storedSlot`; when that answered null, `dlsym` for the standalone
    /// one, stored there too. `afterFirstStore` goes right after the first
    /// store.
    private static func initializerInstructions(
        storedSlot: UInt64 = slot,
        secondName: UInt64 = standaloneNameAddress,
        afterFirstStore: [ThunkOperation] = []
    ) -> [ThunkInstruction] {
        let epilogue = initializer + UInt64((15 + afterFirstStore.count) * 4)
        return sequence([
            .storePairToMemory(first: register(20), second: register(19), base: .stackPointer, displacement: -0x20, adjustsBase: true),
            .storePairToMemory(first: register(29), second: register(30), base: .stackPointer, displacement: 0x10, adjustsBase: false),
            .addImmediate(destination: register(29), source: .stackPointer, addend: 0x10),
            .materializePageAddress(destination: register(1), pageBaseAddress: namePage),
            .addImmediate(destination: register(1), source: register(1), addend: Int64(entryPointNameAddress - namePage)),
            .moveImmediate(destination: register(0), value: -2),
            .call(target: dlsymStub),
            .materializePageAddress(destination: register(19), pageBaseAddress: storedSlot & ~0xFFF),
            .storeToMemory(source: register(0), base: register(19), displacement: Int64(storedSlot & 0xFFF)),
        ] + afterFirstStore + [
            .branchIfNotZero(register: register(0), target: epilogue),
            .materializePageAddress(destination: register(1), pageBaseAddress: namePage),
            .addImmediate(destination: register(1), source: register(1), addend: Int64(secondName - namePage)),
            .moveImmediate(destination: register(0), value: -2),
            .call(target: dlsymStub),
            .storeToMemory(source: register(0), base: register(19), displacement: Int64(storedSlot & 0xFFF)),
            // epilogue
            .loadPairFromMemory(first: register(29), second: register(30), base: .stackPointer, displacement: 0x10, adjustsBase: false),
            .loadPairFromMemory(first: register(20), second: register(19), base: .stackPointer, displacement: 0x20, adjustsBase: true),
            .returnFromFunction,
        ], startingAt: initializer)
    }

    /// Writes the block's invoke function could make beside filling the
    /// slot, none of which the shim's library makes: what the slot holds
    /// is then not just `dlsym`'s answer, or the answer went elsewhere too.
    private static let initializerWritesBesideTheSlot: [(String, [ThunkOperation])] = [
        ("a store through a register nobody knows", [
            .storeToMemory(source: register(20), base: register(9), displacement: 0),
        ]),
        ("a pair stored through a register nobody knows", [
            .storePairToMemory(first: register(20), second: register(21), base: register(9), displacement: 0, adjustsBase: false),
        ]),
        ("the answer stored at another address too", [
            .materializePageAddress(destination: register(10), pageBaseAddress: otherSlot & ~0xFFF),
            .storeToMemory(source: register(0), base: register(10), displacement: Int64(otherSlot & 0xFFF)),
        ]),
        ("the answer stored as half of a pair", [
            .materializePageAddress(destination: register(10), pageBaseAddress: otherSlot & ~0xFFF),
            .storePairToMemory(first: register(0), second: register(20), base: register(10), displacement: Int64(otherSlot & 0xFFF), adjustsBase: false),
        ]),
        ("the answer stored on the stack", [
            .storeToMemory(source: register(0), base: .stackPointer, displacement: 8),
        ]),
        ("SIMD registers stored through a register nobody knows", [
            .storeSIMDRegistersToMemory(sources: [.simd(0)], base: register(9), displacement: 0, wordsPerRegister: 2),
        ]),
    ]

    /// The image around the shim: the once function, the block literal
    /// whose invoke pointer is the initializer, the two names, and the two
    /// imports.
    private static func environment(shim: [ThunkInstruction]) -> RecognizingEnvironment {
        let environment = RecognizingEnvironment()
        environment.functionsByAddress[shimAddress] = shim
        environment.functionsByAddress[onceFunction] = onceFunctionInstructions()
        environment.functionsByAddress[initializer] = initializerInstructions()
        environment.slotSymbolNames[blockLiteral] = "__NSConcreteGlobalBlock"
        environment.pointers[blockLiteral + 16] = initializer
        environment.cStrings[entryPointNameAddress] = "swift_getFunctionTypeMetadataGlobalActor"
        environment.cStrings[standaloneNameAddress] = "swift_getFunctionTypeMetadataGlobalActorStandalone"
        environment.importedFunctionNames[dispatchOnceStub] = "_dispatch_once"
        environment.importedFunctionNames[dlsymStub] = "_dlsym"
        return environment
    }

    private static func isRecognized(_ environment: RecognizingEnvironment) -> Bool {
        guard let shim = environment.functionsByAddress[shimAddress] else { return false }
        return RuntimeHelperShapes.isGlobalActorFunctionTypeShim(shim, environment: environment)
    }

    /// The shim is recognized, in both writings, and an environment that
    /// recognizes helpers answers it as the global actor entry point —
    /// which a thunk then calls with its six arguments as they are.
    @Test(arguments: Writing.allCases)
    func globalActorShimIsRecognizedByItsDlsymName(writing: Writing) {
        let environment = Self.environment(shim: Self.shim(writing: writing))
        #expect(Self.isRecognized(environment))
        #expect(environment.callee(at: Self.shimAddress) == .functionTypeMetadata(.globalActor))

        // `dispatch_once` called directly, with the block in `x1`, is the
        // same shim.
        #expect(Self.isRecognized(Self.environment(shim: Self.shim(writing: writing, onceCall: Self.directOnceCall))), "dispatch_once called directly")
    }

    /// The names are what make it the global actor entry point: `dlsym`
    /// asked for any other function — the general entry point, or another
    /// name for the second lookup only — is some other shim, whose
    /// arguments mean something else.
    @Test(arguments: Writing.allCases)
    func shimWithAnotherNameIsNotRecognized(writing: Writing) {
        let otherName = Self.environment(shim: Self.shim(writing: writing))
        otherName.cStrings[Self.entryPointNameAddress] = "swift_getFunctionTypeMetadata"
        otherName.cStrings[Self.standaloneNameAddress] = "swift_getFunctionTypeMetadata"
        #expect(!Self.isRecognized(otherName), "the general entry point")
        #expect(otherName.callee(at: Self.shimAddress) == .unknown)

        let otherSecondName = Self.environment(shim: Self.shim(writing: writing))
        otherSecondName.cStrings[Self.standaloneNameAddress] = "swift_getExtendedFunctionTypeMetadata"
        #expect(!Self.isRecognized(otherSecondName), "another name for the second lookup")

        let unreadableName = Self.environment(shim: Self.shim(writing: writing))
        unreadableName.cStrings[Self.entryPointNameAddress] = nil
        #expect(!Self.isRecognized(unreadableName), "a name that cannot be read")

        let otherImport = Self.environment(shim: Self.shim(writing: writing))
        otherImport.importedFunctionNames[Self.dlsymStub] = "_dlopen"
        #expect(!Self.isRecognized(otherImport), "a function other than dlsym")
    }

    /// Every link of the chain is checked: the slot the shim jumps through
    /// must be the one the block fills, the arguments must reach the jump
    /// unchanged, the once call must be `dispatch_once` with a global block
    /// whose invoke function is the initializer.
    @Test(arguments: Writing.allCases)
    func shimBreakingAnyLinkIsNotRecognized(writing: Writing) {
        #expect(!Self.isRecognized(Self.environment(shim: Self.shim(writing: writing, jumpSlot: Self.otherSlot))), "a jump through another slot")

        var clobbering: [ThunkOperation] = [
            .moveRegister(destination: Self.register(0), source: Self.register(24)),
            .moveRegister(destination: Self.register(1), source: Self.register(21)),
            .moveRegister(destination: Self.register(2), source: Self.register(23)),
            .moveImmediate(destination: Self.register(3), value: 0),
            .moveRegister(destination: Self.register(4), source: Self.register(22)),
            .moveRegister(destination: Self.register(5), source: Self.register(19)),
        ]
        #expect(!Self.isRecognized(Self.environment(shim: Self.shim(writing: writing, restores: clobbering))), "an argument overwritten")
        clobbering[3] = .moveRegister(destination: Self.register(3), source: Self.register(22))
        #expect(!Self.isRecognized(Self.environment(shim: Self.shim(writing: writing, restores: clobbering))), "two arguments swapped")

        let storingElsewhere = Self.environment(shim: Self.shim(writing: writing))
        storingElsewhere.functionsByAddress[Self.initializer] = Self.initializerInstructions(storedSlot: Self.otherSlot)
        #expect(!Self.isRecognized(storingElsewhere), "the block fills another slot")

        let onceFunctionCallingElsewhere = Self.environment(shim: Self.shim(writing: writing))
        onceFunctionCallingElsewhere.importedFunctionNames[Self.dispatchOnceStub] = "_dispatch_once_f"
        #expect(!Self.isRecognized(onceFunctionCallingElsewhere), "dispatch_once_f, which takes no block")

        let notABlock = Self.environment(shim: Self.shim(writing: writing))
        notABlock.slotSymbolNames[Self.blockLiteral] = nil
        #expect(!Self.isRecognized(notABlock), "no global block at x1")

        let otherInvoke = Self.environment(shim: Self.shim(writing: writing))
        otherInvoke.pointers[Self.blockLiteral + 16] = Self.onceFunction
        #expect(!Self.isRecognized(otherInvoke), "the block invokes another function")

        #expect(!Self.isRecognized(Self.environment(shim: Self.shim(writing: writing, onceCall: [.call(target: 0x9F00)]))), "a call nobody can read")
        // Every one of these left the slot filled from `dlsym`, and was
        // recognized: a store whose base nobody knows was skipped, and so
        // was the answer written to another address too.
        for (name, afterFirstStore) in Self.initializerWritesBesideTheSlot {
            let writingElsewhere = Self.environment(shim: Self.shim(writing: writing))
            writingElsewhere.functionsByAddress[Self.initializer] = Self.initializerInstructions(afterFirstStore: afterFirstStore)
            #expect(!Self.isRecognized(writingElsewhere), "\(name)")
        }
        #expect(!Self.isRecognized(Self.environment(shim: Self.shim(writing: writing, onceCall: [.indirectCall(register: Self.register(16))]))), "a call through a register")
    }
}
