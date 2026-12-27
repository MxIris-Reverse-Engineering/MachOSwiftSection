import Foundation
import Testing
import MachOSwiftSection
import Demangling
@testable import SwiftThunkAnalysis

/// A tabled environment: call targets, pointer words, bound slots and
/// decodable functions the test declares.
private struct TabledEnvironment: ThunkEvaluationEnvironment {
    var callees: [UInt64: ThunkCallee] = [:]
    var pointers: [UInt64: UInt64] = [:]
    var slotSymbolNames: [UInt64: String] = [:]
    var boundCalleesBySlot: [UInt64: ThunkCallee] = [:]
    var boundOpaqueTypeDescriptorNamesBySlot: [UInt64: String] = [:]
    var boundDataSymbolsBySlot: [UInt64: ThunkBoundDataSymbol] = [:]
    var dataSymbolsByAddress: [UInt64: ThunkBoundDataSymbol] = [:]
    var functionsByAddress: [UInt64: [ThunkInstruction]] = [:]
    var opaqueTypeDescriptorArgumentSlots: [ThunkTypeExpression.OpaqueTypeDescriptorReference: [ThunkArgumentSlot]] = [:]
    var uint32ValuesByAddress: [UInt64: [UInt32]] = [:]
    var cStringsByAddress: [UInt64: String] = [:]
    var objCClassRuntimeNamesByAddress: [UInt64: String] = [:]

    func callee(at address: UInt64) -> ThunkCallee { callees[address] ?? .unknown }
    func pointer(at address: UInt64) -> UInt64? { pointers[address] }
    func slotSymbolName(at address: UInt64) -> String? { slotSymbolNames[address] }
    func callee(boundInSlotAt slotAddress: UInt64) -> ThunkCallee { boundCalleesBySlot[slotAddress] ?? .unknown }
    func opaqueTypeDescriptorName(boundInSlotAt slotAddress: UInt64) -> String? { boundOpaqueTypeDescriptorNamesBySlot[slotAddress] }
    func dataSymbol(boundInSlotAt slotAddress: UInt64) -> ThunkBoundDataSymbol? { boundDataSymbolsBySlot[slotAddress] }
    func dataSymbol(at address: UInt64) -> ThunkBoundDataSymbol? { dataSymbolsByAddress[address] }
    func instructions(ofFunctionAt address: UInt64) -> [ThunkInstruction]? { functionsByAddress[address] }
    func argumentSlots(ofOpaqueTypeDescriptor descriptor: ThunkTypeExpression.OpaqueTypeDescriptorReference) -> [ThunkArgumentSlot]? {
        opaqueTypeDescriptorArgumentSlots[descriptor]
    }
    func uint32Values(at address: UInt64, count: Int) -> [UInt32]? {
        guard let words = uint32ValuesByAddress[address], words.count >= count else { return nil }
        return Array(words.prefix(count))
    }
    func cString(at address: UInt64) -> String? { cStringsByAddress[address] }
    func objCClassRuntimeName(at address: UInt64) -> String? { objCClassRuntimeNamesByAddress[address] }
}

/// The symbolic evaluator's contract, from synthesized sequences that
/// transcribe the type-construction thunks measured in SwiftUI (macOS 26).
///
/// Synthesized so the *reading rules* are pinned independently of what one
/// OS build happens to contain: how arguments come out of the buffer, how an
/// accessor's arguments are gathered from registers or the stack, what a
/// tail call means, and that an unknown callee poisons only what depends on
/// it.
@Suite
struct ThunkTypeEvaluatorTests {
    private static let availabilityCheckAddress: UInt64 = 0x1000_0000
    private static let tagTraitAccessor: UInt64 = 0x2000_0000        // one type parameter + one witness table
    private static let modifiedContentAccessor: UInt64 = 0x2000_0100 // two type parameters + two witness tables
    private static let witnessTableLookup: UInt64 = 0x2000_0200
    private static let fourArgumentAccessor: UInt64 = 0x2000_0300
    private static let stateAccessor: UInt64 = 0x2000_0400
    private static let mutexAccessor: UInt64 = 0x2000_0500
    private static let mangledNameInstantiation: UInt64 = 0x2000_0600
    private static let specializedMutexAccessor: UInt64 = 0x2000_0700
    private static let specializedMutexAccessorSymbol = "_$s15Synchronization5MutexVyShySSGGMa"
    private static let opaqueTypeMetadataFunction: UInt64 = 0x2000_0800

    // The merged-accessor shape (iOS 26.5 simulator SwiftUICore,
    // `PlatformAccessibilitySettingsDefinition.cache`): a GOT slot binding
    // to `Mutex`'s accessor in libswiftSynchronization, a merged body the
    // thunk calls with the slot's value in `x3`, the lazy cache variable
    // and the argument's metadata.
    private static let gotPage: UInt64 = 0xD13000
    private static let mutexAccessorSlot: UInt64 = 0xD13000 + 0xBF8
    private static let mergedBody: UInt64 = 0x18DC4
    private static let cacheVariable: UInt64 = 0xDF0D68
    private static let storageMetadata: UInt64 = 0xD57DE8

    private var environment: TabledEnvironment {
        TabledEnvironment(callees: [
            Self.specializedMutexAccessor: .concreteTypeAccessor(symbolName: Self.specializedMutexAccessorSymbol),
            Self.availabilityCheckAddress: .availabilityCheck,
            Self.tagTraitAccessor: .metadataAccessor(address: Self.tagTraitAccessor, argumentSlots: [.type, .witnessTable]),
            // `ModifiedContent<Content, Modifier>` itself has no requirements (its
            // `View` conformance is conditional), so its accessor takes the two
            // type arguments only — as SwiftUI's thunk passes them, in `x1` / `x2`.
            Self.modifiedContentAccessor: .metadataAccessor(address: Self.modifiedContentAccessor, argumentSlots: [.type, .type]),
            Self.witnessTableLookup: .witnessTableLookup,
            Self.fourArgumentAccessor: .metadataAccessor(address: Self.fourArgumentAccessor, argumentSlots: [.type, .type, .type, .type]),
            Self.stateAccessor: .metadataAccessor(address: Self.stateAccessor, argumentSlots: [.type]),
            Self.mutexAccessor: .metadataAccessor(address: Self.mutexAccessor, argumentSlots: [.type]),
            Self.mangledNameInstantiation: .mangledNameInstantiation,
            Self.opaqueTypeMetadataFunction: .opaqueTypeMetadata,
        ])
    }

    private func register(_ number: Int) -> ThunkRegister { ThunkRegister(number: number) }

    /// `_$sypSgMaTm` as SwiftUICore carries it, transcribed: probe the cache
    /// `x1` points at, return the cached word if set, else call the accessor
    /// in `x3` with `(x0, x2)` and store the result.
    private var mergedBodyInstructions: [ThunkInstruction] {
        let coldPath: UInt64 = Self.mergedBody + 5 * 4
        let epilogue: UInt64 = Self.mergedBody + 14 * 4
        return sequence([
            .moveRegister(destination: register(8), source: register(0)),
            .loadFromMemory(destination: register(0), base: register(1), displacement: 0),
            .branchIfZero(register: register(0), target: coldPath),
            .moveImmediate(destination: register(1), value: 0),
            .returnFromFunction,
            // cold path
            .storePairToMemory(first: register(20), second: register(19), base: .stackPointer, displacement: -0x20, adjustsBase: true),
            .storePairToMemory(first: register(29), second: register(30), base: .stackPointer, displacement: 0x10, adjustsBase: false),
            .addImmediate(destination: register(29), source: .stackPointer, addend: 0x10),
            .moveRegister(destination: register(19), source: register(1)),
            .moveRegister(destination: register(0), source: register(8)),
            .moveRegister(destination: register(1), source: register(2)),
            .indirectCall(register: register(3)),
            .branchIfNotZero(register: register(1), target: epilogue),
            .unmodelled(writtenRegisters: []), // stlr x0, [x19]
            // epilogue
            .loadPairFromMemory(first: register(29), second: register(30), base: .stackPointer, displacement: 0x10, adjustsBase: false),
            .loadPairFromMemory(first: register(20), second: register(19), base: .stackPointer, displacement: 0x20, adjustsBase: true),
            .returnFromFunction,
        ], startingAt: Self.mergedBody)
    }

    /// The thunk that calls it, after the capability check.
    private var mergedAccessorThunk: [ThunkInstruction] {
        sequence([
            .storePairToMemory(first: register(29), second: register(30), base: .stackPointer, displacement: -0x10, adjustsBase: true),
            .moveRegister(destination: register(29), source: .stackPointer),
            .materializePageAddress(destination: register(1), pageBaseAddress: Self.cacheVariable & ~0xFFF),
            .addImmediate(destination: register(1), source: register(1), addend: Int64(Self.cacheVariable & 0xFFF)),
            .materializePageAddress(destination: register(2), pageBaseAddress: Self.storageMetadata & ~0xFFF),
            .addImmediate(destination: register(2), source: register(2), addend: Int64(Self.storageMetadata & 0xFFF)),
            .materializePageAddress(destination: register(3), pageBaseAddress: Self.gotPage),
            .loadFromMemory(destination: register(3), base: register(3), displacement: Int64(Self.mutexAccessorSlot - Self.gotPage)),
            .moveImmediate(destination: register(0), value: 0),
            .call(target: Self.mergedBody),
            .loadPairFromMemory(first: register(29), second: register(30), base: .stackPointer, displacement: 0x10, adjustsBase: true),
            .returnFromFunction,
        ])
    }

    private var mergedAccessorEnvironment: TabledEnvironment {
        var environment = environment
        environment.boundCalleesBySlot[Self.mutexAccessorSlot] = .metadataAccessor(address: Self.mutexAccessorSlot, argumentSlots: [.type])
        environment.functionsByAddress[Self.mergedBody] = mergedBodyInstructions
        return environment
    }

    /// One run over `instructions`, falling through every undecidable conditional.
    private func evaluated(_ instructions: [ThunkInstruction]) -> ThunkTypeExpression? {
        var evaluator = ThunkTypeEvaluator(environment: environment, instructions: instructions)
        return evaluator.run(policy: .assumeConditionFalse).result
    }

    private func sequence(_ operations: [ThunkOperation], startingAt startAddress: UInt64 = 0x1000) -> [ThunkInstruction] {
        operations.enumerated().map { index, operation in
            ThunkInstruction(address: startAddress + UInt64(index * 4), operation: operation, mnemonic: "test")
        }
    }

    // MARK: - The measured shape: `DefinesSearchCompletionModifier.Body`

