import Foundation
import Testing
@testable import SwiftThunkAnalysis

/// What the analysis makes of a value it could not read, from synthesized
/// thunks: it must not name the type of the value beside it.
@Suite
struct ThunkUnreadValueTests {
    /// Two accessors and nothing else: any other function is unknown and
    /// cannot be decoded.
    private struct Environment: ThunkEvaluationEnvironment {
        func callee(at address: UInt64) -> ThunkCallee {
            switch address {
            case oneArgumentAccessor: .metadataAccessor(address: address, argumentSlots: [.type])
            case twoArgumentAccessor: .metadataAccessor(address: address, argumentSlots: [.type, .type])
            default: .unknown
            }
        }

        func pointer(at address: UInt64) -> UInt64? { nil }
        func slotSymbolName(at address: UInt64) -> String? { nil }
        func callee(boundInSlotAt slotAddress: UInt64) -> ThunkCallee { .unknown }
        func instructions(ofFunctionAt address: UInt64) -> [ThunkInstruction]? {
            let result = ThunkRegister(number: 0)
            let cacheAddress = ThunkRegister(number: 8)
            switch address {
            case framelessHelper:
                // `mov w0, #1; b <unnamed>`: outlined, in its caller's frame.
                return ThunkUnreadValueTests.sequence([
                    .moveImmediate(destination: result, value: 1),
                    .branch(target: unnamedFunction),
                ], startingAt: address)
            case framelessCachedAccessor:
                // A metadata accessor's warm way needs no frame.
                return ThunkUnreadValueTests.sequence([
                    .materializePageAddress(destination: cacheAddress, pageBaseAddress: cachePage),
                    .loadFromMemory(destination: result, base: cacheAddress, displacement: 0),
                    .branchIfZero(register: result, target: address + 4 * 4),
                    .returnFromFunction,
                    .call(target: unnamedFunction),
                    .returnFromFunction,
                ], startingAt: address)
            case framedCachedAccessor:
                return ThunkUnreadValueTests.sequence([
                    .addImmediate(destination: .stackPointer, source: .stackPointer, addend: -16),
                    .materializePageAddress(destination: cacheAddress, pageBaseAddress: cachePage),
                    .loadFromMemory(destination: result, base: cacheAddress, displacement: 0),
                    .branchIfZero(register: result, target: address + 6 * 4),
                    .addImmediate(destination: .stackPointer, source: .stackPointer, addend: 16),
                    .returnFromFunction,
                    .call(target: unnamedFunction),
                    .call(target: unnamedFunction),
                    .addImmediate(destination: .stackPointer, source: .stackPointer, addend: 16),
                    .returnFromFunction,
                ], startingAt: address)
            default:
                return nil
            }
        }
    }

    private static let oneArgumentAccessor: UInt64 = 0x2000_0000
    private static let twoArgumentAccessor: UInt64 = 0x2000_0100
    private static let unnamedFunction: UInt64 = 0x3000_0000
    private static let otherUnnamedFunction: UInt64 = 0x3000_0100
    private static let framelessHelper: UInt64 = 0x4000_0000
    private static let framelessCachedAccessor: UInt64 = 0x4000_0100
    private static let framedCachedAccessor: UInt64 = 0x4000_0200
    private static let cachePage: UInt64 = 0x5000

    private static func register(_ number: Int) -> ThunkRegister { ThunkRegister(number: number) }

    private static func sequence(_ operations: [ThunkOperation], startingAt start: UInt64 = 0x1000) -> [ThunkInstruction] {
        operations.enumerated().map { index, operation in
            ThunkInstruction(address: start + UInt64(index * 4), operation: operation, mnemonic: "test")
        }
    }

    private func register(_ number: Int) -> ThunkRegister { Self.register(number) }

    private static let firstArgumentBound = ThunkCandidate(
        reference: .constructed(.bound(accessorAddress: oneArgumentAccessor, typeArguments: [.argument(index: 0)])),
        condition: .unconditional
    )

    // MARK: - An arm nobody could read

    /// A version check with its name stripped and its arguments in no shape
    /// the analysis knows (`w3` comes from memory). The satisfied arm asks a
    /// function nobody knows; the other names a type, which was then the
    /// thunk's type on every system. The outliner may have put the check
    /// behind a helper that jumps to it, whose result is as unread.
    @Test(arguments: [true, false], [true, false])
    func aStrippedVersionCheckWithOneReadableArmAnswersNothing(decidesThroughSelect: Bool, callsThroughHelper: Bool) {
        let prefix: [ThunkOperation] = [
            .loadFromMemory(destination: register(19), base: register(0), displacement: 0),
            .moveImmediate(destination: register(0), value: 1),
            .moveImmediate(destination: register(1), value: 26),
            .moveImmediate(destination: register(2), value: 0),
            .materializePageAddress(destination: register(3), pageBaseAddress: Self.cachePage),
            .loadFromMemory(destination: register(3), base: register(3), displacement: 0),
            .call(target: callsThroughHelper ? Self.framelessHelper : Self.unnamedFunction),
        ]
        let instructions: [ThunkInstruction]
        if decidesThroughSelect {
            // Both candidates loaded first, one of them unread.
            instructions = Self.sequence(prefix + [
                .materializePageAddress(destination: register(8), pageBaseAddress: Self.cachePage),
                .loadFromMemory(destination: register(8), base: register(8), displacement: 8),
                .compareImmediate(register: register(0), value: 0),
                .conditionalSelect(destination: register(1), whenConditionHolds: register(19), otherwise: register(8), condition: .equal),
                .moveImmediate(destination: register(0), value: 0),
                .call(target: Self.oneArgumentAccessor),
                .returnFromFunction,
            ])
        } else {
            let notSatisfiedArm: UInt64 = 0x1000 + UInt64(prefix.count + 3) * 4
            instructions = Self.sequence(prefix + [
                .branchIfZero(register: register(0), target: notSatisfiedArm),
                .call(target: Self.otherUnnamedFunction),
                .returnFromFunction,
                // not satisfied
                .moveRegister(destination: register(1), source: register(19)),
                .moveImmediate(destination: register(0), value: 0),
                .call(target: Self.oneArgumentAccessor),
                .returnFromFunction,
            ])
        }
        let program = AccessorThunkAnalyzer.analyze(instructions: instructions, environment: Environment())
        #expect(program.candidates.isEmpty, "\(program.candidates)")
        #expect(program.limitations == [.selectionNotRecognized])
    }

    /// The case the one-arm rule is for: the thunk probes its cache, and the
    /// warm arm returns the word in it.
    @Test func aCacheProbeIsAnsweredByTheArmThatFillsIt() {
        let coldArm: UInt64 = 0x1000 + 5 * 4
        let program = AccessorThunkAnalyzer.analyze(instructions: Self.sequence([
            .loadFromMemory(destination: register(19), base: register(0), displacement: 0),
            .materializePageAddress(destination: register(8), pageBaseAddress: Self.cachePage),
            .loadFromMemory(destination: register(0), base: register(8), displacement: 0),
            .branchIfZero(register: register(0), target: coldArm),
            .returnFromFunction,
            // cold
            .moveRegister(destination: register(1), source: register(19)),
            .moveImmediate(destination: register(0), value: 0),
            .call(target: Self.oneArgumentAccessor),
            .returnFromFunction,
        ]), environment: Environment())
        #expect(program.candidates == [Self.firstArgumentBound])
    }

    // MARK: - A result that was replaced

    /// What an arm returns after its one call.
    enum ReturnedValue: CaseIterable {
        case resultOfTheCall
        case loadedWord
        /// What a call made before the version check returned, kept in a
        /// callee-saved register: unread too, and not this call's.
        case resultOfAnEarlierCall
    }

    /// `__isPlatformVersionAtLeast(1, 26, 0, 0)` and an arm that makes one
    /// call, then returns another value. The call's function was taken for
    /// the accessor of the type the arm returns.
    @Test(arguments: ReturnedValue.allCases)
    func anArmReturningAnotherValueThanItsCallsIsNotNamedAfterTheCall(returnedValue: ReturnedValue) {
        let replacesResult = returnedValue != .resultOfTheCall
        let notSatisfiedArm: UInt64 = 0x1000 + 12 * 4
        let lastOperation: ThunkOperation = switch returnedValue {
        case .resultOfTheCall: .moveImmediate(destination: register(1), value: 0)
        case .loadedWord: .loadFromMemory(destination: register(0), base: register(20), displacement: 0)
        case .resultOfAnEarlierCall: .moveRegister(destination: register(0), source: register(19))
        }
        let program = AccessorThunkAnalyzer.analyze(instructions: Self.sequence([
            .call(target: Self.otherUnnamedFunction + 0x80),
            .moveRegister(destination: register(19), source: register(0)),
            .moveImmediate(destination: register(0), value: 1),
            .moveImmediate(destination: register(1), value: 26),
            .moveImmediate(destination: register(2), value: 0),
            .moveImmediate(destination: register(3), value: 0),
            .call(target: Self.unnamedFunction),
            .branchIfZero(register: register(0), target: notSatisfiedArm),
            .moveImmediate(destination: register(0), value: 255),
            .call(target: Self.otherUnnamedFunction),
            lastOperation,
            .returnFromFunction,
            // not satisfied
            .moveImmediate(destination: register(0), value: 255),
            .call(target: Self.otherUnnamedFunction + 0x40),
            .returnFromFunction,
        ]), environment: Environment())
        let expectedReferences: [ThunkCandidate.Reference] = (replacesResult ? [] : [.metadataAccessor(address: Self.otherUnnamedFunction)])
            + [.metadataAccessor(address: Self.otherUnnamedFunction + 0x40)]
        #expect(program.candidates.map(\.reference) == expectedReferences)
        #expect(program.limitations.isEmpty == !replacesResult, "\(program.limitations)")
    }