    /// The satisfied branch of the thunk the first landing refused: two
    /// accessor calls, the second a tail call, arguments read out of the
    /// buffer before the version check.
    @Test func readsAnAccessorChainWithArgumentsFromTheBuffer() throws {
        // Addresses are sequential from 0x1000; the split's target is the
        // not-satisfied branch's first instruction, instruction 16.
        let notSatisfiedStart: UInt64 = 0x1000 + 16 * 4
        let instructions = sequence([
            .loadPairFromMemory(first: register(20), second: register(21), base: register(0), displacement: 0, adjustsBase: false),
            .loadFromMemory(destination: register(19), base: register(0), displacement: 24),
            .moveImmediate(destination: register(0), value: 1),
            .moveImmediate(destination: register(1), value: 26),
            .moveImmediate(destination: register(2), value: 0),
            .moveImmediate(destination: register(3), value: 0),
            .call(target: Self.availabilityCheckAddress),
            .branchIfZero(register: register(0), target: notSatisfiedStart),
            // satisfied branch (instructions 8–15): accessor, then a tail call
            .moveImmediate(destination: register(0), value: 255),
            .moveRegister(destination: register(1), source: register(21)),
            .moveRegister(destination: register(2), source: register(19)),
            .call(target: Self.tagTraitAccessor),
            .moveRegister(destination: register(2), source: register(0)),
            .moveImmediate(destination: register(0), value: 0),
            .moveRegister(destination: register(1), source: register(20)),
            .branch(target: Self.modifiedContentAccessor),
            // not-satisfied branch (instructions 16–20): one accessor, returned
            .moveImmediate(destination: register(0), value: 255),
            .moveRegister(destination: register(1), source: register(21)),
            .moveRegister(destination: register(2), source: register(19)),
            .call(target: Self.tagTraitAccessor),
            .returnFromFunction,
        ])

        let program = AccessorThunkAnalyzer.analyze(instructions: instructions, environment: environment)
        #expect(program.limitations.isEmpty, "\(program.limitations)")
        let satisfied = try #require(program.candidates.first { $0.condition == .availabilitySatisfied })
        #expect(satisfied.reference == .constructed(.bound(
            accessorAddress: Self.modifiedContentAccessor,
            typeArguments: [.argument(index: 0), .bound(accessorAddress: Self.tagTraitAccessor, typeArguments: [.argument(index: 1)])]
        )))
        let notSatisfied = try #require(program.candidates.first { $0.condition == .availabilityNotSatisfied })
        #expect(notSatisfied.reference == .constructed(.bound(accessorAddress: Self.tagTraitAccessor, typeArguments: [.argument(index: 1)])))
    }

    // MARK: - Argument passing

    /// More than three key arguments travel in a stack buffer `x1` points at,
    /// built with `str` / `stp` relative to a moved stack pointer.
    @Test func gathersMoreThanThreeArgumentsFromTheStackBuffer() {
        let result = evaluated(sequence([
            .addImmediate(destination: .stackPointer, source: .stackPointer, addend: -48),
            .loadPairFromMemory(first: register(20), second: register(21), base: register(0), displacement: 0, adjustsBase: false),
            .loadPairFromMemory(first: register(22), second: register(23), base: register(0), displacement: 16, adjustsBase: false),
            .storeToMemory(source: register(20), base: .stackPointer, displacement: 8),
            .storePairToMemory(first: register(21), second: register(22), base: .stackPointer, displacement: 16, adjustsBase: false),
            .storeToMemory(source: register(23), base: .stackPointer, displacement: 32),
            .addImmediate(destination: register(1), source: .stackPointer, addend: 8),
            .moveImmediate(destination: register(0), value: 0),
            .call(target: Self.fourArgumentAccessor),
            .addImmediate(destination: .stackPointer, source: .stackPointer, addend: 48),
            .returnFromFunction,
        ]))
        #expect(result == .bound(
            accessorAddress: Self.fourArgumentAccessor,
            typeArguments: [.argument(index: 0), .argument(index: 1), .argument(index: 2), .argument(index: 3)]
        ))
    }

    /// A witness table is gathered by the runtime and skipped by the name.
    @Test func skipsWitnessTableArguments() {
        let result = evaluated(sequence([
            .loadFromMemory(destination: register(20), base: register(0), displacement: 0),
            .materializePageAddress(destination: register(16), pageBaseAddress: 0x3000_0000),
            .loadFromMemory(destination: register(16), base: register(16), displacement: 0x10),
            .moveRegister(destination: register(0), source: register(16)),
            .moveRegister(destination: register(1), source: register(20)),
            .call(target: Self.witnessTableLookup),
            .moveRegister(destination: register(2), source: register(0)),
            .moveImmediate(destination: register(0), value: 0),
            .moveRegister(destination: register(1), source: register(20)),
            .call(target: Self.tagTraitAccessor),
            .returnFromFunction,
        ]))
        #expect(result == .bound(accessorAddress: Self.tagTraitAccessor, typeArguments: [.argument(index: 0)]))
    }

    // MARK: - Refusals

    /// A callee the environment cannot name poisons what depends on it — and
    /// nothing else: the analysis answers `nil`, never an intermediate.
    @Test func anUnknownCalleeYieldsNoType() {
        let result = evaluated(sequence([
            .loadFromMemory(destination: register(20), base: register(0), displacement: 0),
            .moveImmediate(destination: register(0), value: 255),
            .moveRegister(destination: register(1), source: register(20)),
            .call(target: 0xDEAD_0000),
            .moveRegister(destination: register(1), source: register(0)),
            .moveImmediate(destination: register(0), value: 0),
            .call(target: Self.mutexAccessor),
            .returnFromFunction,
        ]))
        #expect(result == nil)
    }

    /// Every `bl`, and every `b` that leaves the function, is a call site;
    /// a `b` inside the function is a jump. How the run left is recorded
    /// next to them, because only after `ret` is `x0` the last call's
    /// result — the shape analyzer's single-lookup fallback needs both facts.
    @Test func recordsEveryCallSiteAndHowTheFunctionLeft() {
        var tailCallingRun = ThunkTypeEvaluator(environment: environment, instructions: sequence([
            .loadFromMemory(destination: register(20), base: register(0), displacement: 0),
            .moveImmediate(destination: register(0), value: 255),
            .moveRegister(destination: register(1), source: register(20)),
            .call(target: Self.stateAccessor),
            .branch(target: 0x1000 + 5 * 4),
            .unmodelled(writtenRegisters: []),
            .moveRegister(destination: register(1), source: register(0)),
            .moveImmediate(destination: register(0), value: 0),
            .branch(target: 0xDEAD_0000),
        ]))
        let tailCalling = tailCallingRun.run(policy: .assumeConditionFalse)
        #expect(tailCalling.result == nil)
        #expect(tailCalling.leftThroughReturn == false)
        #expect(tailCalling.callSites == [
            ThunkTypeEvaluator.CallSite(instructionIndex: 3, target: Self.stateAccessor),
            ThunkTypeEvaluator.CallSite(instructionIndex: 8, target: 0xDEAD_0000),
        ])

        var returningRun = ThunkTypeEvaluator(environment: environment, instructions: sequence([
            .loadFromMemory(destination: register(1), base: register(0), displacement: 0),
            .moveImmediate(destination: register(0), value: 0),
            .call(target: Self.mutexAccessor),
            .returnFromFunction,
        ]))
        let returning = returningRun.run(policy: .assumeConditionFalse)
        #expect(returning.result == .bound(accessorAddress: Self.mutexAccessor, typeArguments: [.argument(index: 0)]))
        #expect(returning.leftThroughReturn == true)
        #expect(returning.callSites == [ThunkTypeEvaluator.CallSite(instructionIndex: 2, target: Self.mutexAccessor)])
    }

    /// A lazily specialized accessor takes no arguments; its symbol is the
    /// whole answer (`Mutex<Set<String>>`), carried as the symbol name.
    @Test func aConcreteTypeAccessorIsNamedByItsSymbol() {
        let result = evaluated(sequence([
            .moveImmediate(destination: register(0), value: 0),
            .call(target: Self.specializedMutexAccessor),
            .returnFromFunction,
        ]))
        #expect(result == .namedByAccessorSymbol(symbolName: Self.specializedMutexAccessorSymbol))
    }

    // MARK: - Following a call into a function the environment cannot name

    /// The merged-accessor shape end to end: the bind slot's value travels
    /// in `x3` into a body the environment can only decode, the body's
    /// cache probe is decided by which arm yields a type, and the `blr`
    /// applies the bound accessor to the metadata the caller put in `x2`.
    @Test func followsACallIntoAMergedAccessorBody() throws {
        let program = AccessorThunkAnalyzer.analyze(instructions: mergedAccessorThunk, environment: mergedAccessorEnvironment)
        #expect(program.limitations.isEmpty, "\(program.limitations)")
        let candidate = try #require(program.candidates.first)
        #expect(candidate.condition == .unconditional)
        #expect(candidate.reference == .constructed(.bound(
            accessorAddress: Self.mutexAccessorSlot,
            typeArguments: [.constantMetadata(address: Self.storageMetadata)]
        )))
    }

    /// After a followed call returns, the caller's callee-saved registers
    /// and stack are its own again and the caller-saved ones are gone; the
    /// callee's calls are listed under the instruction that entered it, a
    /// register call with no target.
    @Test func aFollowedCallReturnsLikeAnyOther() {
        var evaluator = ThunkTypeEvaluator(environment: mergedAccessorEnvironment, instructions: mergedAccessorThunk)
        let outcome = evaluator.run(policy: .assumeConditionFalse)
        #expect(outcome.result == .bound(accessorAddress: Self.mutexAccessorSlot, typeArguments: [.constantMetadata(address: Self.storageMetadata)]))
        #expect(outcome.leftThroughReturn == true)
        #expect(outcome.callSites == [
            ThunkTypeEvaluator.CallSite(instructionIndex: 9, target: Self.mergedBody),
            ThunkTypeEvaluator.CallSite(instructionIndex: 9, target: nil),
        ])
        #expect(evaluator.value(of: register(3)) == nil, "x3 is caller-saved")
        #expect(evaluator.value(of: register(8)) == nil, "the callee's own x8 must not leak back")
    }

    /// A call through a register holding nothing the analysis knows is an
    /// unknown call: the result is unknown, never the register's stale value.
    @Test func anIndirectCallThroughAnUnknownRegisterYieldsNoType() {
        let result = evaluated(sequence([
            .loadFromMemory(destination: register(1), base: register(0), displacement: 0),
            .moveImmediate(destination: register(0), value: 0),
            .indirectCall(register: register(3)),
            .returnFromFunction,
        ]))
        #expect(result == nil)
    }

    /// A register holding an address the environment knows a callee at is
    /// called like a `bl` to that address (a cache's rebased GOT slot).
    @Test func anIndirectCallThroughAKnownAddressIsApplied() {
        var environment = environment
        environment.pointers[Self.mutexAccessorSlot] = Self.mutexAccessor
        var evaluator = ThunkTypeEvaluator(environment: environment, instructions: sequence([
            .loadFromMemory(destination: register(1), base: register(0), displacement: 0),
            .materializePageAddress(destination: register(3), pageBaseAddress: Self.gotPage),
            .loadFromMemory(destination: register(3), base: register(3), displacement: Int64(Self.mutexAccessorSlot - Self.gotPage)),
            .moveImmediate(destination: register(0), value: 0),
            .indirectCall(register: register(3)),
            .returnFromFunction,
        ]))
        let outcome = evaluator.run(policy: .assumeConditionFalse)
        #expect(outcome.result == .bound(accessorAddress: Self.mutexAccessor, typeArguments: [.argument(index: 0)]))
    }

    /// A register jump to a known function is a tail call; to nothing known
    /// it leaves with no result — `x0` at that point is the jumped-to
    /// function's argument, not an answer.
    @Test func anIndirectBranchIsATailCallWhenTheRegisterIsKnown() {
        var environment = environment
        environment.boundCalleesBySlot[Self.mutexAccessorSlot] = .metadataAccessor(address: Self.mutexAccessorSlot, argumentSlots: [.type])
        let tailCall = sequence([
            .loadFromMemory(destination: register(1), base: register(0), displacement: 0),
            .materializePageAddress(destination: register(16), pageBaseAddress: Self.gotPage),
            .loadFromMemory(destination: register(16), base: register(16), displacement: Int64(Self.mutexAccessorSlot - Self.gotPage)),
            .moveImmediate(destination: register(0), value: 0),
            .indirectBranch(register: register(16)),
        ])
        var known = ThunkTypeEvaluator(environment: environment, instructions: tailCall)
        let knownOutcome = known.run(policy: .assumeConditionFalse)
        #expect(knownOutcome.result == .bound(accessorAddress: Self.mutexAccessorSlot, typeArguments: [.argument(index: 0)]))
        #expect(knownOutcome.leftThroughReturn == false)

        var unknown = ThunkTypeEvaluator(environment: environment, instructions: sequence([
            .loadFromMemory(destination: register(0), base: register(0), displacement: 0),
            .indirectBranch(register: register(16)),
        ]))
        #expect(unknown.run(policy: .assumeConditionFalse).result == nil)
    }

    /// The availability check is never followed, whatever the environment
    /// could decode at its address: its result must stay unknown so the
    /// conditional after it is the policy's.
    @Test func doesNotFollowTheAvailabilityCheck() throws {
        var environment = mergedAccessorEnvironment
        // If followed, this body would answer `x0 = 0` and decide the split.
        environment.functionsByAddress[Self.availabilityCheckAddress] = sequence([
            .moveImmediate(destination: register(0), value: 0),
            .returnFromFunction,
        ], startingAt: Self.availabilityCheckAddress)
        let notSatisfiedStart: UInt64 = 0x1000 + 9 * 4
        let instructions = sequence([
            .loadFromMemory(destination: register(20), base: register(0), displacement: 0),
            .moveImmediate(destination: register(0), value: 1),
            .moveImmediate(destination: register(1), value: 26),
            .moveImmediate(destination: register(2), value: 0),
            .moveImmediate(destination: register(3), value: 0),
            .call(target: Self.availabilityCheckAddress),
            .branchIfZero(register: register(0), target: notSatisfiedStart),
            .moveImmediate(destination: register(0), value: 255),
            .moveRegister(destination: register(1), source: register(20)),
            // shared by both arms only by accident of layout: the split's
            // target is the accessor call below
            .call(target: Self.stateAccessor),
            .returnFromFunction,
        ])
        let program = AccessorThunkAnalyzer.analyze(instructions: instructions, environment: environment)
        #expect(program.availabilityCheck != nil)
        #expect(program.candidates.count == 2, "\(program.candidates)")
    }

    // MARK: Re-entry and depth

    private static let lazyCacheHelper: UInt64 = 0xC000
    private static let outerConstructor: UInt64 = 0xC100
    private static let innerConstructor: UInt64 = 0xC200
    private static let outerCacheVariable: UInt64 = 0xE000
    private static let innerCacheVariable: UInt64 = 0xE008

    /// A lazy-cache helper as Pasteboard Viewer carries it (`0x1000229d4`),
    /// transcribed: probe the cache `x1` points at and return the cached
    /// word if set; else call the constructor in `x2`, hand what it built
    /// to the accessor in `x3` and store the result. A constructor may
    /// itself end by branching back into this helper with another cache,
    /// constructor and accessor — the same function, other arguments.
    private var lazyCacheHelperInstructions: [ThunkInstruction] {
        let coldPath: UInt64 = Self.lazyCacheHelper + 9 * 4
        let epilogue: UInt64 = Self.lazyCacheHelper + 18 * 4
        return sequence([
            .storePairToMemory(first: register(22), second: register(21), base: .stackPointer, displacement: -0x30, adjustsBase: true),
            .storePairToMemory(first: register(20), second: register(19), base: .stackPointer, displacement: 0x10, adjustsBase: false),
            .storePairToMemory(first: register(29), second: register(30), base: .stackPointer, displacement: 0x20, adjustsBase: false),
            .addImmediate(destination: register(29), source: .stackPointer, addend: 0x20),
            .moveRegister(destination: register(20), source: register(0)),
            .loadFromMemory(destination: register(0), base: register(1), displacement: 0),
            .branchIfZero(register: register(0), target: coldPath),
            .moveImmediate(destination: register(1), value: 0),
            .branch(target: epilogue),
            // cold path
            .moveRegister(destination: register(19), source: register(3)),
            .moveRegister(destination: register(21), source: register(1)),
            .moveImmediate(destination: register(0), value: 0xFF),
            .indirectCall(register: register(2)),
            .moveRegister(destination: register(1), source: register(0)),
            .moveRegister(destination: register(0), source: register(20)),
            .indirectCall(register: register(19)),
            .branchIfNotZero(register: register(1), target: epilogue),
            .unmodelled(writtenRegisters: []), // stlr x0, [x21]
            // epilogue
            .loadPairFromMemory(first: register(29), second: register(30), base: .stackPointer, displacement: 0x20, adjustsBase: false),
            .loadPairFromMemory(first: register(20), second: register(19), base: .stackPointer, displacement: 0x10, adjustsBase: false),
            .loadPairFromMemory(first: register(22), second: register(21), base: .stackPointer, displacement: 0x30, adjustsBase: true),
            .returnFromFunction,
        ], startingAt: Self.lazyCacheHelper)
    }

    /// Sets `x1`–`x3` to `cacheVariable`, `constructor` and `accessor` and
    /// branches into the lazy-cache helper.
    private func branchIntoLazyCacheHelper(cacheVariable: UInt64, constructor: UInt64, accessor: UInt64, startingAt startAddress: UInt64) -> [ThunkInstruction] {
        sequence([
            .materializePageAddress(destination: register(1), pageBaseAddress: cacheVariable & ~0xFFF),
            .addImmediate(destination: register(1), source: register(1), addend: Int64(cacheVariable & 0xFFF)),
            .materializePageAddress(destination: register(2), pageBaseAddress: constructor & ~0xFFF),
            .addImmediate(destination: register(2), source: register(2), addend: Int64(constructor & 0xFFF)),
            .materializePageAddress(destination: register(3), pageBaseAddress: accessor & ~0xFFF),
            .addImmediate(destination: register(3), source: register(3), addend: Int64(accessor & 0xFFF)),
            .branch(target: Self.lazyCacheHelper),
        ], startingAt: startAddress)
    }

    /// The thunk → helper → constructor → helper → constructor chain of
    /// Pasteboard Viewer's `queueContinuation` (thunk 1420724): the outer
    /// constructor branches back into the helper it was called from, with
    /// another cache, constructor and accessor. That is not a recursion —
    /// the arguments differ — and the chain is four functions deep.
    @Test func sameHelperReenteredWithOtherArgumentsIsFollowed() {
        var environment = environment
        environment.functionsByAddress[Self.lazyCacheHelper] = lazyCacheHelperInstructions
        environment.functionsByAddress[Self.outerConstructor] = branchIntoLazyCacheHelper(
            cacheVariable: Self.innerCacheVariable,
            constructor: Self.innerConstructor,
            accessor: Self.stateAccessor,
            startingAt: Self.outerConstructor
        )
        environment.functionsByAddress[Self.innerConstructor] = sequence([
            .materializePageAddress(destination: register(0), pageBaseAddress: Self.storageMetadata & ~0xFFF),
            .addImmediate(destination: register(0), source: register(0), addend: Int64(Self.storageMetadata & 0xFFF)),
            .returnFromFunction,
        ], startingAt: Self.innerConstructor)
        let thunk = sequence([
            .storePairToMemory(first: register(29), second: register(30), base: .stackPointer, displacement: -0x10, adjustsBase: true),
            .moveRegister(destination: register(29), source: .stackPointer),
            .materializePageAddress(destination: register(1), pageBaseAddress: Self.outerCacheVariable & ~0xFFF),
            .addImmediate(destination: register(1), source: register(1), addend: Int64(Self.outerCacheVariable & 0xFFF)),
            .materializePageAddress(destination: register(2), pageBaseAddress: Self.outerConstructor & ~0xFFF),
            .addImmediate(destination: register(2), source: register(2), addend: Int64(Self.outerConstructor & 0xFFF)),
            .materializePageAddress(destination: register(3), pageBaseAddress: Self.mutexAccessor & ~0xFFF),
            .addImmediate(destination: register(3), source: register(3), addend: Int64(Self.mutexAccessor & 0xFFF)),
            .moveImmediate(destination: register(0), value: 0),
            .call(target: Self.lazyCacheHelper),
            .loadPairFromMemory(first: register(29), second: register(30), base: .stackPointer, displacement: 0x10, adjustsBase: true),
            .returnFromFunction,
        ])

        var evaluator = ThunkTypeEvaluator(environment: environment, instructions: thunk)
        let outcome = evaluator.run(policy: .assumeConditionFalse)

        #expect(outcome.result == .bound(
            accessorAddress: Self.mutexAccessor,
            typeArguments: [.bound(accessorAddress: Self.stateAccessor, typeArguments: [.constantMetadata(address: Self.storageMetadata)])]
        ))
        // Entered from the thunk, and again from the outer constructor.
        #expect(outcome.callSites.filter { $0.target == Self.lazyCacheHelper }.count == 2, "\(outcome.callSites)")
    }

    /// Entering a function already being followed with the same `x0`–`x7`
    /// is a recursion and is refused, whatever else differs: a self-calling
    /// body ends with an unknown result instead of recursing, and so does
    /// one that changes only a register no argument travels in.
    @Test func reentryWithIdenticalArgumentsIsRefusedAsRecursion() {
        var environment = environment
        let selfCalling: UInt64 = 0x9000
        environment.functionsByAddress[selfCalling] = sequence([
            .call(target: selfCalling),
            .returnFromFunction,
        ], startingAt: selfCalling)
        var recursive = ThunkTypeEvaluator(environment: environment, instructions: sequence([
            .loadFromMemory(destination: register(1), base: register(0), displacement: 0),
            .call(target: selfCalling),
            .returnFromFunction,
        ]))
        let recursiveOutcome = recursive.run(policy: .assumeConditionFalse)
        #expect(recursiveOutcome.result == nil)
        #expect(recursiveOutcome.leftThroughReturn == true)
        // The entry call, and the one inner call that was refused.
        #expect(recursiveOutcome.callSites.count == 2)

        let selfCallingWithAScratchRegister: UInt64 = 0x9100
        environment.functionsByAddress[selfCallingWithAScratchRegister] = sequence([
            .moveImmediate(destination: register(9), value: 7),
            .call(target: selfCallingWithAScratchRegister),
            .returnFromFunction,
        ], startingAt: selfCallingWithAScratchRegister)
        var scratchOnly = ThunkTypeEvaluator(environment: environment, instructions: sequence([
            .loadFromMemory(destination: register(1), base: register(0), displacement: 0),
            .call(target: selfCallingWithAScratchRegister),
            .returnFromFunction,
        ]))
        let scratchOnlyOutcome = scratchOnly.run(policy: .assumeConditionFalse)
        #expect(scratchOnlyOutcome.result == nil)
        #expect(scratchOnlyOutcome.callSites.count == 2)
    }

    /// Calls are followed four functions deep and no deeper: four nested
    /// wrappers around an accessor read, five do not.
    @Test func followDepthStopsAtFour() {
        var environment = environment
        let chain: [UInt64] = [0xA000, 0xA100, 0xA200, 0xA300, 0xA400]
        for (index, address) in chain.enumerated() {
            let next: ThunkOperation = index + 1 < chain.count ? .call(target: chain[index + 1]) : .call(target: Self.mutexAccessor)
            environment.functionsByAddress[address] = sequence([next, .returnFromFunction], startingAt: address)
        }
        func thunk(callingWrapperAt wrapper: UInt64) -> [ThunkInstruction] {
            sequence([
                .loadFromMemory(destination: register(1), base: register(0), displacement: 0),
                .moveImmediate(destination: register(0), value: 0),
                .call(target: wrapper),
                .returnFromFunction,
            ])
        }
        var fiveDeep = ThunkTypeEvaluator(environment: environment, instructions: thunk(callingWrapperAt: chain[0]))
        #expect(fiveDeep.run(policy: .assumeConditionFalse).result == nil)
        var fourDeep = ThunkTypeEvaluator(environment: environment, instructions: thunk(callingWrapperAt: chain[1]))
        #expect(fourDeep.run(policy: .assumeConditionFalse).result == .bound(accessorAddress: Self.mutexAccessor, typeArguments: [.argument(index: 0)]))
    }

    /// A tail `b` to a function the environment can decode is followed the
    /// same way, and how *it* left is how the thunk left.
    @Test func followsATailCallIntoADecodableFunction() {
        var environment = environment
        let wrapper: UInt64 = 0xB000
        environment.functionsByAddress[wrapper] = sequence([
            .moveImmediate(destination: register(0), value: 0),
            .call(target: Self.mutexAccessor),
            .returnFromFunction,
        ], startingAt: wrapper)
        var evaluator = ThunkTypeEvaluator(environment: environment, instructions: sequence([
            .loadFromMemory(destination: register(1), base: register(0), displacement: 0),
            .branch(target: wrapper),
        ]))
        let outcome = evaluator.run(policy: .assumeConditionFalse)
        #expect(outcome.result == .bound(accessorAddress: Self.mutexAccessor, typeArguments: [.argument(index: 0)]))
        #expect(outcome.leftThroughReturn == true)
        #expect(outcome.callSites.map(\.target) == [wrapper, Self.mutexAccessor])
    }

    /// A conditional branch the analysis does not model ends the run with
    /// no answer and says so — never as "not taken".
    @Test func anUnmodelledConditionalBranchAbandonsTheRun() {
        var evaluator = ThunkTypeEvaluator(environment: environment, instructions: [
            ThunkInstruction(address: 0x1000, operation: .loadFromMemory(destination: register(1), base: register(0), displacement: 0), mnemonic: "ldr"),
            ThunkInstruction(address: 0x1004, operation: .moveImmediate(destination: register(0), value: 0), mnemonic: "mov"),
            ThunkInstruction(address: 0x1008, operation: .call(target: Self.mutexAccessor), mnemonic: "bl"),
            ThunkInstruction(address: 0x100C, operation: .conditionalBranchNotModelled(target: 0x1014), mnemonic: "b.ne"),
            ThunkInstruction(address: 0x1010, operation: .returnFromFunction, mnemonic: "ret"),
            ThunkInstruction(address: 0x1014, operation: .returnFromFunction, mnemonic: "ret"),
        ])
        let outcome = evaluator.run(policy: .assumeConditionFalse)
        #expect(outcome.result == nil)
        #expect(outcome.leftThroughReturn == false)
        #expect(outcome.limitations == [.conditionalBranchNotModelled(mnemonic: "b.ne")])
    }

    /// The one shape of unmodelled conditional branch that IS decided: one
    /// whose fall-through is a trap. The arm64e epilogue authenticates the
    /// return address and traps on failure (`autibsp; eor x16, x30, x30,
    /// lsl #1; tbz x16, #62, Lreturn; brk`), so the branch is the only way
    /// on, and the thunk's answer survives it.
    @Test func aConditionalBranchOverATrapIsTaken() {
        var evaluator = ThunkTypeEvaluator(environment: environment, instructions: [
            ThunkInstruction(address: 0x1000, operation: .loadFromMemory(destination: register(1), base: register(0), displacement: 0), mnemonic: "ldr"),
            ThunkInstruction(address: 0x1004, operation: .moveImmediate(destination: register(0), value: 0), mnemonic: "mov"),
            ThunkInstruction(address: 0x1008, operation: .call(target: Self.mutexAccessor), mnemonic: "bl"),
            ThunkInstruction(address: 0x100C, operation: .unmodelled(writtenRegisters: [register(30)]), mnemonic: "autibsp"),
            ThunkInstruction(address: 0x1010, operation: .unmodelled(writtenRegisters: [register(16)]), mnemonic: "eor"),
            ThunkInstruction(address: 0x1014, operation: .conditionalBranchNotModelled(target: 0x101C), mnemonic: "tbz"),
            ThunkInstruction(address: 0x1018, operation: .trap, mnemonic: "brk"),
            ThunkInstruction(address: 0x101C, operation: .returnFromFunction, mnemonic: "ret"),
        ])
        let outcome = evaluator.run(policy: .assumeConditionFalse)
        #expect(outcome.result == .bound(accessorAddress: Self.mutexAccessor, typeArguments: [.argument(index: 0)]))
        #expect(outcome.leftThroughReturn == true)
        #expect(outcome.limitations.isEmpty)
    }

    /// An instruction the analysis does not model forgets what it writes:
    /// the accessor's result in `x0` must not survive an `ldr x0, [x8, x9]`
    /// the analysis could not read. Writing `sp` forgets the whole stack.
    @Test func anUnmodelledInstructionForgetsWhatItWrites() {
        let clobbered = evaluated(sequence([
            .loadFromMemory(destination: register(1), base: register(0), displacement: 0),
            .moveImmediate(destination: register(0), value: 0),
            .call(target: Self.mutexAccessor),
            .unmodelled(writtenRegisters: [register(0)]),
            .returnFromFunction,
        ]))
        #expect(clobbered == nil)

        let untouched = evaluated(sequence([
            .loadFromMemory(destination: register(1), base: register(0), displacement: 0),
            .moveImmediate(destination: register(0), value: 0),
            .call(target: Self.mutexAccessor),
            .unmodelled(writtenRegisters: [register(9)]),
            .returnFromFunction,
        ]))
        #expect(untouched == .bound(accessorAddress: Self.mutexAccessor, typeArguments: [.argument(index: 0)]))

        let stackForgotten = evaluated(sequence([
            .addImmediate(destination: .stackPointer, source: .stackPointer, addend: -48),
            .loadPairFromMemory(first: register(20), second: register(21), base: register(0), displacement: 0, adjustsBase: false),
            .loadPairFromMemory(first: register(22), second: register(23), base: register(0), displacement: 16, adjustsBase: false),
            .storeToMemory(source: register(20), base: .stackPointer, displacement: 8),
            .storePairToMemory(first: register(21), second: register(22), base: .stackPointer, displacement: 16, adjustsBase: false),
            .storeToMemory(source: register(23), base: .stackPointer, displacement: 32),
            .unmodelled(writtenRegisters: [.stackPointer]),
            .addImmediate(destination: register(1), source: .stackPointer, addend: 8),
            .moveImmediate(destination: register(0), value: 0),
            .call(target: Self.fourArgumentAccessor),
            .returnFromFunction,
        ]))
        #expect(stackForgotten == nil)
    }

    /// A pair that writes back moves its base, a general register as much
    /// as the stack pointer: after `ldp x2, x3, [x0], #16` or
    /// `stp x2, x3, [x0, #-16]!`, `x0` no longer points at the first
    /// argument.
    @Test func aWriteBackPairMovesItsBase() {
        let movedByLoading = evaluated(sequence([
            .loadPairFromMemory(first: register(2), second: register(3), base: register(0), displacement: 0, adjustsBase: true),
            .loadFromMemory(destination: register(1), base: register(0), displacement: 0),
            .moveImmediate(destination: register(0), value: 0),
            .call(target: Self.mutexAccessor),
            .returnFromFunction,
        ]))
        #expect(movedByLoading == nil)

        let movedByStoring = evaluated(sequence([
            .storePairToMemory(first: register(2), second: register(3), base: register(0), displacement: -16, adjustsBase: true),
            .loadFromMemory(destination: register(1), base: register(0), displacement: 0),
            .moveImmediate(destination: register(0), value: 0),
            .call(target: Self.mutexAccessor),
            .returnFromFunction,
        ]))
        #expect(movedByStoring == nil)
    }

    /// A prologue's pre-index pair store onto the stack moves the stack
    /// pointer by its displacement and keeps the stack: what was stored
    /// before reads back through the moved pointer — the buffer a caller
    /// built survives a callee's `stp x29, x30, [sp, #-16]!`. A post-index
    /// store, whose amount the decoder does not keep, still forgets it.
    @Test func aPreIndexPairStoreOntoTheStackKeepsTheStack() {
        func thunk(secondSave: ThunkOperation) -> [ThunkInstruction] {
            sequence([
                .storePairToMemory(first: register(29), second: register(30), base: .stackPointer, displacement: -16, adjustsBase: true),
                .loadFromMemory(destination: register(8), base: register(0), displacement: 0),
                .storeToMemory(source: register(8), base: .stackPointer, displacement: 0),
                secondSave,
                .loadFromMemory(destination: register(1), base: .stackPointer, displacement: 16),
                .moveImmediate(destination: register(0), value: 0),
                .call(target: Self.mutexAccessor),
                .returnFromFunction,
            ])
        }
        #expect(evaluated(thunk(secondSave: .storePairToMemory(first: register(19), second: register(20), base: .stackPointer, displacement: -16, adjustsBase: true)))
            == .bound(accessorAddress: Self.mutexAccessor, typeArguments: [.argument(index: 0)]))
        #expect(evaluated(thunk(secondSave: .storePairToMemory(first: register(19), second: register(20), base: .stackPointer, displacement: 0, adjustsBase: true))) == nil, "a post-index store")
    }

    /// A type argument that could not be named makes the bound type
    /// unnameable rather than partially named.
    @Test func anUnnameableTypeArgumentYieldsNoType() {
        let result = evaluated(sequence([
            .moveImmediate(destination: register(0), value: 0),
            .call(target: Self.mutexAccessor), // x1 never set
            .returnFromFunction,
        ]))
        #expect(result == nil)
    }

    // MARK: - SIMD&FP words

    private func simd(_ number: Int) -> ThunkRegister { .simd(number) }

    /// `ldr q0, [x0]; str q0, [sp]` — two argument words carried through a
    /// 128-bit register into a stack buffer, then read back as the
    /// accessor's arguments (ControlCenter, macOS 27.2: thunk `0x10000a46c`).
    /// A pair moves four words; a `d`-wide load replaces word 0 and forgets
    /// word 1.
    @Test func qRegisterRoundTripsTwoArgumentWordsThroughTheStack() {
        let result = evaluated(sequence([
            .addImmediate(destination: .stackPointer, source: .stackPointer, addend: -0x40),
            .loadSIMDRegistersFromMemory(destinations: [simd(0)], base: register(0), displacement: 0, wordsPerRegister: 2),
            .storeSIMDRegistersToMemory(sources: [simd(0)], base: .stackPointer, displacement: 0x10, wordsPerRegister: 2),
            .loadPairFromMemory(first: register(1), second: register(2), base: .stackPointer, displacement: 0x10, adjustsBase: false),
            .moveImmediate(destination: register(0), value: 0),
            .call(target: Self.modifiedContentAccessor),
            .addImmediate(destination: .stackPointer, source: .stackPointer, addend: 0x40),
            .returnFromFunction,
        ]))
        #expect(result == .bound(accessorAddress: Self.modifiedContentAccessor, typeArguments: [.argument(index: 0), .argument(index: 1)]))

        var evaluator = ThunkTypeEvaluator(environment: environment, instructions: sequence([
            .addImmediate(destination: .stackPointer, source: .stackPointer, addend: -0x40),
            .loadSIMDRegistersFromMemory(destinations: [simd(1), simd(2)], base: register(0), displacement: 0, wordsPerRegister: 2),
            .storeSIMDRegistersToMemory(sources: [simd(1), simd(2)], base: .stackPointer, displacement: 0, wordsPerRegister: 2),
            .loadSIMDRegistersFromMemory(destinations: [simd(2)], base: register(0), displacement: 0x20, wordsPerRegister: 1),
            .storeSIMDRegistersToMemory(sources: [simd(2)], base: .stackPointer, displacement: 0x20, wordsPerRegister: 2),
            .loadPairFromMemory(first: register(19), second: register(20), base: .stackPointer, displacement: 0x8, adjustsBase: false),
            .loadFromMemory(destination: register(21), base: .stackPointer, displacement: 0x18),
            .loadPairFromMemory(first: register(22), second: register(23), base: .stackPointer, displacement: 0x20, adjustsBase: false),
            .returnFromFunction,
        ]))
        _ = evaluator.run(policy: .assumeConditionFalse)
        #expect(evaluator.value(of: register(19)) == .type(.argument(index: 1)))
        #expect(evaluator.value(of: register(20)) == .type(.argument(index: 2)))
        #expect(evaluator.value(of: register(21)) == .type(.argument(index: 3)))
        #expect(evaluator.value(of: register(22)) == .type(.argument(index: 4)), "a d-wide load sets word 0")
        #expect(evaluator.value(of: register(23)) == nil, "a d-wide load forgets word 1")
    }

    /// AAPCS64: across a call only the low 64 bits of `v8`–`v15` survive;
    /// every other SIMD&FP word is the callee's to clobber.
    @Test func callForgetsSIMDWordsExceptTheLowHalvesOfV8ThroughV15() {
        var evaluator = ThunkTypeEvaluator(environment: environment, instructions: sequence([
            .addImmediate(destination: .stackPointer, source: .stackPointer, addend: -0x60),
            .loadSIMDRegistersFromMemory(destinations: [simd(8), simd(0)], base: register(0), displacement: 0, wordsPerRegister: 2),
            .loadSIMDRegistersFromMemory(destinations: [simd(15), simd(16)], base: register(0), displacement: 0x20, wordsPerRegister: 2),
            .moveImmediate(destination: register(0), value: 0),
            .call(target: Self.witnessTableLookup),
            .storeSIMDRegistersToMemory(sources: [simd(8), simd(0)], base: .stackPointer, displacement: 0, wordsPerRegister: 2),
            .storeSIMDRegistersToMemory(sources: [simd(15), simd(16)], base: .stackPointer, displacement: 0x20, wordsPerRegister: 2),
            .loadPairFromMemory(first: register(19), second: register(20), base: .stackPointer, displacement: 0, adjustsBase: false),
            .loadPairFromMemory(first: register(21), second: register(22), base: .stackPointer, displacement: 0x10, adjustsBase: false),
            .loadPairFromMemory(first: register(23), second: register(24), base: .stackPointer, displacement: 0x20, adjustsBase: false),
            .loadPairFromMemory(first: register(25), second: register(26), base: .stackPointer, displacement: 0x30, adjustsBase: false),
            .returnFromFunction,
        ]))
        _ = evaluator.run(policy: .assumeConditionFalse)
        #expect(evaluator.value(of: register(19)) == .type(.argument(index: 0)), "v8's low half is callee-saved")
        #expect(evaluator.value(of: register(20)) == nil, "v8's high half is not")
        #expect(evaluator.value(of: register(21)) == nil, "v0 is caller-saved")
        #expect(evaluator.value(of: register(22)) == nil, "v0 is caller-saved")
        #expect(evaluator.value(of: register(23)) == .type(.argument(index: 4)), "v15's low half is callee-saved")
        #expect(evaluator.value(of: register(24)) == nil, "v15's high half is not")
        #expect(evaluator.value(of: register(25)) == nil, "v16 is caller-saved")
        #expect(evaluator.value(of: register(26)) == nil, "v16 is caller-saved")
    }

    /// `ldr q0, [x0]; str q0, [sp]; …; ldr q0, [sp]; fmov x0, d0; ret` —
    /// the fallback arm of an outlined version-checked thunk (Mist 0.40
    /// `0x10009858c`, macOS 27.2's widget extensions), which answers the
    /// owner's first generic argument itself: `fmov x0, d0` moves word 0 of
    /// `v0` into `x0`.
    @Test func fmovMovesTheLowSIMDWordIntoAGeneralRegister() {
        let result = evaluated(sequence([
            .addImmediate(destination: .stackPointer, source: .stackPointer, addend: -0x30),
            .loadSIMDRegistersFromMemory(destinations: [simd(0)], base: register(0), displacement: 0, wordsPerRegister: 2),
            .storeSIMDRegistersToMemory(sources: [simd(0)], base: .stackPointer, displacement: 0, wordsPerRegister: 2),
            .loadSIMDRegistersFromMemory(destinations: [simd(0)], base: .stackPointer, displacement: 0, wordsPerRegister: 2),
            .moveLowSIMDWord(destination: register(0), source: simd(0)),
            .addImmediate(destination: .stackPointer, source: .stackPointer, addend: 0x30),
            .returnFromFunction,
        ]))
        #expect(result == .argument(index: 0))

        // The high word is not what `fmov` reads: a `v2` whose high word
        // holds a type and whose low word is unknown — a `q` load of a
        // stack pair whose first slot was never written — leaves `x21`
        // unknown, neither the high word's type nor what `x21` held before.
        var evaluator = ThunkTypeEvaluator(environment: environment, instructions: sequence([
            .addImmediate(destination: .stackPointer, source: .stackPointer, addend: -0x30),
            .loadFromMemory(destination: register(9), base: register(0), displacement: 8),
            .storeToMemory(source: register(9), base: .stackPointer, displacement: 8),
            .loadSIMDRegistersFromMemory(destinations: [simd(2)], base: .stackPointer, displacement: 0, wordsPerRegister: 2),
            .moveImmediate(destination: register(21), value: 7),
            .moveLowSIMDWord(destination: register(21), source: simd(2)),
            .returnFromFunction,
        ]))
        _ = evaluator.run(policy: .assumeConditionFalse)
        #expect(evaluator.value(of: register(9)) == .type(.argument(index: 1)), "the high word's type is known")
        #expect(evaluator.value(of: register(21)) == nil)
    }

    /// `fmov d0, x8` writes `x8` into word 0 of `v0` and — writing a `d`
    /// register — zeroes word 1, which the evaluator forgets rather than
    /// keep the word an earlier `q` load put there. `fmov x9, d0` reads the
    /// word back.
    @Test func fmovIntoASIMDRegisterForgetsTheHighWord() {
        var evaluator = ThunkTypeEvaluator(environment: environment, instructions: sequence([
            .addImmediate(destination: .stackPointer, source: .stackPointer, addend: -0x30),
            .loadSIMDRegistersFromMemory(destinations: [simd(0)], base: register(0), displacement: 0, wordsPerRegister: 2),
            .moveImmediate(destination: register(8), value: 0x2A),
            .moveLowSIMDWord(destination: simd(0), source: register(8)),
            .storeSIMDRegistersToMemory(sources: [simd(0)], base: .stackPointer, displacement: 0, wordsPerRegister: 2),
            .loadPairFromMemory(first: register(19), second: register(20), base: .stackPointer, displacement: 0, adjustsBase: false),
            .moveLowSIMDWord(destination: register(9), source: simd(0)),
            .returnFromFunction,
        ]))
        _ = evaluator.run(policy: .assumeConditionFalse)
        #expect(evaluator.value(of: register(19)) == .immediate(0x2A), "x8 lands in word 0")
        #expect(evaluator.value(of: register(20)) == nil, "writing d0 leaves nothing of the q load's word 1")
        #expect(evaluator.value(of: register(9)) == .immediate(0x2A), "fmov x9, d0 reads word 0 back")
    }

    // MARK: - Frameless callees: the machine outliner's helpers

    private static let argumentSettingHelper: UInt64 = 0xC000
    private static let argumentSettingTailHelper: UInt64 = 0xC100
    private static let stackStoringHelper: UInt64 = 0xC200
    private static let framedHelper: UInt64 = 0xC300
    private static let availabilityCheckHelper: UInt64 = 0xC400
    private static let platformVersionCheck: UInt64 = 0xC500
    private static let descriptorSlotPage: UInt64 = 0x7700_0000
    private static let descriptorSlot: UInt64 = 0x7700_09B0
    private static let opaqueDescriptor: UInt64 = 0x7800_0040

    /// The outlined helpers ControlCenter (macOS 27.2) carries, transcribed.
    private var outlinedHelperEnvironment: TabledEnvironment {
        var environment = environment
        // `0x1005c40d4`: sets the accessor's arguments for its caller.
        environment.functionsByAddress[Self.argumentSettingHelper] = sequence([
            .moveImmediate(destination: register(0), value: 0xFF),
            .moveRegister(destination: register(1), source: register(20)),
            .moveRegister(destination: register(2), source: register(21)),
            .returnFromFunction,
        ], startingAt: Self.argumentSettingHelper)
        // Two frameless helpers chained by a tail call: what the outer one
        // leaves is what the inner one did.
        environment.functionsByAddress[Self.argumentSettingTailHelper] = sequence([
            .moveImmediate(destination: register(0), value: 0xFF),
            .moveRegister(destination: register(1), source: register(20)),
            .branch(target: Self.argumentSettingTailHelper + 0x80),
        ], startingAt: Self.argumentSettingTailHelper)
        environment.functionsByAddress[Self.argumentSettingTailHelper + 0x80] = sequence([
            .moveRegister(destination: register(2), source: register(21)),
            .returnFromFunction,
        ], startingAt: Self.argumentSettingTailHelper + 0x80)
        // `0x10000d694`: writes the caller's argument buffer and puts the
        // descriptor in `x16`.
        environment.functionsByAddress[Self.stackStoringHelper] = sequence([
            .loadSIMDRegistersFromMemory(destinations: [simd(0)], base: .stackPointer, displacement: 0, wordsPerRegister: 2),
            .storeSIMDRegistersToMemory(sources: [simd(0)], base: .stackPointer, displacement: 0x10, wordsPerRegister: 1),
            .storeToMemory(source: register(19), base: .stackPointer, displacement: 0x18),
            .materializePageAddress(destination: register(16), pageBaseAddress: Self.descriptorSlotPage),
            .loadFromMemory(destination: register(16), base: register(16), displacement: Int64(Self.descriptorSlot - Self.descriptorSlotPage)),
            .moveImmediate(destination: register(17), value: 0xBDD1),
            .signOrAuthenticatePointer(register: register(16)),
            .returnFromFunction,
        ], startingAt: Self.stackStoringHelper)
        environment.pointers[Self.descriptorSlot] = Self.opaqueDescriptor
        // The argument-setting helper with a frame of its own: an ordinary
        // function, which AAPCS64 lets clobber `x0`–`x17`.
        environment.functionsByAddress[Self.framedHelper] = sequence([
            .storePairToMemory(first: register(29), second: register(30), base: .stackPointer, displacement: -0x10, adjustsBase: true),
            .addImmediate(destination: register(29), source: .stackPointer, addend: 0),
            .moveImmediate(destination: register(0), value: 0xFF),
            .moveRegister(destination: register(1), source: register(20)),
            .moveRegister(destination: register(2), source: register(21)),
            .loadPairFromMemory(first: register(29), second: register(30), base: .stackPointer, displacement: 0x10, adjustsBase: true),
            .returnFromFunction,
        ], startingAt: Self.framedHelper)
        // `0x10000d750`: the version check's four arguments, the arm64e
        // return-address check, then a tail call to the check itself.
        let checkHelperTail = Self.availabilityCheckHelper + 7 * 4
        environment.functionsByAddress[Self.availabilityCheckHelper] = sequence([
            .moveImmediate(destination: register(0), value: 1),
            .moveImmediate(destination: register(1), value: 0x1A),
            .moveImmediate(destination: register(2), value: 0),
            .moveImmediate(destination: register(3), value: 0),
            .unmodelled(writtenRegisters: [register(16)]), // eor x16, x30, x30, lsl #1
            .conditionalBranchNotModelled(target: checkHelperTail), // tbz x16, #62
            .trap,
            .branch(target: Self.platformVersionCheck),
        ], startingAt: Self.availabilityCheckHelper)
        // Decodable on purpose: if it were followed, its `x0 = 1` would
        // decide the split.
        environment.functionsByAddress[Self.platformVersionCheck] = sequence([
            .moveImmediate(destination: register(0), value: 1),
            .returnFromFunction,
        ], startingAt: Self.platformVersionCheck)
        return environment
    }

    /// A helper that never touches the stack pointer runs in its caller's
    /// frame — the outliner moved the caller's own instructions into it — so
    /// the registers it sets are the caller's afterwards, including through
    /// a tail call into a second such helper.
    @Test func framelessHelperKeepsTheRegistersItSets() {
        for helper in [Self.argumentSettingHelper, Self.argumentSettingTailHelper] {
            var evaluator = ThunkTypeEvaluator(environment: outlinedHelperEnvironment, instructions: sequence([
                .loadPairFromMemory(first: register(20), second: register(21), base: register(0), displacement: 0, adjustsBase: false),
                .call(target: helper),
                .call(target: Self.modifiedContentAccessor),
                .returnFromFunction,
            ]))
            let outcome = evaluator.run(policy: .assumeConditionFalse)
            #expect(
                outcome.result == .bound(accessorAddress: Self.modifiedContentAccessor, typeArguments: [.argument(index: 0), .argument(index: 1)]),
                "helper at \(helper)"
            )
        }
    }

    /// The helper fills the caller's argument buffer — one word from the
    /// `q` register the caller stored, one from a callee-saved register —
    /// and leaves the descriptor in `x16`; all of it is the caller's.
    @Test func framelessHelperKeepsItsStoresIntoTheCallersFrame() {
        var evaluator = ThunkTypeEvaluator(environment: outlinedHelperEnvironment, instructions: sequence([
            .addImmediate(destination: .stackPointer, source: .stackPointer, addend: -0x40),
            .loadFromMemory(destination: register(19), base: register(0), displacement: 0x8),
            .loadSIMDRegistersFromMemory(destinations: [simd(0)], base: register(0), displacement: 0, wordsPerRegister: 2),
            .storeSIMDRegistersToMemory(sources: [simd(0)], base: .stackPointer, displacement: 0, wordsPerRegister: 2),
            .call(target: Self.stackStoringHelper),
            .moveRegister(destination: register(22), source: register(16)),
            .loadPairFromMemory(first: register(1), second: register(2), base: .stackPointer, displacement: 0x10, adjustsBase: false),
            .moveImmediate(destination: register(0), value: 0),
            .call(target: Self.modifiedContentAccessor),
            .addImmediate(destination: .stackPointer, source: .stackPointer, addend: 0x40),
            .returnFromFunction,
        ]))
        let outcome = evaluator.run(policy: .assumeConditionFalse)
        #expect(outcome.result == .bound(accessorAddress: Self.modifiedContentAccessor, typeArguments: [.argument(index: 0), .argument(index: 1)]))
        #expect(evaluator.value(of: register(22)) == .address(Self.opaqueDescriptor))
    }

    /// A helper that opens a frame is an ordinary callee: whatever it set in
    /// `x0`–`x17` is gone afterwards, and the caller's callee-saved
    /// registers are its own again.
    @Test func helperThatOpensAFrameStillClobbersCallerSavedRegisters() {
        var evaluator = ThunkTypeEvaluator(environment: outlinedHelperEnvironment, instructions: sequence([
            .loadPairFromMemory(first: register(20), second: register(21), base: register(0), displacement: 0, adjustsBase: false),
            .call(target: Self.framedHelper),
            .call(target: Self.modifiedContentAccessor),
            .returnFromFunction,
        ]))
        let outcome = evaluator.run(policy: .assumeConditionFalse)
        #expect(outcome.result == nil)
        #expect(evaluator.value(of: register(20)) == .type(.argument(index: 0)))
        #expect(evaluator.value(of: register(21)) == .type(.argument(index: 1)))
    }

    /// The outlined version check (`mov w0..w3, #imm; b <check>`) taken in
    /// whole: the check is left opaque, so after the helper `w0` is the
    /// check's unknown result — not the platform number the helper set —
    /// and the `cbz` after it is the policy's to decide.
    @Test func framelessHelperTailCallingAnOpaqueTargetLeavesX0Unknown() {
        let notSatisfiedStart: UInt64 = 0x1000 + 7 * 4
        let instructions = sequence([
            .loadPairFromMemory(first: register(20), second: register(21), base: register(0), displacement: 0, adjustsBase: false),
            .call(target: Self.availabilityCheckHelper),
            .branchIfZero(register: register(0), target: notSatisfiedStart),
            .moveRegister(destination: register(1), source: register(20)),
            .moveImmediate(destination: register(0), value: 0),
            .call(target: Self.stateAccessor),
            .returnFromFunction,
            // not satisfied
            .moveRegister(destination: register(1), source: register(21)),
            .moveImmediate(destination: register(0), value: 0),
            .call(target: Self.stateAccessor),
            .returnFromFunction,
        ])
        var fallingThrough = ThunkTypeEvaluator(environment: outlinedHelperEnvironment, instructions: instructions, callTargetsLeftOpaque: [Self.platformVersionCheck])
        let fallThroughOutcome = fallingThrough.run(policy: .assumeConditionFalse)
        #expect(fallThroughOutcome.decidedInstructionIndex == 2)
        #expect(fallThroughOutcome.result == .bound(accessorAddress: Self.stateAccessor, typeArguments: [.argument(index: 0)]))

        var branching = ThunkTypeEvaluator(environment: outlinedHelperEnvironment, instructions: instructions, callTargetsLeftOpaque: [Self.platformVersionCheck])
        let branchOutcome = branching.run(policy: .assumeConditionTrue)
        #expect(branchOutcome.decidedInstructionIndex == 2)
        #expect(branchOutcome.result == .bound(accessorAddress: Self.stateAccessor, typeArguments: [.argument(index: 1)]))
    }

    /// A tail call to a function nothing can name or follow clobbers
    /// `x0`–`x17` like any call: the state the function leaves with must
    /// not claim its outgoing arguments survived.
    @Test func tailCallToAnUnknownTargetForgetsCallerSavedRegisters() {
        var direct = ThunkTypeEvaluator(environment: environment, instructions: sequence([
            .loadPairFromMemory(first: register(1), second: register(20), base: register(0), displacement: 0, adjustsBase: false),
            .branch(target: 0xDEAD_0000),
        ]))
        #expect(direct.run(policy: .assumeConditionFalse).result == nil)
        #expect(direct.value(of: register(1)) == nil)
        #expect(direct.value(of: register(20)) == .type(.argument(index: 1)))

        var throughRegister = ThunkTypeEvaluator(environment: environment, instructions: sequence([
            .loadPairFromMemory(first: register(1), second: register(20), base: register(0), displacement: 0, adjustsBase: false),
            .indirectBranch(register: register(16)),
        ]))
        #expect(throughRegister.run(policy: .assumeConditionFalse).result == nil)
        #expect(throughRegister.value(of: register(1)) == nil)
        #expect(throughRegister.value(of: register(20)) == .type(.argument(index: 1)))
    }

    // MARK: - Frameless callees that never left

    private static let abandoningHelper: UInt64 = 0xD000
    private static let constantMetadata: UInt64 = 0x5500_0000

    /// A thunk that puts a metadata address in `x0`, calls `helper` and
    /// returns: whatever the helper leaves in `x0` is the answer.
    private func constantMetadataThunk(calling helper: UInt64) -> [ThunkInstruction] {
        sequence([
            .materializePageAddress(destination: register(0), pageBaseAddress: Self.constantMetadata),
            .addImmediate(destination: register(0), source: register(0), addend: 0),
            .call(target: helper),
            .returnFromFunction,
        ])
    }

    /// A frameless helper whose run ends partway — at a conditional branch
    /// the analysis cannot model, or at a jump out of the decoded range —
    /// never left, so its state is no state the caller is ever in: the
    /// caller falls back to the AAPCS64 rule and `x0` is unknown, never the
    /// metadata address the caller put there before the call.
    @Test func framelessHelperThatNeverLeftIsNotTakenInWhole() {
        let helperEnd = Self.abandoningHelper + 3 * 4
        let unmodelledBranch = sequence([
            .moveRegister(destination: register(1), source: register(20)),
            .conditionalBranchNotModelled(target: helperEnd), // tbnz w8, #0, L
            .moveRegister(destination: register(2), source: register(21)),
            .returnFromFunction, // L
        ], startingAt: Self.abandoningHelper)
        let jumpOutOfRange = sequence([
            .moveRegister(destination: register(1), source: register(20)),
            .moveImmediate(destination: register(8), value: 0),
            .branchIfZero(register: register(8), target: 0xDEAD_0000),
            .returnFromFunction,
        ], startingAt: Self.abandoningHelper)
        for (shape, helper) in [("unmodelled conditional branch", unmodelledBranch), ("jump out of range", jumpOutOfRange)] {
            var environment = environment
            environment.functionsByAddress[Self.abandoningHelper] = helper
            for policy in [ThunkTypeEvaluator.BranchPolicy.assumeConditionFalse, .assumeConditionTrue] {
                var evaluator = ThunkTypeEvaluator(environment: environment, instructions: constantMetadataThunk(calling: Self.abandoningHelper))
                let outcome = evaluator.run(policy: policy)
                #expect(outcome.result == nil, "\(shape), \(policy)")
                #expect(evaluator.value(of: register(0)) == .unreadCallResult(callNumber: 1), "\(shape), \(policy)")
            }
        }
    }

    /// The probe-or-trap helper (`ldr x8, [x22]; cbz x8, Ltrap; …; Ltrap:
    /// …; brk`): a policy that sends the `cbz` into the trap took a path no
    /// running program completes, so the helper is run the other way and
    /// the run that returned is the one taken in whole — the accessor after
    /// it reads `x20`, never the `x21` the trap path set.
    @Test func framelessHelperRunIntoATrapIsTakenTheOtherWay() {
        let trapPath = Self.abandoningHelper + 4 * 4
        var environment = environment
        environment.functionsByAddress[Self.abandoningHelper] = sequence([
            .loadFromMemory(destination: register(8), base: register(22), displacement: 0),
            .branchIfZero(register: register(8), target: trapPath),
            .moveRegister(destination: register(1), source: register(20)),
            .returnFromFunction,
            // Ltrap
            .moveRegister(destination: register(1), source: register(21)),
            .trap,
        ], startingAt: Self.abandoningHelper)
        let thunk = sequence([
            .loadPairFromMemory(first: register(20), second: register(21), base: register(0), displacement: 0, adjustsBase: false),
            .call(target: Self.abandoningHelper),
            .moveImmediate(destination: register(0), value: 0),
            .call(target: Self.stateAccessor),
            .returnFromFunction,
        ])
        for policy in [ThunkTypeEvaluator.BranchPolicy.assumeConditionFalse, .assumeConditionTrue] {
            var evaluator = ThunkTypeEvaluator(environment: environment, instructions: thunk)
            #expect(evaluator.run(policy: policy).result == .bound(accessorAddress: Self.stateAccessor, typeArguments: [.argument(index: 0)]), "\(policy)")
        }
    }

    /// When neither direction leaves the helper, nothing of it is taken:
    /// `x0`–`x17` are forgotten, the caller's callee-saved registers are its
    /// own, a register the helper set past them is not the caller's, and
    /// the helper's store into the caller's frame is not brought back.
    @Test func framelessHelperThatLeavesNeitherWayFallsBackToAAPCS() {
        let helperBase = Self.abandoningHelper
        let helperReturn = helperBase + 8 * 4
        let trapPath = helperBase + 9 * 4
        var environment = environment
        environment.functionsByAddress[helperBase] = sequence([
            .moveRegister(destination: register(1), source: register(20)),
            .storeToMemory(source: register(20), base: .stackPointer, displacement: 0x10),
            .moveRegister(destination: register(23), source: register(21)),
            .moveRegister(destination: register(20), source: register(21)),
            .loadFromMemory(destination: register(8), base: register(22), displacement: 0),
            .branchIfZero(register: register(8), target: trapPath),
            .conditionalBranchNotModelled(target: helperReturn), // tbnz w9, #0, Lreturn
            .moveRegister(destination: register(2), source: register(21)),
            .returnFromFunction, // Lreturn
            .trap, // Ltrap
        ], startingAt: helperBase)
        for (description, tail) in [
            ("an accessor reading x1", [ThunkOperation.moveImmediate(destination: register(0), value: 0), .call(target: Self.stateAccessor), .returnFromFunction]),
            ("an accessor reading the stored slot", [
                .loadFromMemory(destination: register(1), base: .stackPointer, displacement: 0x10),
                .moveImmediate(destination: register(0), value: 0),
                .call(target: Self.stateAccessor),
                .returnFromFunction,
            ]),
        ] {
            let thunk = sequence([
                .addImmediate(destination: .stackPointer, source: .stackPointer, addend: -0x40),
                .loadPairFromMemory(first: register(20), second: register(21), base: register(0), displacement: 0, adjustsBase: false),
                .call(target: helperBase),
            ] + tail)
            for policy in [ThunkTypeEvaluator.BranchPolicy.assumeConditionFalse, .assumeConditionTrue] {
                var evaluator = ThunkTypeEvaluator(environment: environment, instructions: thunk)
                let outcome = evaluator.run(policy: policy)
                #expect(outcome.result == nil, "\(description), \(policy)")
                #expect(evaluator.value(of: register(20)) == .type(.argument(index: 0)), "\(description), \(policy)")
                #expect(evaluator.value(of: register(21)) == .type(.argument(index: 1)), "\(description), \(policy)")
                #expect(evaluator.value(of: register(23)) == nil, "\(description), \(policy)")
            }
        }
    }

    // MARK: - Opaque type metadata

    /// `View.staticAllowsWindowActivationEvents`' opaque type descriptor, as
    /// ControlCenter (macOS 27.2) binds it: `<Self: View>`, one type and one
    /// witness table.
    private static let windowActivationDescriptorName = "_$s7SwiftUI4ViewPAAE34staticAllowsWindowActivationEventsQryFQOMQ"
    /// `View.glassEffect(_:in:)`'s, as the `-Osize` probe binds it:
    /// `<Self: View, S: Shape>`, two types and two witness tables.
    private static let glassEffectDescriptorName = "_$s7SwiftUI4ViewPAAE11glassEffect_2inQrAA5GlassV_qd__tAA5ShapeRd__lFQOMQ"
    private static let windowActivationDescriptorSlot: UInt64 = 0x7700_0960
    private static let glassEffectDescriptorSlot: UInt64 = 0x7700_0270
    /// An opaque type descriptor of the image's own, of a non-generic
    /// declaration (a struct's `body`).
    private static let localOpaqueDescriptor: UInt64 = 0x7900_0080
    /// A descriptor address the environment cannot read.
    private static let unreadableOpaqueDescriptor: UInt64 = 0x7900_0100
    /// A descriptor whose key arguments interleave types and witness tables.
    private static let interleavedOpaqueDescriptor: UInt64 = 0x7900_0180

    private var opaqueTypeEnvironment: TabledEnvironment {
        var environment = outlinedHelperEnvironment
        environment.slotSymbolNames[Self.windowActivationDescriptorSlot] = Self.windowActivationDescriptorName
        environment.slotSymbolNames[Self.glassEffectDescriptorSlot] = Self.glassEffectDescriptorName
        environment.boundOpaqueTypeDescriptorNamesBySlot[Self.windowActivationDescriptorSlot] = Self.windowActivationDescriptorName
        environment.boundOpaqueTypeDescriptorNamesBySlot[Self.glassEffectDescriptorSlot] = Self.glassEffectDescriptorName
        environment.opaqueTypeDescriptorArgumentSlots = [
            .boundSymbol(name: Self.windowActivationDescriptorName): [.type, .witnessTable],
            .boundSymbol(name: Self.glassEffectDescriptorName): [.type, .type, .witnessTable, .witnessTable],
            .address(Self.localOpaqueDescriptor): [],
            .address(Self.opaqueDescriptor): [.type, .witnessTable],
            .address(Self.interleavedOpaqueDescriptor): [.type, .witnessTable, .type, .witnessTable],
        ]
        return environment
    }

    private func evaluatedWithOpaqueTypes(_ instructions: [ThunkInstruction]) -> ThunkTypeExpression? {
        var evaluator = ThunkTypeEvaluator(environment: opaqueTypeEnvironment, instructions: instructions)
        return evaluator.run(policy: .assumeConditionFalse).result
    }

    /// `swift_getOpaqueTypeMetadata2(request, arguments, descriptor, index)`
    /// yields the `index`-th opaque type of the descriptor in `x2`: the
    /// ordinal is the immediate in `x3`, and a non-generic declaration's
    /// opaque type takes no arguments.
    @Test func opaqueTypeMetadataCallYieldsAnOpaqueTypeExpression() {
        for ordinal in [0, 1] {
            let result = evaluatedWithOpaqueTypes(sequence([
                .materializePageAddress(destination: register(2), pageBaseAddress: Self.localOpaqueDescriptor & ~0xFFF),
                .addImmediate(destination: register(2), source: register(2), addend: Int64(Self.localOpaqueDescriptor & 0xFFF)),
                .moveImmediate(destination: register(0), value: 0),
                .moveImmediate(destination: register(3), value: Int64(ordinal)),
                .call(target: Self.opaqueTypeMetadataFunction),
                .returnFromFunction,
            ]))
            #expect(result == .opaqueType(descriptor: .address(Self.localOpaqueDescriptor), ordinal: ordinal, typeArguments: []), "ordinal \(ordinal)")
        }
    }

    /// A GOT slot that binds by name to another image's descriptor holds no
    /// address in the file; the name is what the evaluator keeps. It is not
    /// zero — a `cbz` on it is decided, not handed to the policy.
    @Test func descriptorBoundByNameIsKeptAsABoundSymbol() {
        let afterBranch: UInt64 = 0x1000 + 4 * 4
        var loading = ThunkTypeEvaluator(environment: opaqueTypeEnvironment, instructions: sequence([
            .materializePageAddress(destination: register(16), pageBaseAddress: Self.descriptorSlotPage),
            .loadFromMemory(destination: register(16), base: register(16), displacement: Int64(Self.windowActivationDescriptorSlot - Self.descriptorSlotPage)),
            .branchIfZero(register: register(16), target: afterBranch),
            .moveRegister(destination: register(2), source: register(16)),
            .returnFromFunction,
        ]))
        let loadingOutcome = loading.run(policy: .assumeConditionTrue)
        #expect(loading.value(of: register(2)) == .boundSymbol(Self.windowActivationDescriptorName))
        #expect(loadingOutcome.decidedInstructionIndex == nil, "a bound symbol is never zero")
        #expect(loadingOutcome.result == nil, "a bound symbol is no type")

        let result = evaluatedWithOpaqueTypes(sequence([
            .materializePageAddress(destination: register(2), pageBaseAddress: Self.descriptorSlotPage),
            .loadFromMemory(destination: register(2), base: register(2), displacement: Int64(Self.windowActivationDescriptorSlot - Self.descriptorSlotPage)),
            .moveRegister(destination: register(1), source: register(0)),
            .moveImmediate(destination: register(0), value: 0),
            .moveImmediate(destination: register(3), value: 0),
            .call(target: Self.opaqueTypeMetadataFunction),
            .returnFromFunction,
        ]))
        #expect(result == .opaqueType(descriptor: .boundSymbol(name: Self.windowActivationDescriptorName), ordinal: 0, typeArguments: [.argument(index: 0)]))
    }

    /// A GOT slot that binds by name to something the environment classifies
    /// neither as a function nor as an opaque type descriptor — a function no
    /// dependency image exports, a capability flag this analysis does not
    /// know, a data symbol that may be weak and stay null — holds a value
    /// nobody knows. A `cbz` on it is the policy's to decide, so the two
    /// policies take different arms; reading it as a non-zero name would
    /// decide the branch by guessing.
    @Test func aBindTheEnvironmentCannotClassifyIsLeftToThePolicy() {
        let unclassifiedBindsBySlot: [UInt64: String] = [
            0x7700_0A00: "_$s14ThirdPartyKit5ModelVMa",
            0x7700_0A08: "_swift_runtimeSupportsSomeFutureCapability",
            0x7700_0A10: "_NSFoundationVersionNumber",
        ]
        let notTakenStart: UInt64 = 0x1000 + 8 * 4
        for (slot, name) in unclassifiedBindsBySlot {
            var environment = opaqueTypeEnvironment
            environment.slotSymbolNames[slot] = name
            let instructions = sequence([
                .loadPairFromMemory(first: register(20), second: register(21), base: register(0), displacement: 0, adjustsBase: false),
                .materializePageAddress(destination: register(16), pageBaseAddress: Self.descriptorSlotPage),
                .loadFromMemory(destination: register(16), base: register(16), displacement: Int64(slot - Self.descriptorSlotPage)),
                .branchIfZero(register: register(16), target: notTakenStart),
                .moveRegister(destination: register(1), source: register(20)),
                .moveImmediate(destination: register(0), value: 0),
                .call(target: Self.stateAccessor),
                .returnFromFunction,
                // The slot held zero.
                .moveRegister(destination: register(1), source: register(21)),
                .moveImmediate(destination: register(0), value: 0),
                .call(target: Self.stateAccessor),
                .returnFromFunction,
            ])
            var fallingThrough = ThunkTypeEvaluator(environment: environment, instructions: instructions)
            let fallThroughOutcome = fallingThrough.run(policy: .assumeConditionFalse)
            #expect(fallThroughOutcome.decidedInstructionIndex == 3, "\(name)")
            #expect(fallThroughOutcome.result == .bound(accessorAddress: Self.stateAccessor, typeArguments: [.argument(index: 0)]), "\(name)")

            var branching = ThunkTypeEvaluator(environment: environment, instructions: instructions)
            let branchOutcome = branching.run(policy: .assumeConditionTrue)
            #expect(branchOutcome.decidedInstructionIndex == 3, "\(name)")
            #expect(branchOutcome.result == .bound(accessorAddress: Self.stateAccessor, typeArguments: [.argument(index: 1)]), "\(name)")
        }
    }

    /// The arguments live in a buffer on the stack `x1` points at. Two
    /// shapes, both measured: ControlCenter's thunk `0x10000a46c`, whose
    /// outlined helper `0x10000d694` fills the buffer from a `q` register and
    /// a callee-saved register and leaves the descriptor in `x16`; and the
    /// `-Osize` probe's `stp` pairs with `x1 = sp`.
    @Test func argumentsComeFromTheStackBufferX1PointsAt() {
        let controlCenterResult = evaluatedWithOpaqueTypes(sequence([
            .addImmediate(destination: .stackPointer, source: .stackPointer, addend: -0x40),
            .loadFromMemory(destination: register(19), base: register(0), displacement: 0x8),
            .loadSIMDRegistersFromMemory(destinations: [simd(0)], base: register(0), displacement: 0, wordsPerRegister: 2),
            .storeSIMDRegistersToMemory(sources: [simd(0)], base: .stackPointer, displacement: 0, wordsPerRegister: 2),
            .call(target: Self.stackStoringHelper),
            .moveRegister(destination: register(2), source: register(16)),
            .addImmediate(destination: register(1), source: .stackPointer, addend: 0x10),
            .moveImmediate(destination: register(0), value: 0),
            .moveImmediate(destination: register(3), value: 0),
            .call(target: Self.opaqueTypeMetadataFunction),
            .addImmediate(destination: .stackPointer, source: .stackPointer, addend: 0x40),
            .returnFromFunction,
        ]))
        #expect(controlCenterResult == .opaqueType(descriptor: .address(Self.opaqueDescriptor), ordinal: 0, typeArguments: [.argument(index: 0)]))

        let probeResult = evaluatedWithOpaqueTypes(sequence([
            .addImmediate(destination: .stackPointer, source: .stackPointer, addend: -0x40),
            .loadPairFromMemory(first: register(19), second: register(20), base: register(0), displacement: 0, adjustsBase: false),
            .loadPairFromMemory(first: register(21), second: register(22), base: register(0), displacement: 0x10, adjustsBase: false),
            .storePairToMemory(first: register(19), second: register(20), base: .stackPointer, displacement: 0, adjustsBase: false),
            .storePairToMemory(first: register(21), second: register(22), base: .stackPointer, displacement: 0x10, adjustsBase: false),
            .materializePageAddress(destination: register(2), pageBaseAddress: Self.descriptorSlotPage),
            .loadFromMemory(destination: register(2), base: register(2), displacement: Int64(Self.glassEffectDescriptorSlot - Self.descriptorSlotPage)),
            .addImmediate(destination: register(1), source: .stackPointer, addend: 0),
            .moveImmediate(destination: register(0), value: 0),
            .moveImmediate(destination: register(3), value: 0),
            .call(target: Self.opaqueTypeMetadataFunction),
            .addImmediate(destination: .stackPointer, source: .stackPointer, addend: 0x40),
            .returnFromFunction,
        ]))
        #expect(probeResult == .opaqueType(
            descriptor: .boundSymbol(name: Self.glassEffectDescriptorName),
            ordinal: 0,
            typeArguments: [.argument(index: 0), .argument(index: 1)]
        ))
    }

    /// A thunk that hands its own argument buffer on: the `i`-th word of it
    /// is the thunk's `i`-th argument.
    @Test func argumentsComeFromTheThunksOwnBuffer() {
        let result = evaluatedWithOpaqueTypes(sequence([
            .materializePageAddress(destination: register(2), pageBaseAddress: Self.descriptorSlotPage),
            .loadFromMemory(destination: register(2), base: register(2), displacement: Int64(Self.glassEffectDescriptorSlot - Self.descriptorSlotPage)),
            .moveRegister(destination: register(1), source: register(0)),
            .moveImmediate(destination: register(0), value: 0),
            .moveImmediate(destination: register(3), value: 0),
            .branch(target: Self.opaqueTypeMetadataFunction),
        ]))
        #expect(result == .opaqueType(
            descriptor: .boundSymbol(name: Self.glassEffectDescriptorName),
            ordinal: 0,
            typeArguments: [.argument(index: 0), .argument(index: 1)]
        ))
    }

    /// Only the type slots name anything; a witness-table slot is dropped
    /// whatever its word holds — here nothing at all.
    @Test func witnessTableSlotsAreDroppedFromTheArguments() {
        let result = evaluatedWithOpaqueTypes(sequence([
            .addImmediate(destination: .stackPointer, source: .stackPointer, addend: -0x40),
            .loadPairFromMemory(first: register(19), second: register(20), base: register(0), displacement: 0, adjustsBase: false),
            .storeToMemory(source: register(19), base: .stackPointer, displacement: 0),
            .storeToMemory(source: register(20), base: .stackPointer, displacement: 0x10),
            .materializePageAddress(destination: register(2), pageBaseAddress: Self.interleavedOpaqueDescriptor & ~0xFFF),
            .addImmediate(destination: register(2), source: register(2), addend: Int64(Self.interleavedOpaqueDescriptor & 0xFFF)),
            .addImmediate(destination: register(1), source: .stackPointer, addend: 0),
            .moveImmediate(destination: register(0), value: 0),
            .moveImmediate(destination: register(3), value: 0),
            .call(target: Self.opaqueTypeMetadataFunction),
            .addImmediate(destination: .stackPointer, source: .stackPointer, addend: 0x40),
            .returnFromFunction,
        ]))
        #expect(result == .opaqueType(
            descriptor: .address(Self.interleavedOpaqueDescriptor),
            ordinal: 0,
            typeArguments: [.argument(index: 0), .argument(index: 1)]
        ))
    }

    /// Every way the call cannot be read leaves the result unknown, never a
    /// partial type: a descriptor the environment cannot read, a descriptor
    /// register holding nothing known, an ordinal that is no immediate, and a
    /// type slot whose word is unknown.
    @Test func unreadableDescriptorLeavesTheResultUnknown() {
        func call(descriptor: [ThunkOperation], ordinal: ThunkOperation, buffer: ThunkOperation) -> ThunkTypeExpression? {
            evaluatedWithOpaqueTypes(sequence(descriptor + [
                buffer,
                .moveImmediate(destination: register(0), value: 0),
                ordinal,
                .call(target: Self.opaqueTypeMetadataFunction),
                .returnFromFunction,
            ]))
        }
        let localDescriptor: [ThunkOperation] = [
            .materializePageAddress(destination: register(2), pageBaseAddress: Self.opaqueDescriptor & ~0xFFF),
            .addImmediate(destination: register(2), source: register(2), addend: Int64(Self.opaqueDescriptor & 0xFFF)),
        ]
        let ownBuffer = ThunkOperation.moveRegister(destination: register(1), source: register(0))
        let zeroOrdinal = ThunkOperation.moveImmediate(destination: register(3), value: 0)

        // The premise: the same call with everything readable is named.
        #expect(call(descriptor: localDescriptor, ordinal: zeroOrdinal, buffer: ownBuffer) != nil)

        let unreadableDescriptor: [ThunkOperation] = [
            .materializePageAddress(destination: register(2), pageBaseAddress: Self.unreadableOpaqueDescriptor & ~0xFFF),
            .addImmediate(destination: register(2), source: register(2), addend: Int64(Self.unreadableOpaqueDescriptor & 0xFFF)),
        ]
        #expect(call(descriptor: unreadableDescriptor, ordinal: zeroOrdinal, buffer: ownBuffer) == nil, "unreadable descriptor")
        #expect(call(descriptor: [.unmodelled(writtenRegisters: [register(2)])], ordinal: zeroOrdinal, buffer: ownBuffer) == nil, "unknown descriptor register")
        #expect(call(descriptor: localDescriptor, ordinal: .unmodelled(writtenRegisters: [register(3)]), buffer: ownBuffer) == nil, "unknown ordinal")
        #expect(call(descriptor: localDescriptor, ordinal: zeroOrdinal, buffer: .unmodelled(writtenRegisters: [register(1)])) == nil, "unknown buffer")
        #expect(
            call(descriptor: localDescriptor, ordinal: zeroOrdinal, buffer: .addImmediate(destination: register(1), source: .stackPointer, addend: 0)) == nil,
            "a type slot whose stack word was never written"
        )
    }

    // MARK: - The field-record shape: cached or constructed

    /// `Drag.LazyItem<A>.state`'s thunk: a cache probe whose warm path returns
    /// the cached (unknown) value and whose cold path builds
    /// `Mutex<LazyItem<A>.State>`. Read through the analyzer, which evaluates
    /// the cold path once the warm one answers nothing.
    @Test func readsTheColdPathOfACacheProbe() throws {
        let coldStart: UInt64 = 0x1000 + 5 * 4
        var instructions = sequence([
            .materializePageAddress(destination: register(8), pageBaseAddress: 0x4000_0000),
            .loadFromMemory(destination: register(8), base: register(8), displacement: 0x10),
            .branchIfZero(register: register(8), target: coldStart),
            .moveRegister(destination: register(0), source: register(8)),
            .returnFromFunction,
        ])
        instructions += sequence([
            .loadPairFromMemory(first: register(1), second: register(2), base: register(0), displacement: 0, adjustsBase: false),
            .moveImmediate(destination: register(0), value: 255),
            .call(target: Self.stateAccessor),
            .moveRegister(destination: register(1), source: register(0)),
            .moveImmediate(destination: register(0), value: 0),
            .call(target: Self.mutexAccessor),
            .returnFromFunction,
        ], startingAt: coldStart)

        let program = AccessorThunkAnalyzer.analyze(instructions: instructions, environment: environment)
        #expect(program.availabilityCheck == nil)
        #expect(program.limitations.isEmpty, "\(program.limitations)")
        let candidate = try #require(program.candidates.first)
        #expect(candidate.condition == .unconditional)
        #expect(candidate.reference == .constructed(.bound(
            accessorAddress: Self.mutexAccessor,
            typeArguments: [.bound(accessorAddress: Self.stateAccessor, typeArguments: [.argument(index: 0)])]
        )))
    }

    /// A thunk that returns a constant metadata address (the
    /// `_swift_runtimeSupportsNoncopyableTypes` probe shape) yields that
    /// metadata.
    @Test func readsAConstantMetadataReturn() throws {
        let program = AccessorThunkAnalyzer.analyze(instructions: sequence([
            .materializePageAddress(destination: register(8), pageBaseAddress: 0x4000_0000),
            .loadFromMemory(destination: register(8), base: register(8), displacement: 0x20),
            .branchIfZero(register: register(8), target: 0x1000 + 6 * 4),
            .materializePageAddress(destination: register(8), pageBaseAddress: 0x5000_0000),
            .addImmediate(destination: register(0), source: register(8), addend: 0x10),
            .returnFromFunction,
            .moveImmediate(destination: register(0), value: 0),
            .returnFromFunction,
        ]), environment: environment)
        let candidate = try #require(program.candidates.first)
        // A constant address is reported as the `.metadata` reference the
        // first landing introduced, so the two readings stay one to a caller.
        #expect(candidate.reference == .metadata(address: 0x5000_0010))
    }

    /// `__swift_instantiateConcreteTypeFromMangledNameV2`: the type is
    /// whatever the mangled name the thunk points at spells.
    @Test func readsAMangledNameInstantiation() throws {
        let program = AccessorThunkAnalyzer.analyze(instructions: sequence([
            .materializePageAddress(destination: register(0), pageBaseAddress: 0x6000_0000),
            .addImmediate(destination: register(0), source: register(0), addend: 0x100),
            .materializePageAddress(destination: register(1), pageBaseAddress: 0x7000_0000),
            .addImmediate(destination: register(1), source: register(1), addend: 0x200),
            .call(target: Self.mangledNameInstantiation),
            .returnFromFunction,
        ]), environment: environment)
        let candidate = try #require(program.candidates.first)
        #expect(candidate.reference == .constructed(.instantiatedFromMangledName(argumentAddresses: [0x6000_0100, 0x7000_0200])))
    }

    // MARK: - Data symbols bound by name

    private static let dataSymbolSlotPage: UInt64 = 0x7A00_0000
    /// A GOT slot binding to `Swift.Int`'s metadata symbol, the address
    /// point itself.
    private static let intMetadataSlot: UInt64 = 0x7A00_00B0
    /// A GOT slot binding to the runtime's full metadata record of `()`,
    /// whose address point is 8 bytes in (Paste's `ldr x8, [GOT $sytN];
    /// add x1, x8, #8`).
    private static let emptyTupleMetadataSlot: UInt64 = 0x7A00_00B8
    /// A GOT slot binding to a name the environment classifies as no data
    /// symbol at all.
    private static let unclassifiedDataSlot: UInt64 = 0x7A00_00C0
    private static let intMetadataSymbol = ThunkBoundDataSymbol(name: "_$sSiN", kind: .typeMetadata)
    private static let emptyTupleMetadataSymbol = ThunkBoundDataSymbol(name: "_$sytN", kind: .fullTypeMetadata)

    private var dataSymbolEnvironment: TabledEnvironment {
        var environment = environment
        environment.slotSymbolNames[Self.intMetadataSlot] = Self.intMetadataSymbol.name
        environment.slotSymbolNames[Self.emptyTupleMetadataSlot] = Self.emptyTupleMetadataSymbol.name
        environment.slotSymbolNames[Self.unclassifiedDataSlot] = "_NSFoundationVersionNumber"
        environment.boundDataSymbolsBySlot = [
            Self.intMetadataSlot: Self.intMetadataSymbol,
            Self.emptyTupleMetadataSlot: Self.emptyTupleMetadataSymbol,
        ]
        return environment
    }

    /// Loads the slot into `x9`, adds each of `addends` in turn into `x1`,
    /// and calls `Mutex`'s accessor with it — or, with no addend, moves the
    /// loaded word over unchanged.
    private func mutexOfDataSymbol(inSlotAt slot: UInt64, addends: [Int64]) -> [ThunkInstruction] {
        var operations: [ThunkOperation] = [
            .materializePageAddress(destination: register(9), pageBaseAddress: Self.dataSymbolSlotPage),
            .loadFromMemory(destination: register(9), base: register(9), displacement: Int64(slot - Self.dataSymbolSlotPage)),
        ]
        if addends.isEmpty {
            operations.append(.moveRegister(destination: register(1), source: register(9)))
        } else {
            operations.append(.addImmediate(destination: register(1), source: register(9), addend: addends[0]))
            for addend in addends.dropFirst() {
                operations.append(.addImmediate(destination: register(1), source: register(1), addend: addend))
            }
        }
        operations += [
            .moveImmediate(destination: register(0), value: 0),
            .call(target: Self.mutexAccessor),
            .returnFromFunction,
        ]
        return sequence(operations)
    }

    private func evaluatedWithDataSymbols(_ instructions: [ThunkInstruction]) -> ThunkTypeExpression? {
        var evaluator = ThunkTypeEvaluator(environment: dataSymbolEnvironment, instructions: instructions)
        return evaluator.run(policy: .assumeConditionFalse).result
    }

    /// A slot that binds to a nominal type's metadata symbol (`$sSiN`) holds
    /// that type's metadata at its address point: loaded as it is, it names
    /// the type — passed to an accessor, or returned.
    @Test func boundTypeMetadataSymbolNamesItsType() {
        var loading = ThunkTypeEvaluator(environment: dataSymbolEnvironment, instructions: sequence([
            .materializePageAddress(destination: register(9), pageBaseAddress: Self.dataSymbolSlotPage),
            .loadFromMemory(destination: register(0), base: register(9), displacement: Int64(Self.intMetadataSlot - Self.dataSymbolSlotPage)),
            .returnFromFunction,
        ]))
        let returned = loading.run(policy: .assumeConditionFalse)
        #expect(loading.value(of: register(0)) == .boundDataSymbol(Self.intMetadataSymbol, addend: 0))
        #expect(returned.result == .namedByMetadataSymbol(symbolName: "_$sSiN"))

        #expect(evaluatedWithDataSymbols(mutexOfDataSymbol(inSlotAt: Self.intMetadataSlot, addends: [])) == .bound(
            accessorAddress: Self.mutexAccessor,
            typeArguments: [.namedByMetadataSymbol(symbolName: "_$sSiN")]
        ))
    }

    /// The runtime's own metadata records (`$sytN`) are full metadata: the
    /// symbol is the value witness table pointer, and the metadata a call
    /// takes is 8 bytes in. Only that sum names the type — the symbol
    /// itself, or any other offset, is a word nobody can name.
    @Test func fullMetadataSymbolNamesItsTypeOnlyAtPlusEight() {
        let mutexOfVoid = ThunkTypeExpression.bound(
            accessorAddress: Self.mutexAccessor,
            typeArguments: [.namedByMetadataSymbol(symbolName: "_$sytN")]
        )
        #expect(evaluatedWithDataSymbols(mutexOfDataSymbol(inSlotAt: Self.emptyTupleMetadataSlot, addends: [8])) == mutexOfVoid)
        #expect(evaluatedWithDataSymbols(mutexOfDataSymbol(inSlotAt: Self.emptyTupleMetadataSlot, addends: [4, 4])) == mutexOfVoid, "two adds accumulate")
        #expect(evaluatedWithDataSymbols(mutexOfDataSymbol(inSlotAt: Self.emptyTupleMetadataSlot, addends: [])) == nil, "the full metadata record itself")
        #expect(evaluatedWithDataSymbols(mutexOfDataSymbol(inSlotAt: Self.emptyTupleMetadataSlot, addends: [16])) == nil)
        #expect(evaluatedWithDataSymbols(mutexOfDataSymbol(inSlotAt: Self.emptyTupleMetadataSlot, addends: [8, -8])) == nil)
    }

    /// A nominal type's metadata symbol is the address point already; 8
    /// bytes past it is the middle of the record.
    @Test func nominalMetadataSymbolAtPlusEightIsUnknown() {
        #expect(evaluatedWithDataSymbols(mutexOfDataSymbol(inSlotAt: Self.intMetadataSlot, addends: [8])) == nil)
        #expect(evaluatedWithDataSymbols(mutexOfDataSymbol(inSlotAt: Self.intMetadataSlot, addends: [-8])) == nil)
    }

    /// A bind the environment classifies as no data symbol loads as nothing
    /// known, as before: no type, no value.
    @Test func unclassifiedBindStaysUnknown() {
        var loading = ThunkTypeEvaluator(environment: dataSymbolEnvironment, instructions: sequence([
            .materializePageAddress(destination: register(9), pageBaseAddress: Self.dataSymbolSlotPage),
            .loadFromMemory(destination: register(0), base: register(9), displacement: Int64(Self.unclassifiedDataSlot - Self.dataSymbolSlotPage)),
            .returnFromFunction,
        ]))
        let outcome = loading.run(policy: .assumeConditionFalse)
        #expect(loading.value(of: register(0)) == nil)
        #expect(outcome.result == nil)
        #expect(evaluatedWithDataSymbols(mutexOfDataSymbol(inSlotAt: Self.unclassifiedDataSlot, addends: [])) == nil)
        #expect(evaluatedWithDataSymbols(mutexOfDataSymbol(inSlotAt: Self.unclassifiedDataSlot, addends: [8])) == nil)
    }

    /// A data symbol may be weakly imported and null at load time, so a
    /// test on one — the symbol or what was added to it — is the policy's
    /// to decide, as for a bind nobody classified (A106).
    @Test func testOnABoundDataSymbolIsLeftToThePolicy() {
        let notTakenStart: UInt64 = 0x1000 + 9 * 4
        for (slot, addend) in [(Self.intMetadataSlot, Int64(0)), (Self.emptyTupleMetadataSlot, Int64(8))] {
            let instructions = sequence([
                .loadPairFromMemory(first: register(20), second: register(21), base: register(0), displacement: 0, adjustsBase: false),
                .materializePageAddress(destination: register(16), pageBaseAddress: Self.dataSymbolSlotPage),
                .loadFromMemory(destination: register(16), base: register(16), displacement: Int64(slot - Self.dataSymbolSlotPage)),
                .addImmediate(destination: register(16), source: register(16), addend: addend),
                .branchIfZero(register: register(16), target: notTakenStart),
                .moveRegister(destination: register(1), source: register(20)),
                .moveImmediate(destination: register(0), value: 0),
                .call(target: Self.stateAccessor),
                .returnFromFunction,
                // The slot held zero.
                .moveRegister(destination: register(1), source: register(21)),
                .moveImmediate(destination: register(0), value: 0),
                .call(target: Self.stateAccessor),
                .returnFromFunction,
            ])
            var fallingThrough = ThunkTypeEvaluator(environment: dataSymbolEnvironment, instructions: instructions)
            let fallThroughOutcome = fallingThrough.run(policy: .assumeConditionFalse)
            #expect(fallThroughOutcome.decidedInstructionIndex == 4, "slot 0x\(String(slot, radix: 16))")
            #expect(fallThroughOutcome.result == .bound(accessorAddress: Self.stateAccessor, typeArguments: [.argument(index: 0)]))

            var branching = ThunkTypeEvaluator(environment: dataSymbolEnvironment, instructions: instructions)
            let branchOutcome = branching.run(policy: .assumeConditionTrue)
            #expect(branchOutcome.decidedInstructionIndex == 4, "slot 0x\(String(slot, radix: 16))")
            #expect(branchOutcome.result == .bound(accessorAddress: Self.stateAccessor, typeArguments: [.argument(index: 1)]))
        }
    }

    // MARK: - `movk`

    /// `movk` replaces 16 bits of a known immediate and keeps the rest: the
    /// flags word of a function type is built that way (Reveal's
    /// `mov w0, #2; movk w0, #0x6500, lsl #16`), and so is a wide constant
    /// in pieces.
    @Test func movkMergesIntoAKnownImmediate() {
        var flagsWord = ThunkTypeEvaluator(environment: environment, instructions: sequence([
            .moveImmediate(destination: register(0), value: 2),
            .moveImmediateKeepingOtherBits(destination: register(0), value: 0x6500, shift: 16),
            .returnFromFunction,
        ]))
        _ = flagsWord.run(policy: .assumeConditionFalse)
        #expect(flagsWord.value(of: register(0)) == .immediate(0x6500_0002))

        var replacingBits = ThunkTypeEvaluator(environment: environment, instructions: sequence([
            .moveImmediate(destination: register(1), value: -1),
            .moveImmediateKeepingOtherBits(destination: register(1), value: 0x1234, shift: 16),
            .moveImmediateKeepingOtherBits(destination: register(1), value: 0x8000, shift: 48),
            .returnFromFunction,
        ]))
        _ = replacingBits.run(policy: .assumeConditionFalse)
        #expect(replacingBits.value(of: register(1)) == .immediate(Int64(bitPattern: 0x8000_FFFF_1234_FFFF)), "only the replaced bits change")
    }

    /// A register that holds no known immediate has no bits to keep: after
    /// `movk` it is unknown — not the 16 bits alone, and not what it held.
    @Test func movkOnAnUnknownRegisterForgetsIt() {
        var evaluator = ThunkTypeEvaluator(environment: environment, instructions: sequence([
            // x0 holds the argument buffer at entry.
            .moveImmediateKeepingOtherBits(destination: register(0), value: 0x6500, shift: 16),
            .materializePageAddress(destination: register(1), pageBaseAddress: 0x4000),
            .moveImmediateKeepingOtherBits(destination: register(1), value: 0x10, shift: 0),
            // x2 was never written.
            .moveImmediateKeepingOtherBits(destination: register(2), value: 0x4400, shift: 16),
            .returnFromFunction,
        ]))
        _ = evaluator.run(policy: .assumeConditionFalse)
        #expect(evaluator.value(of: register(0)) == nil)
        #expect(evaluator.value(of: register(1)) == nil)
        #expect(evaluator.value(of: register(2)) == nil)
    }

    // MARK: - Function type metadata

    private static let functionTypeMetadata0: UInt64 = 0x2000_0900
    private static let functionTypeMetadata2: UInt64 = 0x2000_0A00
    private static let functionTypeMetadata: UInt64 = 0x2000_0B00
    /// A constant parameter flags array in the image.
    private static let parameterFlagsArray: UInt64 = 0x7B00_0040

    /// `@Sendable` and escaping, no parameters: Paste's `mov w0, #0x44000000`.
    private static let sendableNoParameterFlags: Int64 = 0x4400_0000
    /// Escaping, two parameters.
    private static let escapingTwoParameterFlags: Int64 = 0x0400_0002
    /// Escaping, four parameters.
    private static let escapingFourParameterFlags: Int64 = 0x0400_0004
    /// Escaping, two parameters, with a parameter flags array.
    private static let escapingTwoFlaggedParameterFlags: Int64 = 0x0600_0002

    private var functionTypeEnvironment: TabledEnvironment {
        var environment = dataSymbolEnvironment
        environment.callees[Self.functionTypeMetadata0] = .functionTypeMetadata(.parametersInRegisters(count: 0))
        environment.callees[Self.functionTypeMetadata2] = .functionTypeMetadata(.parametersInRegisters(count: 2))
        environment.callees[Self.functionTypeMetadata] = .functionTypeMetadata(.parameterBuffer)
        // `inout`, then `@autoclosure`; a third word past the two asked for.
        environment.uint32ValuesByAddress[Self.parameterFlagsArray] = [0x1, 0x100, 0xFFFF_FFFF]
        return environment
    }

    private func evaluatedWithFunctionTypes(_ instructions: [ThunkInstruction], environment: TabledEnvironment? = nil) -> ThunkTypeExpression? {
        var evaluator = ThunkTypeEvaluator(environment: environment ?? functionTypeEnvironment, instructions: instructions)
        return evaluator.run(policy: .assumeConditionFalse).result
    }

    /// Loads the slot bound to `$sytN` into `destination` at its address
    /// point: the metadata of `()`.
    private func emptyTupleMetadata(into destination: ThunkRegister) -> [ThunkOperation] {
        [
            .materializePageAddress(destination: register(9), pageBaseAddress: Self.dataSymbolSlotPage),
            .loadFromMemory(destination: register(9), base: register(9), displacement: Int64(Self.emptyTupleMetadataSlot - Self.dataSymbolSlotPage)),
            .addImmediate(destination: destination, source: register(9), addend: 8),
        ]
    }

    /// Loads the slot bound to `$sSiN` into `destination`: `Swift.Int`.
    private func intMetadata(into destination: ThunkRegister) -> [ThunkOperation] {
        [
            .materializePageAddress(destination: register(10), pageBaseAddress: Self.dataSymbolSlotPage),
            .loadFromMemory(destination: destination, base: register(10), displacement: Int64(Self.intMetadataSlot - Self.dataSymbolSlotPage)),
        ]
    }

    /// `swift_getFunctionTypeMetadata0`…`3` take the parameters in `x1`…
    /// and the result in the register after them: Paste's
    /// `add x1, x8, #8; mov w0, #0x44000000; bl swift_getFunctionTypeMetadata0`
    /// is `@Sendable () -> ()`, and two parameters from the argument buffer
    /// with an `Int` result in `x3` read in order.
    @Test func fixedArityEntryReadsParametersFromRegisters() {
        let unit = ThunkTypeExpression.namedByMetadataSymbol(symbolName: "_$sytN")
        let int = ThunkTypeExpression.namedByMetadataSymbol(symbolName: "_$sSiN")

        let noParameters = sequence(emptyTupleMetadata(into: register(1)) + [
            .moveImmediate(destination: register(0), value: Self.sendableNoParameterFlags),
            .call(target: Self.functionTypeMetadata0),
            .returnFromFunction,
        ])
        #expect(evaluatedWithFunctionTypes(noParameters) == .function(ThunkTypeExpression.FunctionType(parameters: [], result: unit, isSendable: true)))

        let twoParameters = sequence([
            .loadPairFromMemory(first: register(20), second: register(21), base: register(0), displacement: 0, adjustsBase: false),
            .moveRegister(destination: register(1), source: register(21)),
            .moveRegister(destination: register(2), source: register(20)),
        ] + intMetadata(into: register(3)) + [
            .moveImmediate(destination: register(0), value: Self.escapingTwoParameterFlags),
            .branch(target: Self.functionTypeMetadata2),
        ])
        #expect(evaluatedWithFunctionTypes(twoParameters) == .function(ThunkTypeExpression.FunctionType(
            parameters: [.init(type: .argument(index: 1)), .init(type: .argument(index: 0))],
            result: int
        )))

        // The result handed on: `Mutex<@Sendable () -> ()>`.
        let wrapped = sequence(emptyTupleMetadata(into: register(1)) + [
            .moveImmediate(destination: register(0), value: Self.sendableNoParameterFlags),
            .call(target: Self.functionTypeMetadata0),
            .moveRegister(destination: register(1), source: register(0)),
            .moveImmediate(destination: register(0), value: 0),
            .call(target: Self.mutexAccessor),
            .returnFromFunction,
        ])
        #expect(evaluatedWithFunctionTypes(wrapped) == .bound(
            accessorAddress: Self.mutexAccessor,
            typeArguments: [.function(ThunkTypeExpression.FunctionType(parameters: [], result: unit, isSendable: true))]
        ))

        // A flags word nobody knows, a parameter nobody can name, a result
        // nobody can name: no type.
        let unknownFlags = sequence(emptyTupleMetadata(into: register(1)) + [
            .loadFromMemory(destination: register(0), base: register(0), displacement: 0),
            .call(target: Self.functionTypeMetadata0),
            .returnFromFunction,
        ])
        #expect(evaluatedWithFunctionTypes(unknownFlags) == nil)
        let unknownParameter = sequence(intMetadata(into: register(3)) + [
            .moveImmediate(destination: register(1), value: 0x1234),
            .moveRegister(destination: register(2), source: register(3)),
            .moveImmediate(destination: register(0), value: Self.escapingTwoParameterFlags),
            .call(target: Self.functionTypeMetadata2),
            .returnFromFunction,
        ])
        #expect(evaluatedWithFunctionTypes(unknownParameter) == nil)
        let unknownResult = sequence([
            .moveImmediate(destination: register(0), value: Self.sendableNoParameterFlags),
            .call(target: Self.functionTypeMetadata0),
            .returnFromFunction,
        ])
        #expect(evaluatedWithFunctionTypes(unknownResult) == nil)
        // A register entry point takes no parameter flags; flags announcing
        // them describe some other call.
        let announcingParameterFlags = sequence([
            .loadPairFromMemory(first: register(1), second: register(2), base: register(0), displacement: 0, adjustsBase: false),
        ] + intMetadata(into: register(3)) + [
            .moveImmediate(destination: register(0), value: Self.escapingTwoFlaggedParameterFlags),
            .call(target: Self.functionTypeMetadata2),
            .returnFromFunction,
        ])
        #expect(evaluatedWithFunctionTypes(announcingParameterFlags) == nil)
    }

    /// `swift_getFunctionTypeMetadata` takes the parameters in a stack
    /// buffer `x1` points at — as many words as the flags count — and the
    /// result in `x3`; a null `x2` is no parameter flags.
    @Test func generalEntryReadsParametersFromTheStackBuffer() {
        let int = ThunkTypeExpression.namedByMetadataSymbol(symbolName: "_$sSiN")
        func call(parameterFlags: ThunkOperation, flags: Int64 = Self.escapingFourParameterFlags, buffer: ThunkOperation = .addImmediate(destination: register(1), source: .stackPointer, addend: 8)) -> [ThunkInstruction] {
            sequence([
                .addImmediate(destination: .stackPointer, source: .stackPointer, addend: -48),
                .loadPairFromMemory(first: register(20), second: register(21), base: register(0), displacement: 0, adjustsBase: false),
                .loadPairFromMemory(first: register(22), second: register(23), base: register(0), displacement: 16, adjustsBase: false),
                .storeToMemory(source: register(23), base: .stackPointer, displacement: 8),
                .storePairToMemory(first: register(22), second: register(21), base: .stackPointer, displacement: 16, adjustsBase: false),
                .storeToMemory(source: register(20), base: .stackPointer, displacement: 32),
                buffer,
                parameterFlags,
            ] + intMetadata(into: register(3)) + [
                .moveImmediate(destination: register(0), value: flags),
                .call(target: Self.functionTypeMetadata),
                .addImmediate(destination: .stackPointer, source: .stackPointer, addend: 48),
                .returnFromFunction,
            ])
        }

        #expect(evaluatedWithFunctionTypes(call(parameterFlags: .moveImmediate(destination: register(2), value: 0))) == .function(ThunkTypeExpression.FunctionType(
            parameters: [3, 2, 1, 0].map { ThunkTypeExpression.FunctionType.Parameter(type: .argument(index: $0)) },
            result: int
        )))
        // A buffer that is not on the stack, a count past what was stored.
        #expect(evaluatedWithFunctionTypes(call(parameterFlags: .moveImmediate(destination: register(2), value: 0), buffer: .moveImmediate(destination: register(1), value: 0x40))) == nil)
        #expect(evaluatedWithFunctionTypes(call(parameterFlags: .moveImmediate(destination: register(2), value: 0), flags: 0x0400_0005)) == nil)
        // No parameters: the buffer is never read.
        #expect(evaluatedWithFunctionTypes(call(parameterFlags: .moveImmediate(destination: register(2), value: 0), flags: 0x0400_0000, buffer: .moveImmediate(destination: register(1), value: 0))) == .function(ThunkTypeExpression.FunctionType(
            parameters: [],
            result: int
        )))
    }

    /// The parameter flags the flags word announces are read from the
    /// constant array `x2` points at, one word per parameter: `inout`
    /// and `@autoclosure` here.
    @Test func parameterFlagsAreReadFromTheConstantArray() {
        let result = evaluatedWithFunctionTypes(sequence([
            .addImmediate(destination: .stackPointer, source: .stackPointer, addend: -16),
            .loadPairFromMemory(first: register(20), second: register(21), base: register(0), displacement: 0, adjustsBase: false),
            .storePairToMemory(first: register(20), second: register(21), base: .stackPointer, displacement: 0, adjustsBase: false),
            .addImmediate(destination: register(1), source: .stackPointer, addend: 0),
            .materializePageAddress(destination: register(2), pageBaseAddress: Self.parameterFlagsArray & ~0xFFF),
            .addImmediate(destination: register(2), source: register(2), addend: Int64(Self.parameterFlagsArray & 0xFFF)),
        ] + emptyTupleMetadata(into: register(3)) + [
            .moveImmediate(destination: register(0), value: Self.escapingTwoFlaggedParameterFlags),
            .call(target: Self.functionTypeMetadata),
            .addImmediate(destination: .stackPointer, source: .stackPointer, addend: 16),
            .returnFromFunction,
        ]))
        #expect(result == .function(ThunkTypeExpression.FunctionType(
            parameters: [
                .init(type: .argument(index: 0), ownership: .inOut),
                .init(type: .argument(index: 1), isAutoclosure: true),
            ],
            result: .namedByMetadataSymbol(symbolName: "_$sytN")
        )))
    }

    /// Announced parameter flags that cannot be read leave the type
    /// unread: a null array, an array the environment cannot read, a
    /// register nobody knows — never a function type with default flags.
    @Test func unreadableParameterFlagsAnswerNil() {
        func call(parameterFlags: [ThunkOperation], environment: TabledEnvironment? = nil) -> ThunkTypeExpression? {
            evaluatedWithFunctionTypes(sequence([
                .addImmediate(destination: .stackPointer, source: .stackPointer, addend: -16),
                .loadPairFromMemory(first: register(20), second: register(21), base: register(0), displacement: 0, adjustsBase: false),
                .storePairToMemory(first: register(20), second: register(21), base: .stackPointer, displacement: 0, adjustsBase: false),
                .addImmediate(destination: register(1), source: .stackPointer, addend: 0),
            ] + parameterFlags + emptyTupleMetadata(into: register(3)) + [
                .moveImmediate(destination: register(0), value: Self.escapingTwoFlaggedParameterFlags),
                .call(target: Self.functionTypeMetadata),
                .addImmediate(destination: .stackPointer, source: .stackPointer, addend: 16),
                .returnFromFunction,
            ]), environment: environment)
        }
        let arrayAddress: [ThunkOperation] = [
            .materializePageAddress(destination: register(2), pageBaseAddress: Self.parameterFlagsArray & ~0xFFF),
            .addImmediate(destination: register(2), source: register(2), addend: Int64(Self.parameterFlagsArray & 0xFFF)),
        ]
        #expect(call(parameterFlags: arrayAddress) != nil, "the premise: the array reads")

        #expect(call(parameterFlags: [.moveImmediate(destination: register(2), value: 0)]) == nil, "a null array")
        #expect(call(parameterFlags: [.loadFromMemory(destination: register(2), base: register(0), displacement: 16)]) == nil, "an unknown register")
        var unreadable = functionTypeEnvironment
        unreadable.uint32ValuesByAddress = [:]
        #expect(call(parameterFlags: arrayAddress, environment: unreadable) == nil, "an array the environment cannot read")
        var tooShort = functionTypeEnvironment
        tooShort.uint32ValuesByAddress[Self.parameterFlagsArray] = [0x1]
        #expect(call(parameterFlags: arrayAddress, environment: tooShort) == nil, "fewer words than parameters")
        var undefinedBit = functionTypeEnvironment
        undefinedBit.uint32ValuesByAddress[Self.parameterFlagsArray] = [0x1, 0x1000]
        #expect(call(parameterFlags: arrayAddress, environment: undefinedBit) == nil, "a word with an undefined bit")
    }

    // MARK: - Global actor and extended function type metadata

    private static let functionTypeMetadataGlobalActor: UInt64 = 0x2000_0C00
    private static let extendedFunctionTypeMetadata: UInt64 = 0x2000_0D00
    /// `MainActor`'s metadata accessor (`$sScMMa`): no arguments.
    private static let mainActorAccessor: UInt64 = 0x2000_0E00
    /// The compiler's `__swift_getExtendedFunctionTypeMetadata_backDeploy`,
    /// which tests a weak slot before calling the extended entry point.
    private static let extendedBackDeployHelper: UInt64 = 0x3000_0000
    /// The weak GOT slot binding to `swift_getExtendedFunctionTypeMetadata`.
    private static let extendedEntryWeakSlot: UInt64 = 0x7A00_0258

    /// `@Sendable`, a global actor, escaping, one parameter: Arc's and
    /// Pasteboard Viewer's `mov w0, #1; movk w0, #0x5400, lsl #16`.
    private static let sendableGlobalActorOneParameterFlags: Int64 = 0x5400_0001
    /// Extended flags, `async`, escaping, one parameter: Paste's
    /// `mov w0, #1; movk w0, #0xa400, lsl #16`.
    private static let extendedAsyncOneParameterFlags: Int64 = Int64(bitPattern: 0xA400_0001)

    private var globalActorFunctionTypeEnvironment: TabledEnvironment {
        var environment = functionTypeEnvironment
        environment.callees[Self.functionTypeMetadataGlobalActor] = .functionTypeMetadata(.globalActor)
        environment.callees[Self.extendedFunctionTypeMetadata] = .functionTypeMetadata(.extended)
        environment.callees[Self.mainActorAccessor] = .metadataAccessor(address: Self.mainActorAccessor, argumentSlots: [])
        return environment
    }

    private func evaluatedWithGlobalActorFunctionTypes(_ instructions: [ThunkInstruction], environment: TabledEnvironment? = nil, policy: ThunkTypeEvaluator.BranchPolicy = .assumeConditionFalse) -> ThunkTypeExpression? {
        var evaluator = ThunkTypeEvaluator(environment: environment ?? globalActorFunctionTypeEnvironment, instructions: instructions)
        return evaluator.run(policy: policy).result
    }

    /// Arc's and Pasteboard Viewer's thunk, transcribed: `Optional` of the
    /// argument as the result, `Int` as the one parameter in a stack
    /// buffer, `MainActor` as the global actor — with `diffKind`, the flags
    /// array register and the global actor replaceable.
    private func globalActorFunctionTypeThunk(
        differentiabilityKind: ThunkOperation? = nil,
        globalActor: ThunkOperation? = nil,
        flags: Int64 = Self.sendableGlobalActorOneParameterFlags
    ) -> [ThunkInstruction] {
        sequence([
            .addImmediate(destination: .stackPointer, source: .stackPointer, addend: -48),
            .loadFromMemory(destination: register(1), base: register(0), displacement: 0),
            .moveImmediate(destination: register(0), value: 0xFF),
            .call(target: Self.stateAccessor),
            .moveRegister(destination: register(19), source: register(0)),
        ] + intMetadata(into: register(8)) + [
            .storeToMemory(source: register(8), base: .stackPointer, displacement: 8),
            .moveImmediate(destination: register(0), value: 0xFF),
            .call(target: Self.mainActorAccessor),
            globalActor ?? .moveRegister(destination: register(5), source: register(0)),
            .addImmediate(destination: register(2), source: .stackPointer, addend: 8),
            .moveImmediate(destination: register(0), value: 1),
            .moveImmediateKeepingOtherBits(destination: register(0), value: (flags >> 16) & 0xFFFF, shift: 16),
            differentiabilityKind ?? .moveImmediate(destination: register(1), value: 0),
            .moveImmediate(destination: register(3), value: 0),
            .moveRegister(destination: register(4), source: register(19)),
            .call(target: Self.functionTypeMetadataGlobalActor),
            .addImmediate(destination: .stackPointer, source: .stackPointer, addend: 48),
            .returnFromFunction,
        ])
    }

    /// `swift_getFunctionTypeMetadataGlobalActor` takes the parameters in a
    /// buffer `x2` points at, the result in `x4` and the global actor in
    /// `x5`: Arc's `@MainActor @Sendable (Int) -> A?`. A non-zero
    /// differentiability kind, a global actor the flags announce but the
    /// call does not pass, or one nobody can name: no type. A null global
    /// actor under flags that announce none is a function without one.
    @Test func globalActorEntryBuildsAGlobalActorFunctionType() {
        let int = ThunkTypeExpression.namedByMetadataSymbol(symbolName: "_$sSiN")
        let mainActor = ThunkTypeExpression.bound(accessorAddress: Self.mainActorAccessor, typeArguments: [])
        let optionalArgument = ThunkTypeExpression.bound(accessorAddress: Self.stateAccessor, typeArguments: [.argument(index: 0)])

        #expect(evaluatedWithGlobalActorFunctionTypes(globalActorFunctionTypeThunk()) == .function(ThunkTypeExpression.FunctionType(
            parameters: [.init(type: int)],
            result: optionalArgument,
            isSendable: true,
            isolation: .globalActor(mainActor)
        )))

        #expect(evaluatedWithGlobalActorFunctionTypes(globalActorFunctionTypeThunk(differentiabilityKind: .moveImmediate(destination: register(1), value: 1))) == nil, "a differentiable function")
        #expect(evaluatedWithGlobalActorFunctionTypes(globalActorFunctionTypeThunk(differentiabilityKind: .loadFromMemory(destination: register(1), base: register(19), displacement: 0))) == nil, "an unknown differentiability kind")
        #expect(evaluatedWithGlobalActorFunctionTypes(globalActorFunctionTypeThunk(globalActor: .moveImmediate(destination: register(5), value: 0))) == nil, "a global actor the flags announce and the call does not pass")
        #expect(evaluatedWithGlobalActorFunctionTypes(globalActorFunctionTypeThunk(globalActor: .moveImmediate(destination: register(5), value: 0x1234))) == nil, "a global actor nobody can name")
        #expect(evaluatedWithGlobalActorFunctionTypes(globalActorFunctionTypeThunk(globalActor: .moveImmediate(destination: register(5), value: 0), flags: 0x4400_0001)) == .function(ThunkTypeExpression.FunctionType(
            parameters: [.init(type: int)],
            result: optionalArgument,
            isSendable: true
        )), "a null global actor under flags that announce none")
    }

    /// A thunk calling `swift_getExtendedFunctionTypeMetadata`: one
    /// parameter from the argument buffer in a stack buffer, `()` as the
    /// result, then the extended flags in `w6` and the thrown error type in
    /// `x7`.
    private func extendedFunctionTypeThunk(flags: Int64, extendedFlags: ThunkOperation, thrownError: ThunkOperation, callee: UInt64 = Self.extendedFunctionTypeMetadata) -> [ThunkInstruction] {
        sequence([
            .addImmediate(destination: .stackPointer, source: .stackPointer, addend: -32),
            thrownError,
            .loadFromMemory(destination: register(8), base: register(0), displacement: 0),
            .storeToMemory(source: register(8), base: .stackPointer, displacement: 8),
        ] + emptyTupleMetadata(into: register(4)) + [
            .addImmediate(destination: register(2), source: .stackPointer, addend: 8),
            .moveImmediate(destination: register(0), value: flags & 0xFFFF),
            .moveImmediateKeepingOtherBits(destination: register(0), value: (flags >> 16) & 0xFFFF, shift: 16),
            .moveImmediate(destination: register(1), value: 0),
            .moveImmediate(destination: register(3), value: 0),
            .moveImmediate(destination: register(5), value: 0),
            extendedFlags,
            .call(target: callee),
            .addImmediate(destination: .stackPointer, source: .stackPointer, addend: 32),
            .returnFromFunction,
        ])
    }

    /// `swift_getExtendedFunctionTypeMetadata` reads the isolation and
    /// typed throws from the extended flags in `w6` and the thrown error
    /// type from `x7`: `@isolated(any) (A) async throws(B) -> ()`, and
    /// Paste's `nonisolated(nonsending) (A) async -> ()` with a null `x7`.
    /// Extended flags nobody knows, inverted protocols, a thrown error type
    /// nobody can name or one passed without typed throws: no type.
    @Test func extendedEntryReadsIsolationAndThrownError() {
        let unit = ThunkTypeExpression.namedByMetadataSymbol(symbolName: "_$sytN")
        let typedThrowingFlags = Int64(bitPattern: 0xA500_0001)
        let secondArgument = ThunkOperation.loadFromMemory(destination: register(7), base: register(0), displacement: 8)
        let nullThrownError = ThunkOperation.moveImmediate(destination: register(7), value: 0)

        #expect(evaluatedWithGlobalActorFunctionTypes(extendedFunctionTypeThunk(
            flags: typedThrowingFlags,
            extendedFlags: .moveImmediate(destination: register(6), value: 0x3),
            thrownError: secondArgument
        )) == .function(ThunkTypeExpression.FunctionType(
            parameters: [.init(type: .argument(index: 0))],
            result: unit,
            isAsync: true,
            throwing: .typed(.argument(index: 1)),
            isolation: .isolatedAny
        )))
        #expect(evaluatedWithGlobalActorFunctionTypes(extendedFunctionTypeThunk(
            flags: Self.extendedAsyncOneParameterFlags,
            extendedFlags: .moveImmediate(destination: register(6), value: 0x4),
            thrownError: nullThrownError
        )) == .function(ThunkTypeExpression.FunctionType(
            parameters: [.init(type: .argument(index: 0))],
            result: unit,
            isAsync: true,
            isolation: .nonisolatedNonsending
        )))

        #expect(evaluatedWithGlobalActorFunctionTypes(extendedFunctionTypeThunk(
            flags: Self.extendedAsyncOneParameterFlags,
            extendedFlags: .loadFromMemory(destination: register(6), base: register(0), displacement: 16),
            thrownError: nullThrownError
        )) == nil, "extended flags nobody knows")
        #expect(evaluatedWithGlobalActorFunctionTypes(extendedFunctionTypeThunk(
            flags: Self.extendedAsyncOneParameterFlags,
            extendedFlags: .moveImmediate(destination: register(6), value: 0x1_0004),
            thrownError: nullThrownError
        )) == nil, "inverted protocols")
        #expect(evaluatedWithGlobalActorFunctionTypes(extendedFunctionTypeThunk(
            flags: typedThrowingFlags,
            extendedFlags: .moveImmediate(destination: register(6), value: 0x3),
            thrownError: .moveImmediate(destination: register(7), value: 0x1234)
        )) == nil, "a thrown error type nobody can name")
        #expect(evaluatedWithGlobalActorFunctionTypes(extendedFunctionTypeThunk(
            flags: Self.extendedAsyncOneParameterFlags,
            extendedFlags: .moveImmediate(destination: register(6), value: 0x4),
            thrownError: secondArgument
        )) == nil, "a thrown error type without typed throws")
    }

    /// Paste's `__swift_getExtendedFunctionTypeMetadata_backDeploy`,
    /// transcribed: test the weak slot of the extended entry point, call it
    /// when it is set, and otherwise hand the general entry point the
    /// arguments it takes — dropping the isolation.
    private var extendedBackDeployHelperInstructions: [ThunkInstruction] {
        let fallback = Self.extendedBackDeployHelper + 8 * 4
        return sequence([
            .materializePageAddress(destination: register(8), pageBaseAddress: Self.extendedEntryWeakSlot & ~0xFFF),
            .loadFromMemory(destination: register(8), base: register(8), displacement: Int64(Self.extendedEntryWeakSlot & 0xFFF)),
            .branchIfZero(register: register(8), target: fallback),
            .storePairToMemory(first: register(29), second: register(30), base: .stackPointer, displacement: -16, adjustsBase: true),
            .moveRegister(destination: register(29), source: .stackPointer),
            .call(target: Self.extendedFunctionTypeMetadata),
            .loadPairFromMemory(first: register(29), second: register(30), base: .stackPointer, displacement: 16, adjustsBase: true),
            .returnFromFunction,
            // fallback
            .moveRegister(destination: register(1), source: register(2)),
            .moveRegister(destination: register(2), source: register(3)),
            .moveRegister(destination: register(3), source: register(4)),
            .branch(target: Self.functionTypeMetadata),
        ], startingAt: Self.extendedBackDeployHelper)
    }

    /// The back-deployment helper needs no rule of its own: its weak slot
    /// binds to the extended entry point, which loads as a function
    /// reference — never null — so the run takes the extended arm whatever
    /// the policy, and the isolation is read. The general entry point the
    /// other arm calls would refuse the extended flags.
    @Test func backDeployHelperTakesTheExtendedArm() {
        var environment = globalActorFunctionTypeEnvironment
        environment.boundCalleesBySlot[Self.extendedEntryWeakSlot] = .functionTypeMetadata(.extended)
        environment.functionsByAddress[Self.extendedBackDeployHelper] = extendedBackDeployHelperInstructions
        let thunk = extendedFunctionTypeThunk(
            flags: Self.extendedAsyncOneParameterFlags,
            extendedFlags: .moveImmediate(destination: register(6), value: 0x4),
            thrownError: .moveImmediate(destination: register(7), value: 0),
            callee: Self.extendedBackDeployHelper
        )
        let expected = ThunkTypeExpression.function(ThunkTypeExpression.FunctionType(
            parameters: [.init(type: .argument(index: 0))],
            result: .namedByMetadataSymbol(symbolName: "_$sytN"),
            isAsync: true,
            isolation: .nonisolatedNonsending
        ))
        #expect(evaluatedWithGlobalActorFunctionTypes(thunk, environment: environment, policy: .assumeConditionFalse) == expected)
        #expect(evaluatedWithGlobalActorFunctionTypes(thunk, environment: environment, policy: .assumeConditionTrue) == expected)
    }

    // MARK: - Associated types

    private static let associatedTypeWitness: UInt64 = 0x2000_0C00
    private static let associatedConformanceWitness: UInt64 = 0x2000_0D00

    /// GOT slots binding to another image's descriptors — Reveal's
    /// `ldr x3, [GOT $sSciTL]; ldr x4, [GOT $s7ElementSciTl]` — and to
    /// the descriptors of the protocols of a snippet the Swift 6.4 compiler
    /// built:
    ///
    ///     public protocol OuterProtocol { associatedtype Inner: InnerProtocol }
    ///     public protocol InnerProtocol { associatedtype Leaf }
    ///
    /// in a module `RuntimeBuiltProbe` — the symbol names are that
    /// compiler's, so the protocol each belongs to is read from a real
    /// mangling.
    private static let asyncSequenceRequirementsBaseSlot: UInt64 = 0x7A00_0100
    private static let asyncSequenceElementSlot: UInt64 = 0x7A00_0108
    private static let outerRequirementsBaseSlot: UInt64 = 0x7A00_0110
    private static let outerInnerSlot: UInt64 = 0x7A00_0118
    private static let innerRequirementsBaseSlot: UInt64 = 0x7A00_0120
    private static let innerLeafSlot: UInt64 = 0x7A00_0128
    /// A GOT slot that rebases onto `OuterProtocol.Inner`'s descriptor in
    /// the image itself.
    private static let rebasedOuterInnerSlot: UInt64 = 0x7A00_0130
    /// An associated conformance descriptor (`…Tn`), which the environment
    /// classifies as no data symbol.
    private static let outerInnerConformanceSlot: UInt64 = 0x7A00_0138

    /// The same descriptors at addresses in the image: a protocol the image
    /// declares itself, its descriptors reached with `adrp` / `add`.
    private static let inImageOuterRequirementsBase: UInt64 = 0x7C00_0010
    private static let inImageOuterInner: UInt64 = 0x7C00_0018
    /// An address in the image no symbol names: a stripped local descriptor.
    private static let unnamedInImageDescriptor: UInt64 = 0x7C00_0020

    private static let asyncSequenceRequirementsBase = ThunkBoundDataSymbol(name: "_$sSciTL", kind: .protocolRequirementsBaseDescriptor)
    private static let asyncSequenceElement = ThunkBoundDataSymbol(name: "_$s7ElementSciTl", kind: .associatedTypeDescriptor)
    private static let outerRequirementsBase = ThunkBoundDataSymbol(name: "_$s17RuntimeBuiltProbe13OuterProtocolTL", kind: .protocolRequirementsBaseDescriptor)
    private static let outerInner = ThunkBoundDataSymbol(name: "_$s5Inner17RuntimeBuiltProbe13OuterProtocolPTl", kind: .associatedTypeDescriptor)
    private static let innerRequirementsBase = ThunkBoundDataSymbol(name: "_$s17RuntimeBuiltProbe13InnerProtocolTL", kind: .protocolRequirementsBaseDescriptor)
    private static let innerLeaf = ThunkBoundDataSymbol(name: "_$s4Leaf17RuntimeBuiltProbe13InnerProtocolPTl", kind: .associatedTypeDescriptor)

    private var associatedTypeEnvironment: TabledEnvironment {
        var environment = functionTypeEnvironment
        environment.callees[Self.associatedTypeWitness] = .associatedTypeWitness
        environment.callees[Self.associatedConformanceWitness] = .associatedConformanceWitness
        environment.boundDataSymbolsBySlot[Self.asyncSequenceRequirementsBaseSlot] = Self.asyncSequenceRequirementsBase
        environment.boundDataSymbolsBySlot[Self.asyncSequenceElementSlot] = Self.asyncSequenceElement
        environment.boundDataSymbolsBySlot[Self.outerRequirementsBaseSlot] = Self.outerRequirementsBase
        environment.boundDataSymbolsBySlot[Self.outerInnerSlot] = Self.outerInner
        environment.boundDataSymbolsBySlot[Self.innerRequirementsBaseSlot] = Self.innerRequirementsBase
        environment.boundDataSymbolsBySlot[Self.innerLeafSlot] = Self.innerLeaf
        environment.pointers[Self.rebasedOuterInnerSlot] = Self.inImageOuterInner
        environment.dataSymbolsByAddress[Self.inImageOuterRequirementsBase] = Self.outerRequirementsBase
        environment.dataSymbolsByAddress[Self.inImageOuterInner] = Self.outerInner
        return environment
    }

    private func evaluatedWithAssociatedTypes(_ instructions: [ThunkInstruction], environment: TabledEnvironment? = nil) -> ThunkTypeExpression? {
        var evaluator = ThunkTypeEvaluator(environment: environment ?? associatedTypeEnvironment, instructions: instructions)
        return evaluator.run(policy: .assumeConditionFalse).result
    }

    /// Loads the GOT slot at `slot` into `destination`.
    private func loadSlot(_ slot: UInt64, into destination: ThunkRegister) -> [ThunkOperation] {
        [
            .materializePageAddress(destination: destination, pageBaseAddress: Self.dataSymbolSlotPage),
            .loadFromMemory(destination: destination, base: destination, displacement: Int64(slot - Self.dataSymbolSlotPage)),
        ]
    }

    /// Materializes the address `address` into `destination`.
    private func materialize(_ address: UInt64, into destination: ThunkRegister) -> [ThunkOperation] {
        [
            .materializePageAddress(destination: destination, pageBaseAddress: address & ~0xFFF),
            .addImmediate(destination: destination, source: destination, addend: Int64(address & 0xFFF)),
        ]
    }

    /// `swift_getAssociatedTypeWitness` with the owner's first argument and
    /// witness table from its buffer, the requirements base in `x3` and the
    /// associated type descriptor in `x4` as `requirementsBase` and
    /// `descriptor` load them, returning what it yields.
    private func associatedTypeWitnessThunk(
        conformingType: [ThunkOperation]? = nil,
        requirementsBase: [ThunkOperation],
        descriptor: [ThunkOperation]
    ) -> [ThunkInstruction] {
        let conformingTypeOperations = conformingType ?? [
            .loadPairFromMemory(first: register(2), second: register(1), base: register(0), displacement: 0, adjustsBase: false),
        ]
        return sequence(conformingTypeOperations + requirementsBase + descriptor + [
            .moveImmediate(destination: register(0), value: 0xFF),
            .call(target: Self.associatedTypeWitness),
            .returnFromFunction,
        ])
    }

    /// `A.Element` of an `A: AsyncSequence` the thunk's buffer holds.
    private static let asyncSequenceElementOfArgument = ThunkTypeExpression.associatedType(
        of: .argument(index: 0),
        descriptor: .boundSymbol(name: "_$s7ElementSciTl")
    )

    /// Reveal's `AsyncThrowingInclusiveReductionsSequence.transform`
    /// thunk (`0x10028cccc`), transcribed: `ldp x2, x1, [x0]` hands the
    /// owner's `A` and its `AsyncSequence` witness table over, `x3` and
    /// `x4` load `$sSciTL` and `$s7ElementSciTl` from the GOT, and
    /// `swift_getAssociatedTypeWitness` yields `A.Element` — which
    /// `swift_getFunctionTypeMetadata2` then takes as both parameters and
    /// the result of `@Sendable (A.Element, A.Element) async throws ->
    /// A.Element` (flags `0x65000002`, built by `mov` and `movk`).
    @Test func associatedTypeWitnessOfAnArgumentNamesItsMember() {
        let requirementsBase = loadSlot(Self.asyncSequenceRequirementsBaseSlot, into: register(3))
        let descriptor = loadSlot(Self.asyncSequenceElementSlot, into: register(4))
        #expect(evaluatedWithAssociatedTypes(associatedTypeWitnessThunk(requirementsBase: requirementsBase, descriptor: descriptor)) == Self.asyncSequenceElementOfArgument)

        let revealThunk = sequence([
            .storePairToMemory(first: register(29), second: register(30), base: .stackPointer, displacement: -0x10, adjustsBase: true),
            .moveRegister(destination: register(29), source: .stackPointer),
            .loadPairFromMemory(first: register(2), second: register(1), base: register(0), displacement: 0, adjustsBase: false),
        ] + requirementsBase + descriptor + [
            .moveImmediate(destination: register(0), value: 0xFF),
            .call(target: Self.associatedTypeWitness),
            .moveRegister(destination: register(1), source: register(0)),
            .moveImmediate(destination: register(0), value: 2),
            .moveImmediateKeepingOtherBits(destination: register(0), value: 0x6500, shift: 16),
            .moveRegister(destination: register(2), source: register(1)),
            .moveRegister(destination: register(3), source: register(1)),
            .loadPairFromMemory(first: register(29), second: register(30), base: .stackPointer, displacement: 0x10, adjustsBase: true),
            .branch(target: Self.functionTypeMetadata2),
        ])
        #expect(evaluatedWithAssociatedTypes(revealThunk) == .function(ThunkTypeExpression.FunctionType(
            parameters: [.init(type: Self.asyncSequenceElementOfArgument), .init(type: Self.asyncSequenceElementOfArgument)],
            result: Self.asyncSequenceElementOfArgument,
            isSendable: true,
            isAsync: true,
            throwing: .untyped
        )))
    }

    /// `A.Inner.Leaf`: the first call yields `A.Inner`, kept in a
    /// callee-saved register; `swift_getAssociatedConformanceWitness`
    /// yields `A.Inner`'s `InnerProtocol` witness table; and the second
    /// `swift_getAssociatedTypeWitness` takes `A.Inner` as the conforming
    /// type — another associated type, named member by member.
    @Test func nestedAssociatedTypeNamesItsMember() {
        let instructions = sequence([
            .loadPairFromMemory(first: register(19), second: register(20), base: register(0), displacement: 0, adjustsBase: false),
            .moveRegister(destination: register(1), source: register(20)),
            .moveRegister(destination: register(2), source: register(19)),
        ] + loadSlot(Self.outerRequirementsBaseSlot, into: register(3))
            + loadSlot(Self.outerInnerSlot, into: register(4)) + [
            .moveImmediate(destination: register(0), value: 0xFF),
            .call(target: Self.associatedTypeWitness),
            .moveRegister(destination: register(21), source: register(0)),
            // The witness table of `A.Inner: InnerProtocol`.
            .moveRegister(destination: register(0), source: register(20)),
            .moveRegister(destination: register(1), source: register(19)),
            .moveRegister(destination: register(2), source: register(21)),
        ] + loadSlot(Self.outerRequirementsBaseSlot, into: register(3))
            + loadSlot(Self.outerInnerConformanceSlot, into: register(4)) + [
            .call(target: Self.associatedConformanceWitness),
            .moveRegister(destination: register(1), source: register(0)),
            .moveRegister(destination: register(2), source: register(21)),
        ] + loadSlot(Self.innerRequirementsBaseSlot, into: register(3))
            + loadSlot(Self.innerLeafSlot, into: register(4)) + [
            .moveImmediate(destination: register(0), value: 0xFF),
            .call(target: Self.associatedTypeWitness),
            .returnFromFunction,
        ])
        #expect(evaluatedWithAssociatedTypes(instructions) == .associatedType(
            of: .associatedType(of: .argument(index: 0), descriptor: .boundSymbol(name: Self.outerInner.name)),
            descriptor: .boundSymbol(name: Self.innerLeaf.name)
        ))
    }

    /// The compiler calls `swift_getAssociatedTypeWitness` only for a
    /// conforming type it does not know: a concrete one's witness is known
    /// statically. A concrete type in `x2` — a metadata symbol, a constant
    /// record, an accessor's result — means the call was misread, and so
    /// does a word nobody knows: no type.
    @Test func concreteConformingTypeAnswersNil() {
        let requirementsBase = loadSlot(Self.asyncSequenceRequirementsBaseSlot, into: register(3))
        let descriptor = loadSlot(Self.asyncSequenceElementSlot, into: register(4))
        let conformingTypes: [(String, [ThunkOperation])] = [
            ("a bound metadata symbol", intMetadata(into: register(2))),
            ("a constant metadata record", materialize(0x7D00_0040, into: register(2))),
            ("an accessor's result", [
                .loadFromMemory(destination: register(1), base: register(0), displacement: 0),
                .moveImmediate(destination: register(0), value: 0),
                .call(target: Self.stateAccessor),
                .moveRegister(destination: register(2), source: register(0)),
            ]),
            ("an unknown word", [.moveImmediate(destination: register(2), value: 0x1234)]),
            ("nothing", []),
        ]
        for (description, conformingType) in conformingTypes {
            let thunk = associatedTypeWitnessThunk(conformingType: conformingType, requirementsBase: requirementsBase, descriptor: descriptor)
            #expect(evaluatedWithAssociatedTypes(thunk) == nil, "\(description)")
        }
    }

    /// The requirements base and the associated type descriptor must be of
    /// one protocol, each of its own kind, at the symbol itself: a member
    /// named from a descriptor of another protocol than the witness table's
    /// would be a real, wrong name.
    @Test func requirementBaseOfAnotherProtocolAnswersNil() {
        let cases: [(String, requirementsBase: [ThunkOperation], descriptor: [ThunkOperation])] = [
            ("another protocol's requirements base",
             loadSlot(Self.outerRequirementsBaseSlot, into: register(3)), loadSlot(Self.asyncSequenceElementSlot, into: register(4))),
            ("another protocol's descriptor",
             loadSlot(Self.asyncSequenceRequirementsBaseSlot, into: register(3)), loadSlot(Self.innerLeafSlot, into: register(4))),
            ("the two swapped",
             loadSlot(Self.asyncSequenceElementSlot, into: register(3)), loadSlot(Self.asyncSequenceRequirementsBaseSlot, into: register(4))),
            ("a requirements base for the descriptor",
             loadSlot(Self.asyncSequenceRequirementsBaseSlot, into: register(3)), loadSlot(Self.asyncSequenceRequirementsBaseSlot, into: register(4))),
            ("a descriptor past its symbol",
             loadSlot(Self.asyncSequenceRequirementsBaseSlot, into: register(3)),
             loadSlot(Self.asyncSequenceElementSlot, into: register(4)) + [.addImmediate(destination: register(4), source: register(4), addend: 8)]),
            ("an associated conformance descriptor",
             loadSlot(Self.outerRequirementsBaseSlot, into: register(3)), loadSlot(Self.outerInnerConformanceSlot, into: register(4))),
            ("a metadata symbol for the descriptor",
             loadSlot(Self.asyncSequenceRequirementsBaseSlot, into: register(3)), intMetadata(into: register(4))),
            ("no requirements base",
             [], loadSlot(Self.asyncSequenceElementSlot, into: register(4))),
        ]
        for (description, requirementsBase, descriptor) in cases {
            let thunk = associatedTypeWitnessThunk(requirementsBase: requirementsBase, descriptor: descriptor)
            #expect(evaluatedWithAssociatedTypes(thunk) == nil, "\(description)")
        }
        // The same thunk with the two of one protocol reads.
        let matching = associatedTypeWitnessThunk(
            requirementsBase: loadSlot(Self.outerRequirementsBaseSlot, into: register(3)),
            descriptor: loadSlot(Self.outerInnerSlot, into: register(4))
        )
        #expect(evaluatedWithAssociatedTypes(matching) == .associatedType(of: .argument(index: 0), descriptor: .boundSymbol(name: Self.outerInner.name)))
    }

    /// A protocol the image declares itself has its descriptors in the
    /// image: reached with `adrp` / `add`, or through a GOT slot that
    /// rebases onto them, each is named by the image's symbol at its
    /// address. One no symbol names — stripped — names nothing.
    @Test func inImageDescriptorIsNamedByItsSymbol() {
        let expected = ThunkTypeExpression.associatedType(
            of: .argument(index: 0),
            descriptor: .address(Self.inImageOuterInner, symbolName: Self.outerInner.name)
        )
        let materialized = associatedTypeWitnessThunk(
            requirementsBase: materialize(Self.inImageOuterRequirementsBase, into: register(3)),
            descriptor: materialize(Self.inImageOuterInner, into: register(4))
        )
        #expect(evaluatedWithAssociatedTypes(materialized) == expected)

        let rebased = associatedTypeWitnessThunk(
            requirementsBase: materialize(Self.inImageOuterRequirementsBase, into: register(3)),
            descriptor: loadSlot(Self.rebasedOuterInnerSlot, into: register(4))
        )
        #expect(evaluatedWithAssociatedTypes(rebased) == expected)

        let unnamedDescriptor = associatedTypeWitnessThunk(
            requirementsBase: materialize(Self.inImageOuterRequirementsBase, into: register(3)),
            descriptor: materialize(Self.unnamedInImageDescriptor, into: register(4))
        )
        #expect(evaluatedWithAssociatedTypes(unnamedDescriptor) == nil)
        let unnamedRequirementsBase = associatedTypeWitnessThunk(
            requirementsBase: materialize(Self.unnamedInImageDescriptor, into: register(3)),
            descriptor: materialize(Self.inImageOuterInner, into: register(4))
        )
        #expect(evaluatedWithAssociatedTypes(unnamedRequirementsBase) == nil)
    }

    /// `swift_getAssociatedConformanceWitness` yields a witness table: no
    /// type, but a word an accessor's witness-table slot takes, so the
    /// accessor still names its type.
    @Test func associatedConformanceWitnessYieldsAWitnessTable() {
        var conformance = ThunkTypeEvaluator(environment: associatedTypeEnvironment, instructions: sequence([
            .loadPairFromMemory(first: register(1), second: register(0), base: register(0), displacement: 0, adjustsBase: false),
            .call(target: Self.associatedConformanceWitness),
            .returnFromFunction,
        ]))
        let outcome = conformance.run(policy: .assumeConditionFalse)
        #expect(conformance.value(of: register(0)) == .witnessTable)
        #expect(outcome.result == nil)

        // `TagTrait<A.Element>`, its witness table from the conformance call.
        let instructions = sequence([
            .loadPairFromMemory(first: register(2), second: register(1), base: register(0), displacement: 0, adjustsBase: false),
        ] + loadSlot(Self.asyncSequenceRequirementsBaseSlot, into: register(3))
            + loadSlot(Self.asyncSequenceElementSlot, into: register(4)) + [
            .moveImmediate(destination: register(0), value: 0xFF),
            .call(target: Self.associatedTypeWitness),
            .moveRegister(destination: register(19), source: register(0)),
            .call(target: Self.associatedConformanceWitness),
            .moveRegister(destination: register(2), source: register(0)),
            .moveRegister(destination: register(1), source: register(19)),
            .moveImmediate(destination: register(0), value: 0),
            .call(target: Self.tagTraitAccessor),
            .returnFromFunction,
        ])
        #expect(evaluatedWithAssociatedTypes(instructions) == .bound(
            accessorAddress: Self.tagTraitAccessor,
            typeArguments: [Self.asyncSequenceElementOfArgument]
        ))
    }

    // MARK: - Tuple type metadata

    private static let tupleTypeMetadata2: UInt64 = 0x2000_0F00
    private static let tupleTypeMetadata3: UInt64 = 0x2000_1000
    private static let tupleTypeMetadata: UInt64 = 0x2000_1100
    /// Constant labels strings in the image, as IRGen emits them: every
    /// element's label followed by a space, an empty label for an element
    /// without one.
    private static let firstAndSecondLabels: UInt64 = 0x7D00_0100
    private static let firstLabelOnly: UInt64 = 0x7D00_0110
    private static let oneLabel: UInt64 = 0x7D00_0120
    private static let threeLabels: UInt64 = 0x7D00_0130
    private static let labelsWithoutTheLastSpace: UInt64 = 0x7D00_0140
    private static let rawIdentifierLabel: UInt64 = 0x7D00_0150
    /// An address the environment reads no string at.
    private static let unreadableLabels: UInt64 = 0x7D00_0160

    private var tupleTypeEnvironment: TabledEnvironment {
        var environment = dataSymbolEnvironment
        environment.callees[Self.tupleTypeMetadata2] = .tupleTypeMetadata(.elementsInRegisters(count: 2))
        environment.callees[Self.tupleTypeMetadata3] = .tupleTypeMetadata(.elementsInRegisters(count: 3))
        environment.callees[Self.tupleTypeMetadata] = .tupleTypeMetadata(.elementBuffer)
        environment.cStringsByAddress = [
            Self.firstAndSecondLabels: "first second ",
            Self.firstLabelOnly: "first  ",
            Self.oneLabel: "first ",
            Self.threeLabels: "first second third ",
            Self.labelsWithoutTheLastSpace: "first second",
            // SE-0451 keeps a raw identifier's backticks in the string, a
            // space inside it spelled U+00A0.
            Self.rawIdentifierLabel: "`first\u{a0}label` second ",
        ]
        return environment
    }

    private func evaluatedWithTupleTypes(_ instructions: [ThunkInstruction]) -> ThunkTypeExpression? {
        var evaluator = ThunkTypeEvaluator(environment: tupleTypeEnvironment, instructions: instructions)
        return evaluator.run(policy: .assumeConditionFalse).result
    }

    /// `adrp` / `add` onto the constant at `address`, into `destination`.
    private func constantAddress(_ address: UInt64, into destination: ThunkRegister) -> [ThunkOperation] {
        [
            .materializePageAddress(destination: destination, pageBaseAddress: address & ~0xFFF),
            .addImmediate(destination: destination, source: destination, addend: Int64(address & 0xFFF)),
        ]
    }

    private static let int = ThunkTypeExpression.namedByMetadataSymbol(symbolName: "_$sSiN")
    private static let unit = ThunkTypeExpression.namedByMetadataSymbol(symbolName: "_$sytN")

    /// `swift_getTupleTypeMetadata2(request, element0, element1, labels,
    /// proposedWitnesses)`: the elements in `x1` and `x2`, in order, and
    /// no labels for a null `x3` — the probe's `Mutex<(Element, Int)?>`
    /// passes the owner's argument and `Int`'s bound metadata, and hands
    /// the tuple on. An element nobody can name leaves the tuple unread.
    @Test func tupleOfTwoReadsElementsFromRegisters() {
        let pair = sequence([
            .loadFromMemory(destination: register(19), base: register(0), displacement: 0),
        ] + intMetadata(into: register(2)) + [
            .moveRegister(destination: register(1), source: register(19)),
            .moveImmediate(destination: register(3), value: 0),
            .moveImmediate(destination: register(4), value: 0),
            .moveImmediate(destination: register(0), value: 0xFF),
            .call(target: Self.tupleTypeMetadata2),
            .moveRegister(destination: register(1), source: register(0)),
            .moveImmediate(destination: register(0), value: 0),
            .call(target: Self.mutexAccessor),
            .returnFromFunction,
        ])
        #expect(evaluatedWithTupleTypes(pair) == .bound(
            accessorAddress: Self.mutexAccessor,
            typeArguments: [.tuple([.init(type: .argument(index: 0)), .init(type: Self.int)])]
        ))

        // `(Element, ())`: `()` is the bound `$sytN` plus 8.
        let unitElement = sequence([
            .loadFromMemory(destination: register(1), base: register(0), displacement: 0),
        ] + emptyTupleMetadata(into: register(2)) + [
            .moveImmediate(destination: register(3), value: 0),
            .moveImmediate(destination: register(0), value: 0xFF),
            .branch(target: Self.tupleTypeMetadata2),
        ])
        #expect(evaluatedWithTupleTypes(unitElement) == .tuple([.init(type: .argument(index: 0)), .init(type: Self.unit)]))

        let unknownElement = sequence(intMetadata(into: register(2)) + [
            .moveImmediate(destination: register(1), value: 0x1234),
            .moveImmediate(destination: register(3), value: 0),
            .moveImmediate(destination: register(0), value: 0xFF),
            .call(target: Self.tupleTypeMetadata2),
            .returnFromFunction,
        ])
        #expect(evaluatedWithTupleTypes(unknownElement) == nil)
    }

    /// `swift_getTupleTypeMetadata3` takes the third element in `x3` and
    /// the labels in `x4`.
    @Test func tupleOfThreeReadsElementsFromRegisters() {
        func call(labels: [ThunkOperation]) -> [ThunkInstruction] {
            sequence([
                .loadPairFromMemory(first: register(1), second: register(3), base: register(0), displacement: 0, adjustsBase: false),
            ] + intMetadata(into: register(2)) + labels + [
                .moveImmediate(destination: register(0), value: 0xFF),
                .call(target: Self.tupleTypeMetadata3),
                .returnFromFunction,
            ])
        }
        #expect(evaluatedWithTupleTypes(call(labels: [.moveImmediate(destination: register(4), value: 0)])) == .tuple([
            .init(type: .argument(index: 0)),
            .init(type: Self.int),
            .init(type: .argument(index: 1)),
        ]))
        #expect(evaluatedWithTupleTypes(call(labels: constantAddress(Self.threeLabels, into: register(4)))) == .tuple([
            .init(label: "first", type: .argument(index: 0)),
            .init(label: "second", type: Self.int),
            .init(label: "third", type: .argument(index: 1)),
        ]))
        // The register a two-element call would read the labels from is
        // an element here; `x4` unknown is no labels nobody can vouch for.
        #expect(evaluatedWithTupleTypes(call(labels: [])) == nil)
    }

    /// The labels string splits at its spaces, one label per element,
    /// each followed by a space; an empty one is an element without a
    /// label.
    @Test func labelsStringSplitsIntoLabels() {
        func pair(labels address: UInt64) -> ThunkTypeExpression? {
            evaluatedWithTupleTypes(sequence([
                .loadFromMemory(destination: register(1), base: register(0), displacement: 0),
            ] + intMetadata(into: register(2)) + constantAddress(address, into: register(3)) + [
                .moveImmediate(destination: register(0), value: 0xFF),
                .call(target: Self.tupleTypeMetadata2),
                .returnFromFunction,
            ]))
        }
        #expect(pair(labels: Self.firstAndSecondLabels) == .tuple([
            .init(label: "first", type: .argument(index: 0)),
            .init(label: "second", type: Self.int),
        ]))
        #expect(pair(labels: Self.firstLabelOnly) == .tuple([
            .init(label: "first", type: .argument(index: 0)),
            .init(type: Self.int),
        ]))
    }

    /// A labels string that does not label exactly the elements leaves the
    /// tuple unread — too few labels, too many, a last label without its
    /// space — and so does one that cannot be read, a register holding no
    /// constant, and a raw identifier label, whose escaping this does not
    /// model.
    @Test func labelCountMismatchAnswersNil() {
        func pair(labels: [ThunkOperation]) -> ThunkTypeExpression? {
            evaluatedWithTupleTypes(sequence([
                .loadFromMemory(destination: register(1), base: register(0), displacement: 0),
            ] + intMetadata(into: register(2)) + labels + [
                .moveImmediate(destination: register(0), value: 0xFF),
                .call(target: Self.tupleTypeMetadata2),
                .returnFromFunction,
            ]))
        }
        #expect(pair(labels: constantAddress(Self.firstAndSecondLabels, into: register(3))) != nil, "the premise: the labels read")
        #expect(pair(labels: constantAddress(Self.oneLabel, into: register(3))) == nil, "one label for two elements")
        #expect(pair(labels: constantAddress(Self.threeLabels, into: register(3))) == nil, "three labels for two elements")
        #expect(pair(labels: constantAddress(Self.labelsWithoutTheLastSpace, into: register(3))) == nil, "no space after the last label")
        #expect(pair(labels: constantAddress(Self.unreadableLabels, into: register(3))) == nil, "an unreadable string")
        #expect(pair(labels: constantAddress(Self.rawIdentifierLabel, into: register(3))) == nil, "a raw identifier label")
        #expect(pair(labels: [.loadFromMemory(destination: register(3), base: register(0), displacement: 8)]) == nil, "a register nobody knows")
        #expect(pair(labels: [.moveImmediate(destination: register(3), value: 0x40)]) == nil, "a non-null immediate")
    }

    /// `swift_getTupleTypeMetadata(request, flags, elements, labels,
    /// proposedWitnesses)` takes the element count from the flags in `x1`
    /// and the elements from the stack buffer `x2` points at.
    @Test func generalTupleEntryReadsTheElementBuffer() {
        func call(flags: Int64 = 4, buffer: ThunkOperation = .addImmediate(destination: register(2), source: .stackPointer, addend: 8), labels: [ThunkOperation] = [.moveImmediate(destination: register(3), value: 0)]) -> ThunkTypeExpression? {
            evaluatedWithTupleTypes(sequence([
                .addImmediate(destination: .stackPointer, source: .stackPointer, addend: -48),
                .loadPairFromMemory(first: register(20), second: register(21), base: register(0), displacement: 0, adjustsBase: false),
            ] + intMetadata(into: register(22)) + [
                .storeToMemory(source: register(20), base: .stackPointer, displacement: 8),
                .storePairToMemory(first: register(22), second: register(21), base: .stackPointer, displacement: 16, adjustsBase: false),
                .storeToMemory(source: register(22), base: .stackPointer, displacement: 32),
                buffer,
            ] + labels + [
                .moveImmediate(destination: register(1), value: flags),
                .moveImmediate(destination: register(0), value: 0xFF),
                .call(target: Self.tupleTypeMetadata),
                .addImmediate(destination: .stackPointer, source: .stackPointer, addend: 48),
                .returnFromFunction,
            ]))
        }
        #expect(call() == .tuple([
            .init(type: .argument(index: 0)),
            .init(type: Self.int),
            .init(type: .argument(index: 1)),
            .init(type: Self.int),
        ]))
        // The count takes the labels with it; the buffer is no business
        // of theirs.
        let labelled = call(flags: 3, labels: constantAddress(Self.threeLabels, into: register(3)))
        #expect(labelled == .tuple([
            .init(label: "first", type: .argument(index: 0)),
            .init(label: "second", type: Self.int),
            .init(label: "third", type: .argument(index: 1)),
        ]))
        #expect(call(flags: 5) == nil, "more elements than were stored")
        #expect(call(buffer: .moveImmediate(destination: register(2), value: 0x40)) == nil, "a buffer that is not on the stack")
        #expect(call(flags: 0x2_0004) == nil, "a flag bit the runtime does not define")
        #expect(call(flags: Int64(bitPattern: 0x8000_0000_0000_0004)) == nil, "the top bit of the 64-bit word")
        // The compiler builds `()` and a one-element tuple without the
        // runtime; a call that asks for one was misread.
        #expect(call(flags: 0) == nil)
        #expect(call(flags: 1) == nil)
        // Flags nobody knows.
        let unknownFlags = evaluatedWithTupleTypes(sequence([
            .addImmediate(destination: .stackPointer, source: .stackPointer, addend: -16),
            .loadPairFromMemory(first: register(20), second: register(21), base: register(0), displacement: 0, adjustsBase: false),
            .storePairToMemory(first: register(20), second: register(21), base: .stackPointer, displacement: 0, adjustsBase: false),
            .addImmediate(destination: register(2), source: .stackPointer, addend: 0),
            .moveImmediate(destination: register(3), value: 0),
            .loadFromMemory(destination: register(1), base: register(0), displacement: 16),
            .moveImmediate(destination: register(0), value: 0xFF),
            .call(target: Self.tupleTypeMetadata),
            .addImmediate(destination: .stackPointer, source: .stackPointer, addend: 16),
            .returnFromFunction,
        ]))
        #expect(unknownFlags == nil)
    }

    /// Labels the flags call non-constant — built at run time, for a
    /// tuple whose labels come from a parameter pack — leave the tuple
    /// unread, even with a constant string in `x3`.
    @Test func nonConstantLabelsAnswerNil() {
        func call(flags: Int64) -> ThunkTypeExpression? {
            evaluatedWithTupleTypes(sequence([
                .addImmediate(destination: .stackPointer, source: .stackPointer, addend: -32),
                .loadPairFromMemory(first: register(20), second: register(21), base: register(0), displacement: 0, adjustsBase: false),
                .storePairToMemory(first: register(20), second: register(21), base: .stackPointer, displacement: 0, adjustsBase: false),
            ] + intMetadata(into: register(22)) + [
                .storeToMemory(source: register(22), base: .stackPointer, displacement: 16),
                .addImmediate(destination: register(2), source: .stackPointer, addend: 0),
            ] + constantAddress(Self.threeLabels, into: register(3)) + [
                .moveImmediate(destination: register(1), value: flags),
                .moveImmediate(destination: register(0), value: 0xFF),
                .call(target: Self.tupleTypeMetadata),
                .addImmediate(destination: .stackPointer, source: .stackPointer, addend: 32),
                .returnFromFunction,
            ]))
        }
        #expect(call(flags: 3) != nil, "the premise: constant labels read")
        #expect(call(flags: 0x1_0003) == nil)
    }

    // MARK: - Objective-C classes

    private static let objCOptSelf: UInt64 = 0x2000_1200
    private static let getInitializedObjCClass: UInt64 = 0x2000_1300
    private static let getObjCClassMetadata: UInt64 = 0x2000_1400
    private static let classReferencePage: UInt64 = 0x7E00_0000
    /// A class reference bound to another image's class by name (a
    /// standalone file's `__objc_classrefs` entry for `NSObject`).
    private static let boundClassReference: UInt64 = 0x7E00_0010
    /// A class reference rebased onto a class object of the image itself.
    private static let rebasedClassReference: UInt64 = 0x7E00_0018
    /// A slot rebased onto an address in the image that is no class object.
    private static let rebasedNonClassReference: UInt64 = 0x7E00_0020
    /// The class object a rebased class reference points at, and an
    /// address in the image that is none.
    private static let ownClassObject: UInt64 = 0x7E10_0000
    private static let notAClassObject: UInt64 = 0x7E10_0100
    private static let nsObjectClassSymbol = ThunkBoundDataSymbol(name: "_OBJC_CLASS_$_NSObject", kind: .objCClass)

    private var objCClassEnvironment: TabledEnvironment {
        var environment = dataSymbolEnvironment
        environment.callees[Self.objCOptSelf] = .objCClassObject
        environment.callees[Self.getInitializedObjCClass] = .objCClassObject
        environment.callees[Self.getObjCClassMetadata] = .objCClassMetadata
        environment.boundDataSymbolsBySlot[Self.boundClassReference] = Self.nsObjectClassSymbol
        environment.pointers[Self.rebasedClassReference] = Self.ownClassObject
        environment.pointers[Self.rebasedNonClassReference] = Self.notAClassObject
        environment.objCClassRuntimeNamesByAddress[Self.ownClassObject] = "_TtC4Main8Settings"
        return environment
    }

    /// The shape every OBJC thunk measured has — CleanShot X's shared
    /// helper, the probe's `$sSo8NSObjectCMa`: load the class reference,
    /// `objc_opt_self`, `swift_getObjCClassMetadata`. `realizing` is the
    /// call between the load and the metadata call; `adjustment` runs on
    /// `x0` after the load.
    private func objCClassMetadataThunk(
        classReference: UInt64,
        realizing: UInt64? = ThunkTypeEvaluatorTests.objCOptSelf,
        adjustment: [ThunkOperation] = []
    ) -> [ThunkInstruction] {
        // The slot's own page: the slots a refusal loads from lie on others.
        var operations: [ThunkOperation] = [
            .materializePageAddress(destination: register(8), pageBaseAddress: classReference & ~0xFFF),
            .loadFromMemory(destination: register(0), base: register(8), displacement: Int64(classReference & 0xFFF)),
        ]
        operations += adjustment
        if let realizing {
            operations.append(.call(target: realizing))
        }
        operations += [
            .call(target: Self.getObjCClassMetadata),
            .returnFromFunction,
        ]
        return sequence(operations)
    }

    private func evaluatedWithObjCClasses(_ instructions: [ThunkInstruction]) -> ThunkTypeExpression? {
        var evaluator = ThunkTypeEvaluator(environment: objCClassEnvironment, instructions: instructions)
        return evaluator.run(policy: .assumeConditionFalse).result
    }

    /// A class reference that binds to `_OBJC_CLASS_$_NSObject` is
    /// `NSObject`: the metadata `swift_getObjCClassMetadata` wraps around
    /// it is the class by its runtime name, which the node builder names
    /// under `__C` — and it is a type an accessor takes like any other.
    @Test func classReferenceBoundToObjCClassNamesItUnderC() async throws {
        #expect(evaluatedWithObjCClasses(objCClassMetadataThunk(classReference: Self.boundClassReference)) == .objCClass(runtimeName: "NSObject"))
        // Without the realizing call the reference is the class all the same.
        #expect(evaluatedWithObjCClasses(objCClassMetadataThunk(classReference: Self.boundClassReference, realizing: nil)) == .objCClass(runtimeName: "NSObject"))

        let mutexOfObject = sequence([
            .materializePageAddress(destination: register(8), pageBaseAddress: Self.classReferencePage),
            .loadFromMemory(destination: register(0), base: register(8), displacement: Int64(Self.boundClassReference - Self.classReferencePage)),
            .call(target: Self.objCOptSelf),
            .call(target: Self.getObjCClassMetadata),
            .moveRegister(destination: register(1), source: register(0)),
            .moveImmediate(destination: register(0), value: 0),
            .call(target: Self.mutexAccessor),
            .returnFromFunction,
        ])
        #expect(evaluatedWithObjCClasses(mutexOfObject) == .bound(accessorAddress: Self.mutexAccessor, typeArguments: [.objCClass(runtimeName: "NSObject")]))

        // How the class is named: `RuntimeBuiltTypeNodeTests`.

        // Anything but the class symbol itself is no class: the symbol with
        // an offset, a metadata symbol, a value nobody knows.
        #expect(evaluatedWithObjCClasses(objCClassMetadataThunk(
            classReference: Self.boundClassReference,
            adjustment: [.addImmediate(destination: register(0), source: register(0), addend: 8)]
        )) == nil)
        #expect(evaluatedWithObjCClasses(objCClassMetadataThunk(classReference: Self.intMetadataSlot)) == nil, "a type metadata symbol is no class reference")
        #expect(evaluatedWithObjCClasses(objCClassMetadataThunk(classReference: Self.unclassifiedDataSlot)) == nil)
        #expect(evaluatedWithObjCClasses(objCClassMetadataThunk(classReference: 0x7E00_0FF0)) == nil, "a slot nothing is known about")
    }

    /// `objc_opt_self` and `swift_getInitializedObjCClass` hand the class
    /// back: `x0` keeps what it held, a call's clobbers aside. The class
    /// object alone is no type metadata — a thunk returning it names
    /// nothing.
    @Test func objcOptSelfPassesTheClassThrough() {
        for realizing in [Self.objCOptSelf, Self.getInitializedObjCClass] {
            var evaluator = ThunkTypeEvaluator(environment: objCClassEnvironment, instructions: sequence([
                .materializePageAddress(destination: register(8), pageBaseAddress: Self.classReferencePage),
                .loadFromMemory(destination: register(0), base: register(8), displacement: Int64(Self.boundClassReference - Self.classReferencePage)),
                .moveImmediate(destination: register(2), value: 7),
                .call(target: realizing),
                .returnFromFunction,
            ]))
            let outcome = evaluator.run(policy: .assumeConditionFalse)
            #expect(evaluator.value(of: register(0)) == .boundDataSymbol(Self.nsObjectClassSymbol, addend: 0), "0x\(String(realizing, radix: 16))")
            #expect(evaluator.value(of: register(2)) == nil, "a call clobbers the caller-saved registers")
            #expect(outcome.result == nil)
            #expect(evaluatedWithObjCClasses(objCClassMetadataThunk(classReference: Self.boundClassReference, realizing: realizing)) == .objCClass(runtimeName: "NSObject"))
        }
    }

    /// A class reference that rebases onto a class object of the image is
    /// that class, by the runtime name the environment reads at its
    /// address; an address the environment names no class at is none.
    @Test func classReferenceRebasedIntoTheImageNamesItsRuntimeName() {
        #expect(evaluatedWithObjCClasses(objCClassMetadataThunk(classReference: Self.rebasedClassReference)) == .objCClass(runtimeName: "_TtC4Main8Settings"))
        #expect(evaluatedWithObjCClasses(objCClassMetadataThunk(classReference: Self.rebasedNonClassReference)) == nil)
        #expect(evaluatedWithObjCClasses(objCClassMetadataThunk(
            classReference: Self.rebasedClassReference,
            adjustment: [.addImmediate(destination: register(0), source: register(0), addend: 8)]
        )) == nil, "8 bytes into a class object")
    }

    /// A class reference in a dyld cache image to another image's class
    /// holds that class's address — the cache builder bound it — which the
    /// image's own class list does not hold. The other image exports the
    /// class object under its `_OBJC_CLASS_$_` symbol, and that names it;
    /// before, only the image's own classes were asked about, and the
    /// class reference named nothing. A symbol of another kind at the
    /// address, or the address of no symbol, names nothing still.
    @Test func classReferenceRebasedIntoAnotherCacheImageNamesItsExportedClass() {
        let foreignClassReference: UInt64 = 0x7E00_0028
        let foreignClassObject: UInt64 = 0x9E00_0000
        let foreignMetadataReference: UInt64 = 0x7E00_0030
        let foreignMetadata: UInt64 = 0x9E00_0100
        var environment = objCClassEnvironment
        environment.pointers[foreignClassReference] = foreignClassObject
        environment.dataSymbolsByAddress[foreignClassObject] = ThunkBoundDataSymbol(name: "_OBJC_CLASS_$_NSView", kind: .objCClass)
        environment.pointers[foreignMetadataReference] = foreignMetadata
        environment.dataSymbolsByAddress[foreignMetadata] = Self.intMetadataSymbol
        func evaluated(_ instructions: [ThunkInstruction]) -> ThunkTypeExpression? {
            var evaluator = ThunkTypeEvaluator(environment: environment, instructions: instructions)
            return evaluator.run(policy: .assumeConditionFalse).result
        }
        #expect(evaluated(objCClassMetadataThunk(classReference: foreignClassReference)) == .objCClass(runtimeName: "NSView"))
        #expect(evaluated(objCClassMetadataThunk(classReference: foreignMetadataReference)) == nil, "a metadata symbol is no class")
        #expect(evaluated(objCClassMetadataThunk(
            classReference: foreignClassReference,
            adjustment: [.addImmediate(destination: register(0), source: register(0), addend: 8)]
        )) == nil, "8 bytes into another image's class object")
    }
}