    /// The arm's one call is to a function that decodes and whose type cannot
    /// be read: an accessor without a name, which returns the word in its
    /// cache. The word is that call's result, and the call names the type.
    @Test(arguments: [framelessCachedAccessor, framedCachedAccessor])
    func anArmReturningItsCallsCachedWordIsNamedAfterTheCall(accessor: UInt64) {
        let notSatisfiedArm: UInt64 = 0x1000 + 9 * 4
        let program = AccessorThunkAnalyzer.analyze(instructions: Self.sequence([
            .moveImmediate(destination: register(0), value: 1),
            .moveImmediate(destination: register(1), value: 26),
            .moveImmediate(destination: register(2), value: 0),
            .moveImmediate(destination: register(3), value: 0),
            .call(target: Self.unnamedFunction),
            .branchIfZero(register: register(0), target: notSatisfiedArm),
            .moveImmediate(destination: register(0), value: 255),
            .call(target: accessor),
            .returnFromFunction,
            // not satisfied
            .moveImmediate(destination: register(0), value: 255),
            .call(target: Self.otherUnnamedFunction),
            .returnFromFunction,
        ]), environment: Environment())
        #expect(program.candidates.map(\.reference) == [.metadataAccessor(address: accessor), .metadataAccessor(address: Self.otherUnnamedFunction)], "\(program.limitations)")
    }

    // MARK: - A pair loaded over its own base

    /// `ldp x0, x1, [x0]`: both words are read from the address `x0` held
    /// before.
    @Test(arguments: [0, 1])
    func aPairLoadedOverItsBaseReadsBothWords(baseRegisterNumber: Int) {
        let base = register(baseRegisterNumber)
        var evaluator = ThunkTypeEvaluator(environment: Environment(), instructions: Self.sequence([
            .moveRegister(destination: base, source: register(0)),
            .loadPairFromMemory(first: register(baseRegisterNumber), second: register(9), base: base, displacement: 0, adjustsBase: false),
            .moveRegister(destination: register(1), source: register(baseRegisterNumber)),
            .moveRegister(destination: register(2), source: register(9)),
            .moveImmediate(destination: register(0), value: 0),
            .call(target: Self.twoArgumentAccessor),
            .returnFromFunction,
        ]))
        let outcome = evaluator.run(policy: .assumeConditionFalse)
        #expect(outcome.result == .bound(accessorAddress: Self.twoArgumentAccessor, typeArguments: [.argument(index: 0), .argument(index: 1)]))
    }

    // MARK: - A type that doubles

    /// Each round hands the accessor its own result twice. Forty rounds fit
    /// in one function and make a term of 2^40 nodes: comparing the two runs'
    /// terms never ended. In a child process, which an alarm ends.
    @Test func aTypeThatDoublesWithEveryCallIsGivenUp() async {
        await #expect(processExitsWith: .success) {
            alarm(30)
            var operations: [ThunkOperation] = [
                .loadFromMemory(destination: Self.register(19), base: Self.register(0), displacement: 0),
                .moveRegister(destination: Self.register(0), source: Self.register(19)),
            ]
            for _ in 0 ..< 40 {
                operations += [
                    .moveRegister(destination: Self.register(1), source: Self.register(0)),
                    .moveRegister(destination: Self.register(2), source: Self.register(0)),
                    .call(target: Self.twoArgumentAccessor),
                ]
            }
            operations.append(.returnFromFunction)
            let program = AccessorThunkAnalyzer.analyze(instructions: Self.sequence(operations), environment: Environment())
            exit(program.candidates.isEmpty ? EXIT_SUCCESS : 2)
        }
    }
}
