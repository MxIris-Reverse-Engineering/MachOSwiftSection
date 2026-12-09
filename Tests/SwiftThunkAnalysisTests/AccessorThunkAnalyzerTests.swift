import Foundation
import Testing
@testable import SwiftThunkAnalysis

/// The shape recognizer's contract, driven from synthesized instruction
/// sequences.
///
/// Synthesized rather than read out of a framework on purpose: the real thunks
/// move with every OS build, and what needs pinning is how a *shape* is read,
/// not what SwiftUI happened to contain on one machine. The sequences below
/// are transcriptions of the three shapes measured on the macOS 26 shared
/// cache — see the evolution proposal's research section for the disassembly
/// they came from.
@Suite
struct AccessorThunkAnalyzerTests {
    // MARK: - Builders

    private func instruction(_ operation: ThunkOperation, at address: UInt64, mnemonic: String = "test") -> ThunkInstruction {
        ThunkInstruction(address: address, operation: operation, mnemonic: mnemonic)
    }

    private func register(_ number: Int) -> ThunkRegister { ThunkRegister(number: number) }

    /// The prologue every measured thunk shares: four immediates into `w0`–`w3`
    /// followed by the call to `__isPlatformVersionAtLeast`.
    private func availabilityCheckInstructions(
        platform: Int64 = 1,
        major: Int64 = 26,
        minor: Int64 = 0,
        patch: Int64 = 0,
        checkFunctionAddress: UInt64 = 0x1B67570E4,
        startingAt startAddress: UInt64
    ) -> [ThunkInstruction] {
        [
            instruction(.moveImmediate(destination: register(0), value: platform), at: startAddress),
            instruction(.moveImmediate(destination: register(1), value: major), at: startAddress + 4),
            instruction(.moveImmediate(destination: register(2), value: minor), at: startAddress + 8),
            instruction(.moveImmediate(destination: register(3), value: patch), at: startAddress + 12),
            instruction(.call(target: checkFunctionAddress), at: startAddress + 16),
        ]
    }

    // MARK: - Shape 1: cmp + csel

    /// The one accessor the `csel` shape tail-calls with its selection.
    private static let modifiedContentAccessor: UInt64 = 0x1B6DD4A68

    /// Knows that accessor and nothing else.
    private struct ConditionalSelectEnvironment: ThunkEvaluationEnvironment {
        func callee(at address: UInt64) -> ThunkCallee {
            address == modifiedContentAccessor ? .metadataAccessor(address: address, argumentSlots: [.type, .type]) : .unknown
        }

        func pointer(at address: UInt64) -> UInt64? { nil }
        func slotSymbolName(at address: UInt64) -> String? { nil }
    }

    /// `SwiftUI.ResolvedMenuStyle.Body`'s shape: two metadata addresses
    /// materialized by `adrp` / `add`, selected with `csel … eq` after
    /// `cmp w0, #0`, and handed — with the thunk's first argument — to
    /// `ModifiedContent`'s accessor in a tail call. The first landing read
    /// the two `csel` operands as the whole answer and so dropped the
    /// `ModifiedContent<…>` around them; the tail call is the answer.
    private func conditionalSelectThunk(condition: ThunkCondition = .equal) -> [ThunkInstruction] {
        var instructions = [instruction(.loadFromMemory(destination: register(19), base: register(0), displacement: 0), at: 0x0FFC)]
        instructions += availabilityCheckInstructions(startingAt: 0x1000)
        instructions += [
            instruction(.materializePageAddress(destination: register(8), pageBaseAddress: 0x1F22C5000), at: 0x1014),
            instruction(.addImmediate(destination: register(8), source: register(8), addend: 0x810), at: 0x1018),
            instruction(.materializePageAddress(destination: register(9), pageBaseAddress: 0x1F22C5000), at: 0x101C),
            instruction(.addImmediate(destination: register(9), source: register(9), addend: 0x888), at: 0x1020),
            instruction(.compareImmediate(register: register(0), value: 0), at: 0x1024),
            instruction(
                .conditionalSelect(
                    destination: register(2),
                    whenConditionHolds: register(9),
                    otherwise: register(8),
                    condition: condition
                ),
                at: 0x1028
            ),
            instruction(.moveRegister(destination: register(1), source: register(19)), at: 0x102C),
            instruction(.moveImmediate(destination: register(0), value: 0), at: 0x1030),
            instruction(.branch(target: Self.modifiedContentAccessor), at: 0x1034),
        ]
        return instructions
    }

    private func modifiedContent(around selected: UInt64) -> ThunkCandidate.Reference {
        .constructed(.bound(
            accessorAddress: Self.modifiedContentAccessor,
            typeArguments: [.argument(index: 0), .constantMetadata(address: selected)]
        ))
    }

    private func analyzeConditionalSelectThunk(condition: ThunkCondition = .equal) -> AccessorThunkProgram {
        AccessorThunkAnalyzer.analyze(instructions: conditionalSelectThunk(condition: condition), environment: ConditionalSelectEnvironment())
    }

    @Test func readsTheVersionTheThunkChecks() throws {
        let program = analyzeConditionalSelectThunk()
        let check = try #require(program.availabilityCheck)
        #expect(check.platform == 1)
        #expect(check.major == 26)
        #expect(check.minor == 0)
        #expect(check.patch == 0)
        #expect(check.checkFunctionAddress == 0x1B67570E4)
    }

    /// The `eq` branch is the one where the check returned **false**: the
    /// comparison is against zero on the check's own result. Getting this
    /// backwards would attribute each type to the wrong OS version — an error
    /// no amount of reading the output would reveal, since both answers are
    /// real types.
    @Test func attributesTheEqualBranchToTheOlderPlatform() throws {
        let program = analyzeConditionalSelectThunk()
        #expect(program.limitations.isEmpty)
        #expect(program.candidates.count == 2)

        let satisfied = try #require(program.candidates.first { $0.condition == .availabilitySatisfied })
        let notSatisfied = try #require(program.candidates.first { $0.condition == .availabilityNotSatisfied })
        // `csel x2, x9, x8, eq` — x9 when equal (check returned false), x8 otherwise.
        #expect(satisfied.reference == modifiedContent(around: 0x1F22C5810))
        #expect(notSatisfied.reference == modifiedContent(around: 0x1F22C5888))
    }

    /// With `ne` the roles swap; the analysis must follow the condition code
    /// rather than the operand order.
    @Test func swapsTheBranchesForNotEqual() throws {
        let program = analyzeConditionalSelectThunk(condition: .notEqual)
        let satisfied = try #require(program.candidates.first { $0.condition == .availabilitySatisfied })
        #expect(satisfied.reference == modifiedContent(around: 0x1F22C5888))
    }

    /// A condition the decoder does not model must produce no candidates at
    /// all — a coin flip between two real types is worse than a placeholder.
    @Test func refusesToGuessAnUnmodelledCondition() throws {
        let program = analyzeConditionalSelectThunk(condition: .unsupported)
        #expect(program.candidates.isEmpty)
        #expect(program.limitations == [.unsupportedConditionCode])
    }

    /// The satisfied branch is first, so a caller wanting "what this OS does"
    /// can take `candidates.first`.
    @Test func ordersTheSatisfiedBranchFirst() throws {
        let program = analyzeConditionalSelectThunk()
        #expect(program.candidates.first?.condition == .availabilitySatisfied)
    }

    /// The tail call's callee is what names the type; a `csel` whose
    /// selection flows into a callee the environment cannot name yields
    /// nothing — the first landing's reading, which reported the two
    /// selected metadata records themselves, printed `ResolvedMenuStyle.Body`
    /// without the `ModifiedContent<…>` the thunk actually returns.
    @Test func doesNotReportTheSelectionWhenTheTailCallIsUnknown() throws {
        let program = AccessorThunkAnalyzer.analyze(instructions: conditionalSelectThunk())
        #expect(program.candidates.isEmpty)
        #expect(program.limitations == [.selectionNotRecognized])
    }

    // MARK: - Shape 2: cbz splitting into two single-lookup branches

    /// `SwiftUI.OnModifierKeysChangedModifier.Body`'s shape: `cbz w0` past the
    /// satisfied branch, each branch calling one metadata accessor.
    private func branchSplitThunk(unsatisfiedBranchCallCount: Int = 1) -> [ThunkInstruction] {
        var instructions = availabilityCheckInstructions(major: 26, minor: 4, startingAt: 0x2000)
        let unsatisfiedBranchAddress: UInt64 = 0x2028
        // Both branches join at the `ret`, which sits after however many
        // calls the unsatisfied branch makes.
        let returnAddress = unsatisfiedBranchAddress + 4 + UInt64(unsatisfiedBranchCallCount * 4)
        instructions += [
            instruction(.branchIfZero(register: register(0), target: unsatisfiedBranchAddress), at: 0x2014),
            // Satisfied branch.
            instruction(.moveImmediate(destination: register(0), value: 255), at: 0x2018),
            instruction(.call(target: 0x1B6D2F858), at: 0x201C),
            instruction(.branch(target: returnAddress), at: 0x2020),
            instruction(.unmodelled(writtenRegisters: []), at: 0x2024),
            // Unsatisfied branch.
            instruction(.moveImmediate(destination: register(0), value: 255), at: unsatisfiedBranchAddress),
        ]
        var nextAddress = unsatisfiedBranchAddress + 4
        for callIndex in 0 ..< unsatisfiedBranchCallCount {
            instructions.append(instruction(.call(target: 0x1B6D2F838 + UInt64(callIndex * 0x20)), at: nextAddress))
            nextAddress += 4
        }
        instructions.append(instruction(.returnFromFunction, at: nextAddress))
        return instructions
    }

    @Test func readsBothBranchesOfASplitThunk() throws {
        let program = AccessorThunkAnalyzer.analyze(instructions: branchSplitThunk())
        #expect(program.limitations.isEmpty)
        #expect(program.availabilityCheck?.minor == 4)

        let satisfied = try #require(program.candidates.first { $0.condition == .availabilitySatisfied })
        let notSatisfied = try #require(program.candidates.first { $0.condition == .availabilityNotSatisfied })
        // `cbz` jumps when the check returned false, so the fall-through is the
        // satisfied branch.
        #expect(satisfied.reference == .metadataAccessor(address: 0x1B6D2F858))
        #expect(notSatisfied.reference == .metadataAccessor(address: 0x1B6D2F838))
    }

    /// `SwiftUI.DefinesSearchCompletionModifier.Body`'s shape: one branch
    /// *builds* its type through a chain of calls instead of looking one up.
    ///
    /// That branch must contribute no candidate. Taking its first call would
    /// name an intermediate — a real, fully-qualified, wrong type, which is the
    /// failure mode that made the opaque-argument bug invisible for so long.
    /// The analyzer still reports the other branch; it is the reader that
    /// refuses to present it alone (`AvailabilityArmCompletenessTests`).
    @Test func refusesABranchThatBuildsRatherThanLooksUp() throws {
        let program = AccessorThunkAnalyzer.analyze(instructions: branchSplitThunk(unsatisfiedBranchCallCount: 4))

        #expect(program.candidates.count == 1)
        #expect(program.candidates.first?.condition == .availabilitySatisfied)
        #expect(program.limitations == [.branchIsNotASingleLookup(condition: .availabilityNotSatisfied, callCount: 4)])
    }

    /// iOS 26.5 simulator SwiftUI's `OnModifierKeysChangedModifier.Body`:
    /// each arm looks one type up, then the arms join and hand the result to
    /// `ModifiedContent`'s accessor with a tail `b` through a GOT bind the
    /// environment cannot name. The shared tail is part of each arm, and a
    /// tail call is a call, so neither arm is a single lookup: falling back
    /// to the one `bl` would print the intermediate `_TaskModifier2` for a
    /// `Body` that is really `ModifiedContent<…, _TaskModifier2>`.
    @Test func refusesAnArmWhoseSharedTailCallsSomethingElse() throws {
        var instructions = availabilityCheckInstructions(major: 26, minor: 4, startingAt: 0x2000)
        let unsatisfiedBranchAddress: UInt64 = 0x2024
        let joinAddress: UInt64 = 0x202C
        instructions += [
            instruction(.branchIfZero(register: register(0), target: unsatisfiedBranchAddress), at: 0x2014),
            // Satisfied branch: one lookup, then jump to the shared tail.
            instruction(.moveImmediate(destination: register(0), value: 255), at: 0x2018),
            instruction(.call(target: 0x1B6D2F858), at: 0x201C),
            instruction(.branch(target: joinAddress), at: 0x2020),
            // Unsatisfied branch: one lookup, falling through into the tail.
            instruction(.moveImmediate(destination: register(0), value: 255), at: unsatisfiedBranchAddress),
            instruction(.call(target: 0x1B6D2F838), at: 0x2028),
            // The shared tail: the looked-up type becomes an argument.
            instruction(.moveRegister(destination: register(2), source: register(0)), at: joinAddress),
            instruction(.moveImmediate(destination: register(0), value: 0), at: 0x2030),
            instruction(.branch(target: 0x1B6DD4A68), at: 0x2034),
        ]
        let program = AccessorThunkAnalyzer.analyze(instructions: instructions)
        #expect(program.availabilityCheck?.minor == 4)
        #expect(program.candidates.isEmpty, "\(program.candidates)")
        #expect(program.limitations == [
            .branchIsNotASingleLookup(condition: .availabilitySatisfied, callCount: 2),
            .branchIsNotASingleLookup(condition: .availabilityNotSatisfied, callCount: 2),
        ])
    }

    /// An arm whose one call goes through a register has no target the
    /// fallback could name, so it is not a single lookup either.
    @Test func refusesAnArmWhoseOnlyCallIsThroughARegister() throws {
        var instructions = availabilityCheckInstructions(major: 26, minor: 4, startingAt: 0x2000)
        let unsatisfiedBranchAddress: UInt64 = 0x2024
        instructions += [
            instruction(.branchIfZero(register: register(0), target: unsatisfiedBranchAddress), at: 0x2014),
            // Satisfied branch: one register call, then return.
            instruction(.moveImmediate(destination: register(0), value: 255), at: 0x2018),
            instruction(.indirectCall(register: register(3)), at: 0x201C),
            instruction(.returnFromFunction, at: 0x2020),
            // Unsatisfied branch: one direct lookup, then return.
            instruction(.moveImmediate(destination: register(0), value: 255), at: unsatisfiedBranchAddress),
            instruction(.call(target: 0x1B6D2F838), at: 0x2028),
            instruction(.returnFromFunction, at: 0x202C),
        ]
        let program = AccessorThunkAnalyzer.analyze(instructions: instructions)
        #expect(program.candidates.map(\.condition) == [.availabilityNotSatisfied])
        #expect(program.limitations == [.branchIsNotASingleLookup(condition: .availabilitySatisfied, callCount: 1)])
    }

    /// An arm whose one call reaches a runtime entry point the environment
    /// recognizes is not a lookup of the callee's type: the fallback names
    /// the callee as an accessor, and `swift_getOpaqueTypeMetadata2` read as
    /// one — what a cache thunk's arm became when its descriptor lay in
    /// another image — is no type at all. Only a callee the environment
    /// cannot name, or names as an accessor, is still taken.
    @Test(arguments: [ThunkCallee.opaqueTypeMetadata, .witnessTableLookup, .mangledNameInstantiation])
    func singleLookupRefusesARecognizedRuntimeEntry(runtimeEntryPoint: ThunkCallee) throws {
        let environment = NamedRuntimeEntryEnvironment(calleesByAddress: [0x1B6D2F858: runtimeEntryPoint])
        let program = AccessorThunkAnalyzer.analyze(instructions: branchSplitThunk(), environment: environment)

        #expect(program.availabilityCheck?.minor == 4)
        #expect(program.candidates.map(\.condition) == [.availabilityNotSatisfied], "\(program.candidates)")
        #expect(program.candidates.first?.reference == .metadataAccessor(address: 0x1B6D2F838))
        #expect(program.limitations == [.branchIsNotASingleLookup(condition: .availabilitySatisfied, callCount: 1)])
    }

    /// An arm that runs into a conditional branch the analysis does not
    /// model takes the whole thunk down to the placeholder, with the reason:
    /// reading it as never taken would present one arm as the answer.
    @Test func refusesAThunkWhoseArmHasAnUnmodelledConditionalBranch() throws {
        var instructions = availabilityCheckInstructions(major: 26, minor: 4, startingAt: 0x2000)
        let unsatisfiedBranchAddress: UInt64 = 0x2028
        instructions += [
            instruction(.branchIfZero(register: register(0), target: unsatisfiedBranchAddress), at: 0x2014),
            instruction(.moveImmediate(destination: register(0), value: 255), at: 0x2018),
            instruction(.call(target: 0x1B6D2F858), at: 0x201C),
            instruction(.conditionalBranchNotModelled(target: 0x2024), at: 0x2020, mnemonic: "tbz"),
            instruction(.returnFromFunction, at: 0x2024),
            instruction(.moveImmediate(destination: register(0), value: 255), at: unsatisfiedBranchAddress),
            instruction(.call(target: 0x1B6D2F838), at: 0x202C),
            instruction(.returnFromFunction, at: 0x2030),
        ]
        let program = AccessorThunkAnalyzer.analyze(instructions: instructions)
        #expect(program.candidates.isEmpty, "\(program.candidates)")
        #expect(program.limitations == [.conditionalBranchNotModelled(mnemonic: "tbz")])
    }

    // MARK: - Shapes outside the vocabulary

    @Test func reportsNoRecognizedShapeWithoutAVersionCheck() throws {
        let instructions = [
            instruction(.materializePageAddress(destination: register(8), pageBaseAddress: 0x1F22C5000), at: 0x3000),
            instruction(.addImmediate(destination: register(8), source: register(8), addend: 0x10), at: 0x3004),
            instruction(.returnFromFunction, at: 0x3008),
        ]
        let program = AccessorThunkAnalyzer.analyze(instructions: instructions)
        #expect(program.availabilityCheck == nil)
        #expect(program.candidates.isEmpty)
        #expect(program.limitations == [.noRecognizedShape])
    }

    /// A version check whose selection is not one of the two recognized shapes
    /// keeps the check — it is a real fact about the declaration — and reports
    /// the rest as unread.
    @Test func keepsTheVersionCheckWhenTheSelectionIsUnreadable() throws {
        var instructions = availabilityCheckInstructions(startingAt: 0x4000)
        instructions += [
            instruction(.unmodelled(writtenRegisters: []), at: 0x4014),
            instruction(.returnFromFunction, at: 0x4018),
        ]
        let program = AccessorThunkAnalyzer.analyze(instructions: instructions)
        #expect(program.availabilityCheck?.major == 26)
        #expect(program.candidates.isEmpty)
        #expect(program.limitations == [.selectionNotRecognized])
    }

    /// A four-immediates-then-call shape only counts when the immediates land
    /// in argument order; a Swift metadata accessor's own prologue must not be
    /// mistaken for one.
    @Test func doesNotTakeArbitraryImmediatesForAVersionCheck() throws {
        let instructions = [
            instruction(.moveImmediate(destination: register(8), value: 1), at: 0x5000),
            instruction(.moveImmediate(destination: register(9), value: 26), at: 0x5004),
            instruction(.moveImmediate(destination: register(10), value: 0), at: 0x5008),
            instruction(.moveImmediate(destination: register(11), value: 0), at: 0x500C),
            instruction(.call(target: 0x1B67570E4), at: 0x5010),
            instruction(.returnFromFunction, at: 0x5014),
        ]
        let program = AccessorThunkAnalyzer.analyze(instructions: instructions)
        #expect(program.availabilityCheck == nil)
        #expect(program.limitations == [.noRecognizedShape])
    }

    // MARK: - The version check behind an outlined helper

    /// A tabled environment: the accessors the thunk calls and the functions
    /// it can decode.
    private struct OutlinedHelperEnvironment: ThunkEvaluationEnvironment {
        var functionsByAddress: [UInt64: [ThunkInstruction]] = [:]

        func callee(at address: UInt64) -> ThunkCallee {
            address == stateAccessor ? .metadataAccessor(address: address, argumentSlots: [.type]) : .unknown
        }

        func pointer(at address: UInt64) -> UInt64? { nil }
        func slotSymbolName(at address: UInt64) -> String? { nil }
        func instructions(ofFunctionAt address: UInt64) -> [ThunkInstruction]? { functionsByAddress[address] }
    }

    /// An accessor taking one type argument, which each arm calls.
    private static let stateAccessor: UInt64 = 0x2000_0400
    /// Where the outlined helper lives.
    private static let outlinedHelper: UInt64 = 0xC400
    /// `__isPlatformVersionAtLeast`, stripped, which the helper tail-calls.
    private static let platformVersionCheck: UInt64 = 0xC500

    private func sequence(_ operations: [ThunkOperation], startingAt startAddress: UInt64) -> [ThunkInstruction] {
        operations.enumerated().map { offset, operation in
            instruction(operation, at: startAddress + UInt64(offset * 4))
        }
    }

    /// The four immediates `__isPlatformVersionAtLeast` takes.
    private func checkArgumentLoads(platform: Int64 = 1, major: Int64 = 26, minor: Int64 = 4, patch: Int64 = 0) -> [ThunkOperation] {
        [
            .moveImmediate(destination: register(0), value: platform),
            .moveImmediate(destination: register(1), value: major),
            .moveImmediate(destination: register(2), value: minor),
            .moveImmediate(destination: register(3), value: patch),
        ]
    }

    /// ControlCenter's `0x10000d870` (macOS 27.2, arm64e): the version
    /// check's four arguments, the arm64e return-address check, then a tail
    /// call to the check itself.
    private func authenticatedCheckHelper(platform: Int64 = 1, major: Int64 = 26, minor: Int64 = 4, patch: Int64 = 0) -> [ThunkInstruction] {
        let tailAddress = Self.outlinedHelper + 7 * 4
        return sequence(checkArgumentLoads(platform: platform, major: major, minor: minor, patch: patch) + [
            .unmodelled(writtenRegisters: [register(16)]), // eor x16, x30, x30, lsl #1
            .conditionalBranchNotModelled(target: tailAddress), // tbz x16, #62
            .trap,
            .branch(target: Self.platformVersionCheck),
        ], startingAt: Self.outlinedHelper)
    }

    /// The `-Osize` probe's `_OUTLINED_FUNCTION_3` (arm64): the thunk's two
    /// arguments loaded first, then the four immediates, then the tail call
    /// — no return-address check, the probe being arm64.
    private func argumentLoadingCheckHelper() -> [ThunkInstruction] {
        sequence([
            .loadPairFromMemory(first: register(19), second: register(21), base: register(0), displacement: 0, adjustsBase: false),
        ] + checkArgumentLoads() + [
            .branch(target: Self.platformVersionCheck),
        ], startingAt: Self.outlinedHelper)
    }

    private func outlinedHelperEnvironment(helper: [ThunkInstruction]) -> OutlinedHelperEnvironment {
        var environment = OutlinedHelperEnvironment()
        environment.functionsByAddress[Self.outlinedHelper] = helper
        // Decodable on purpose: followed, its `x0 = 1` would decide the
        // split, so the thunk would read as one unconditional answer.
        environment.functionsByAddress[Self.platformVersionCheck] = sequence([
            .moveImmediate(destination: register(0), value: 1),
            .returnFromFunction,
        ], startingAt: Self.platformVersionCheck)
        return environment
    }

    /// The helper alone, the check it tail-calls undecodable — as the real
    /// `__isPlatformVersionAtLeast` is to the evaluator, which stops at its
    /// first `b.<cond>`: a call to it leaves `w0` unknown, so the `cbz`
    /// after it is the policy's to decide.
    private func undecodableCheckEnvironment(helper: [ThunkInstruction]) -> OutlinedHelperEnvironment {
        var environment = OutlinedHelperEnvironment()
        environment.functionsByAddress[Self.outlinedHelper] = helper
        return environment
    }

    /// What a thunk whose version check went unrecognized must answer: no
    /// check, and no candidate — not the arm the policy guessed, printed as
    /// the type on every OS.
    private func expectUnrecognizedCheckAnswersNothing(_ program: AccessorThunkProgram, _ name: String, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(program.availabilityCheck == nil, "\(name)", sourceLocation: sourceLocation)
        #expect(program.candidates.isEmpty, "\(name): \(program.candidates)", sourceLocation: sourceLocation)
        #expect(program.limitations.contains(.selectionNotRecognized), "\(name): \(program.limitations)", sourceLocation: sourceLocation)
    }

    /// ControlCenter's thunk 42264 in shape: `bl <helper>; cbz w0`, each arm
    /// handing one of the thunk's arguments to an accessor. The arguments
    /// are in `x19` / `x21`, loaded by the thunk itself or — when
    /// `loadsItsOwnArguments` is false — by the helper.
    private func outlinedCheckThunk(
        loadsItsOwnArguments: Bool = true,
        helperAddress: UInt64 = AccessorThunkAnalyzerTests.outlinedHelper,
        startingAt startAddress: UInt64 = 0x6000
    ) -> [ThunkInstruction] {
        let notSatisfiedStart: UInt64 = startAddress + 7 * 4
        let prologue: [ThunkOperation] = loadsItsOwnArguments
            ? [.loadPairFromMemory(first: register(19), second: register(21), base: register(0), displacement: 0, adjustsBase: false)]
            : [.unmodelled(writtenRegisters: [])]
        return sequence(prologue + [
            .call(target: helperAddress),
            .branchIfZero(register: register(0), target: notSatisfiedStart),
            // Satisfied.
            .moveRegister(destination: register(1), source: register(19)),
            .moveImmediate(destination: register(0), value: 0),
            .branch(target: Self.stateAccessor),
            .unmodelled(writtenRegisters: []),
            .unmodelled(writtenRegisters: []),
            // Not satisfied.
            .moveRegister(destination: register(1), source: register(21)),
            .moveImmediate(destination: register(0), value: 0),
            .branch(target: Self.stateAccessor),
        ], startingAt: startAddress)
    }

    private func stateBound(toArgument index: Int) -> ThunkCandidate.Reference {
        .constructed(.bound(accessorAddress: Self.stateAccessor, typeArguments: [.argument(index: index)]))
    }

    /// The outliner moved the four immediates into a helper that tail-calls
    /// the check: the `bl` to the helper is the version check, and both arms
    /// are read.
    @Test func availabilityCheckBehindAnOutlinedHelperIsRecognized() throws {
        let program = AccessorThunkAnalyzer.analyze(
            instructions: outlinedCheckThunk(),
            environment: outlinedHelperEnvironment(helper: authenticatedCheckHelper())
        )
        #expect(program.availabilityCheck != nil)
        #expect(program.limitations.isEmpty, "\(program.limitations)")
        #expect(program.candidates.count == 2, "\(program.candidates)")
    }

    /// The helper loads the thunk's arguments before the immediates: it is
    /// still the check, and — followed like any frameless helper — what it
    /// loaded reaches the arms.
    @Test func helperThatLoadsArgumentsBeforeTheImmediatesIsRecognized() throws {
        let program = AccessorThunkAnalyzer.analyze(
            instructions: outlinedCheckThunk(loadsItsOwnArguments: false),
            environment: outlinedHelperEnvironment(helper: argumentLoadingCheckHelper())
        )
        #expect(program.availabilityCheck?.minor == 4)
        #expect(program.limitations.isEmpty, "\(program.limitations)")
        #expect(program.candidates.map(\.reference) == [stateBound(toArgument: 0), stateBound(toArgument: 1)])
    }

    /// The version comes from the helper's immediates, and the check
    /// function is the one the helper tail-calls, not the helper.
    @Test func helperArgumentsBecomeTheCheckVersion() throws {
        let program = AccessorThunkAnalyzer.analyze(
            instructions: outlinedCheckThunk(),
            environment: outlinedHelperEnvironment(helper: authenticatedCheckHelper(platform: 1, major: 26, minor: 4, patch: 2))
        )
        let check = try #require(program.availabilityCheck)
        #expect(check.platform == 1)
        #expect(check.major == 26)
        #expect(check.minor == 4)
        #expect(check.patch == 2)
        #expect(check.checkFunctionAddress == Self.platformVersionCheck)
    }

    /// `cbz w0` after the helper jumps when the check returned false, so the
    /// fall-through is the satisfied arm — and it comes first.
    @Test func satisfiedBranchComesFirstThroughAHelper() throws {
        let program = AccessorThunkAnalyzer.analyze(
            instructions: outlinedCheckThunk(),
            environment: outlinedHelperEnvironment(helper: authenticatedCheckHelper())
        )
        #expect(program.candidates.map(\.condition) == [.availabilitySatisfied, .availabilityNotSatisfied])
        #expect(program.candidates.map(\.reference) == [stateBound(toArgument: 0), stateBound(toArgument: 1)])
    }

    /// A frameless helper that tail-calls something without the four
    /// immediates right before it — three of them, out of order, or
    /// separated from the `b` by more than the return-address check — is
    /// not the version check. The check it tail-calls is undecodable, so
    /// both arms run: the thunk answers nothing, not either arm.
    @Test func helperWithoutTheFourImmediatesIsNotAnAvailabilityCheck() throws {
        let checkLoads = checkArgumentLoads()
        let helpers: [String: [ThunkInstruction]] = [
            "three immediates": sequence(Array(checkLoads.prefix(3)) + [
                .branch(target: Self.platformVersionCheck),
            ], startingAt: Self.outlinedHelper),
            "out of order": sequence([checkLoads[1], checkLoads[0], checkLoads[2], checkLoads[3]] + [
                .branch(target: Self.platformVersionCheck),
            ], startingAt: Self.outlinedHelper),
            "an instruction in between": sequence(checkLoads + [
                .moveRegister(destination: register(8), source: register(19)),
                .branch(target: Self.platformVersionCheck),
            ], startingAt: Self.outlinedHelper),
        ]
        for (name, helper) in helpers {
            let program = AccessorThunkAnalyzer.analyze(
                instructions: outlinedCheckThunk(),
                environment: undecodableCheckEnvironment(helper: helper)
            )
            expectUnrecognizedCheckAnswersNothing(program, name)
        }
    }

    /// A helper that moves the stack pointer opened a frame of its own: it
    /// is not an outlined piece of its caller, so its immediates are not
    /// the thunk's version check.
    @Test func helperThatMovesTheStackPointerIsNotAnAvailabilityCheck() throws {
        let checkLoads = checkArgumentLoads()
        let helpers: [String: [ThunkInstruction]] = [
            "sub sp": sequence([
                .addImmediate(destination: .stackPointer, source: .stackPointer, addend: -0x10),
            ] + checkLoads + [
                .addImmediate(destination: .stackPointer, source: .stackPointer, addend: 0x10),
                .branch(target: Self.platformVersionCheck),
            ], startingAt: Self.outlinedHelper),
            "write-back": sequence([
                .storePairToMemory(first: register(29), second: register(30), base: .stackPointer, displacement: -0x10, adjustsBase: true),
                .loadPairFromMemory(first: register(29), second: register(30), base: .stackPointer, displacement: 0x10, adjustsBase: true),
            ] + checkLoads + [
                .branch(target: Self.platformVersionCheck),
            ], startingAt: Self.outlinedHelper),
            "unmodelled write": sequence([
                .unmodelled(writtenRegisters: [.stackPointer]),
            ] + checkLoads + [
                .branch(target: Self.platformVersionCheck),
            ], startingAt: Self.outlinedHelper),
        ]
        for (name, helper) in helpers {
            let program = AccessorThunkAnalyzer.analyze(
                instructions: outlinedCheckThunk(),
                environment: outlinedHelperEnvironment(helper: helper)
            )
            #expect(program.availabilityCheck == nil, "\(name)")
        }
    }

    /// A helper whose closing `b` lands inside the helper — on its first
    /// instruction, in its middle, or on the `b` itself — loops rather than
    /// tail-calls, so the four immediates before it are not loaded for a
    /// check function and the call to it is not the version check.
    @Test func helperWhoseBranchStaysInsideItIsNotAnAvailabilityCheck() throws {
        let checkLoads = checkArgumentLoads()
        let branchAddress = Self.outlinedHelper + UInt64(checkLoads.count * 4)
        let helpers: [String: [ThunkInstruction]] = [
            "to its first instruction": sequence(checkLoads + [
                .branch(target: Self.outlinedHelper),
            ], startingAt: Self.outlinedHelper),
            "into its middle": sequence(checkLoads + [
                .branch(target: Self.outlinedHelper + 2 * 4),
            ], startingAt: Self.outlinedHelper),
            "to the branch itself": sequence(checkLoads + [
                .branch(target: branchAddress),
            ], startingAt: Self.outlinedHelper),
        ]
        for (name, helper) in helpers {
            try #require(helper.last?.address == branchAddress, "\(name)")
            let program = AccessorThunkAnalyzer.analyze(
                instructions: outlinedCheckThunk(),
                environment: outlinedHelperEnvironment(helper: helper)
            )
            #expect(program.availabilityCheck == nil, "\(name)")
        }
    }

    /// Every address the analysis asked to decode, kept by reference so the
    /// environment handed over by value still reports into it.
    private final class FunctionDecodingLog {
        var requestedAddresses: [UInt64] = []
    }

    /// `OutlinedHelperEnvironment`, except that it names the function at
    /// the helper's address — and still decodes it when asked.
    private struct NamedHelperEnvironment: ThunkEvaluationEnvironment {
        var functionsByAddress: [UInt64: [ThunkInstruction]] = [:]
        let decodingLog: FunctionDecodingLog

        func callee(at address: UInt64) -> ThunkCallee {
            switch address {
            case stateAccessor: .metadataAccessor(address: address, argumentSlots: [.type])
            case outlinedHelper: .concreteTypeAccessor(symbolName: "_$s15Synchronization5MutexVySiGMa")
            default: .unknown
            }
        }

        func pointer(at address: UInt64) -> UInt64? { nil }
        func slotSymbolName(at address: UInt64) -> String? { nil }

        func instructions(ofFunctionAt address: UInt64) -> [ThunkInstruction]? {
            decodingLog.requestedAddresses.append(address)
            return functionsByAddress[address]
        }
    }

    /// A call to a function the environment names is that function, whatever
    /// its body looks like: the recognizer does not decode it, so the very
    /// helper `availabilityCheckBehindAnOutlinedHelperIsRecognized` reads as
    /// the check is not one once the environment names it.
    @Test func aCallTheEnvironmentNamesIsNotDecodedAsAHelper() throws {
        let decodingLog = FunctionDecodingLog()
        var environment = NamedHelperEnvironment(decodingLog: decodingLog)
        environment.functionsByAddress[Self.outlinedHelper] = authenticatedCheckHelper()
        let program = AccessorThunkAnalyzer.analyze(instructions: outlinedCheckThunk(), environment: environment)
        #expect(program.availabilityCheck == nil)
        #expect(!decodingLog.requestedAddresses.contains(Self.outlinedHelper), "\(decodingLog.requestedAddresses)")
    }

    // MARK: - What is not a version check

    /// `OutlinedHelperEnvironment`, plus functions the environment names as
    /// runtime entry points.
    private struct NamedRuntimeEntryEnvironment: ThunkEvaluationEnvironment {
        var functionsByAddress: [UInt64: [ThunkInstruction]] = [:]
        var calleesByAddress: [UInt64: ThunkCallee] = [:]
        /// GOT slots binding to a function by name.
        var calleesBoundBySlot: [UInt64: ThunkCallee] = [:]

        func callee(at address: UInt64) -> ThunkCallee {
            if address == stateAccessor { return .metadataAccessor(address: address, argumentSlots: [.type]) }
            return calleesByAddress[address] ?? .unknown
        }

        func callee(boundInSlotAt slotAddress: UInt64) -> ThunkCallee {
            calleesBoundBySlot[slotAddress] ?? .unknown
        }

        func pointer(at address: UInt64) -> UInt64? { nil }
        func slotSymbolName(at address: UInt64) -> String? { nil }
        func instructions(ofFunctionAt address: UInt64) -> [ThunkInstruction]? { functionsByAddress[address] }
    }

    /// `swift_getFunctionTypeMetadataGlobalActor`, as the environment
    /// names it.
    private static let functionTypeEntryPoint: UInt64 = 0xC600

    /// A thunk that loads four immediates into `w0`–`w3` and calls
    /// `target`, then splits on `w0` like a version check would.
    private func fourImmediatesThenCallThunk(platform: Int64, callTarget: UInt64) -> [ThunkInstruction] {
        let notSatisfiedStart: UInt64 = 0x6000 + 11 * 4
        return sequence([
            .loadPairFromMemory(first: register(19), second: register(21), base: register(0), displacement: 0, adjustsBase: false),
        ] + checkArgumentLoads(platform: platform, major: 0, minor: 0, patch: 0) + [
            .call(target: callTarget),
            .branchIfZero(register: register(0), target: notSatisfiedStart),
            .moveRegister(destination: register(1), source: register(19)),
            .moveImmediate(destination: register(0), value: 0),
            .branch(target: Self.stateAccessor),
            .unmodelled(writtenRegisters: []),
            .moveRegister(destination: register(1), source: register(21)),
            .moveImmediate(destination: register(0), value: 0),
            .branch(target: Self.stateAccessor),
        ], startingAt: 0x6000)
    }

    /// Four immediates in `w0`–`w3` before a call are a version check only
    /// when the first is a Mach-O platform and the callee is not a runtime
    /// entry the environment recognizes. UTM's thunk `592884` (arm64) loads
    /// `mov w0, #0x74000000; mov x1, #0; mov x2, #0; mov x3, #0` for
    /// `swift_getFunctionTypeMetadataGlobalActor` — flags, a
    /// differentiability kind and two null pointers — and was read as a
    /// check of `platform 1946157056 0.0`, its two arms printed under a
    /// condition the binary never tests. The check function itself may
    /// carry no name (Eudic's stripped `__isPlatformVersionAtLeast`), so an
    /// unnamed callee stays acceptable; and the same holds for the function
    /// an outlined helper tail-calls.
    @Test func callThatIsNotAVersionCheckIsNotRecognizedAsOne() throws {
        var environment = NamedRuntimeEntryEnvironment()
        environment.calleesByAddress[Self.functionTypeEntryPoint] = .functionTypeMetadata(.globalActor)
        environment.functionsByAddress[Self.outlinedHelper] = sequence(checkArgumentLoads(platform: 0x7400_0000) + [
            .branch(target: Self.platformVersionCheck),
        ], startingAt: Self.outlinedHelper)
        environment.functionsByAddress[Self.outlinedHelper + 0x100] = sequence(checkArgumentLoads(platform: 1) + [
            .branch(target: Self.functionTypeEntryPoint),
        ], startingAt: Self.outlinedHelper + 0x100)

        let thunks: [String: [ThunkInstruction]] = [
            "UTM's function type flags in w0": fourImmediatesThenCallThunk(platform: 0x7400_0000, callTarget: Self.platformVersionCheck),
            "PLATFORM_UNKNOWN in w0": fourImmediatesThenCallThunk(platform: 0, callTarget: Self.platformVersionCheck),
            "PLATFORM_ANY in w0": fourImmediatesThenCallThunk(platform: 0xFFFF_FFFF, callTarget: Self.platformVersionCheck),
            "a call to a recognized runtime entry": fourImmediatesThenCallThunk(platform: 1, callTarget: Self.functionTypeEntryPoint),
            "a helper loading no platform": outlinedCheckThunk(helperAddress: Self.outlinedHelper),
            "a helper tail-calling a recognized runtime entry": outlinedCheckThunk(helperAddress: Self.outlinedHelper + 0x100),
        ]
        // None is a version check, and none answers either arm as the
        // type: the call leaves `w0` unknown, the `cbz` is the policy's, and
        // the two arms bind different arguments.
        for (name, thunk) in thunks {
            let program = AccessorThunkAnalyzer.analyze(instructions: thunk, environment: environment)
            expectUnrecognizedCheckAnswersNothing(program, name)
        }

        // The same thunk with a real platform and an unnamed callee is one.
        let genuine = AccessorThunkAnalyzer.analyze(
            instructions: fourImmediatesThenCallThunk(platform: 1, callTarget: Self.platformVersionCheck),
            environment: environment
        )
        #expect(genuine.availabilityCheck?.platform == 1)
        #expect(genuine.candidates.map(\.condition) == [.availabilitySatisfied, .availabilityNotSatisfied])
    }

    // MARK: - The version check split between the thunk and a helper

    /// Rex's thunk `31028` (arm64) in shape: some of the check's immediates
    /// loaded by the thunk right before `bl <helper>`, the rest by the
    /// helper right before its tail call to the check, then `cbz w0` with
    /// one accessor call per arm.
    private func splitCheckThunk(thunkArgumentLoads: [ThunkOperation]) -> [ThunkInstruction] {
        let notSatisfiedIndex = 1 + thunkArgumentLoads.count + 2 + 3 + 1
        let notSatisfiedStart = 0x6000 + UInt64(notSatisfiedIndex * 4)
        return sequence([
            .loadPairFromMemory(first: register(19), second: register(21), base: register(0), displacement: 0, adjustsBase: false),
        ] + thunkArgumentLoads + [
            .call(target: Self.outlinedHelper),
            .branchIfZero(register: register(0), target: notSatisfiedStart),
            // Satisfied.
            .moveRegister(destination: register(1), source: register(19)),
            .moveImmediate(destination: register(0), value: 0),
            .branch(target: Self.stateAccessor),
            .unmodelled(writtenRegisters: []),
            // Not satisfied.
            .moveRegister(destination: register(1), source: register(21)),
            .moveImmediate(destination: register(0), value: 0),
            .branch(target: Self.stateAccessor),
        ], startingAt: 0x6000)
    }

    /// The helper's half: the remaining immediates, optionally the arm64e
    /// return-address check, then the tail call to the check.
    private func splitCheckHelper(argumentLoads: [ThunkOperation], authenticatesReturnAddress: Bool = false) -> [ThunkInstruction] {
        let tailAddress = Self.outlinedHelper + UInt64((argumentLoads.count + 3) * 4)
        let returnAddressCheck: [ThunkOperation] = authenticatesReturnAddress
            ? [.unmodelled(writtenRegisters: [register(16)]), .conditionalBranchNotModelled(target: tailAddress), .trap]
            : []
        return sequence(argumentLoads + returnAddressCheck + [
            .branch(target: Self.platformVersionCheck),
        ], startingAt: Self.outlinedHelper)
    }

    private func expectSplitCheckReads(thunkLoadCount: Int, authenticatesReturnAddress: Bool) throws {
        let loads = checkArgumentLoads(platform: 1, major: 14, minor: 5, patch: 0)
        let program = AccessorThunkAnalyzer.analyze(
            instructions: splitCheckThunk(thunkArgumentLoads: Array(loads.prefix(thunkLoadCount))),
            environment: outlinedHelperEnvironment(helper: splitCheckHelper(
                argumentLoads: Array(loads.suffix(4 - thunkLoadCount)),
                authenticatesReturnAddress: authenticatesReturnAddress
            ))
        )
        let check = try #require(program.availabilityCheck)
        #expect(check == PlatformAvailabilityCheck(platform: 1, major: 14, minor: 5, patch: 0, checkFunctionAddress: Self.platformVersionCheck))
        #expect(program.limitations.isEmpty, "\(program.limitations)")
        #expect(program.candidates.map(\.condition) == [.availabilitySatisfied, .availabilityNotSatisfied])
        #expect(program.candidates.map(\.reference) == [stateBound(toArgument: 0), stateBound(toArgument: 1)])
    }

    /// Three immediates in the thunk, the fourth in the helper — Rex's
    /// `mov w0, #1; mov w1, #0xe; mov w2, #5; bl H` with `H` being `mov w3,
    /// #0; b <check>`. The arguments read across both, in order.
    @Test func checkSplitThreeAndOneIsRecognized() throws {
        try expectSplitCheckReads(thunkLoadCount: 3, authenticatesReturnAddress: false)
        try expectSplitCheckReads(thunkLoadCount: 2, authenticatesReturnAddress: false)
    }

    /// One immediate in the thunk, three in an arm64e helper whose tail call
    /// sits behind the return-address check.
    @Test func checkSplitOneAndThreeIsRecognized() throws {
        try expectSplitCheckReads(thunkLoadCount: 1, authenticatesReturnAddress: true)
    }

    /// The two halves count only when together they load `w0`, `w1`, `w2`
    /// and `w3` once each, in that order, every one an immediate.
    @Test func splitImmediatesOutOfOrderAreNotRecognized() throws {
        let loads = checkArgumentLoads(platform: 1, major: 14, minor: 5, patch: 0)
        let cases: [String: (thunk: [ThunkOperation], helper: [ThunkOperation])] = [
            "swapped in the thunk": ([loads[1], loads[0], loads[2]], [loads[3]]),
            "swapped across the call": ([loads[0], loads[1], loads[3]], [loads[2]]),
            "swapped in the helper": ([loads[0]], [loads[2], loads[1], loads[3]]),
            "one argument loaded twice": ([loads[0], loads[1], loads[2]], [loads[2], loads[3]]),
            "one argument missing": ([loads[0], loads[1]], [loads[3]]),
            "a register, not an immediate": (
                [loads[0], .moveRegister(destination: register(1), source: register(19)), loads[2]],
                [loads[3]]
            ),
        ]
        for (name, split) in cases {
            let program = AccessorThunkAnalyzer.analyze(
                instructions: splitCheckThunk(thunkArgumentLoads: split.thunk),
                environment: undecodableCheckEnvironment(helper: splitCheckHelper(argumentLoads: split.helper))
            )
            expectUnrecognizedCheckAnswersNothing(program, name)
        }
    }

    // MARK: - A conditional no recognized check decides

    /// `cbz x0` on a value the evaluator cannot read, one accessor call per
    /// arm: `x19` bound in the one that falls through, `otherArmArgumentRegister`
    /// in the one the `cbz` jumps to.
    private func unreadConditionThunk(otherArmArgumentRegister: Int) -> [ThunkInstruction] {
        sequence([
            .loadPairFromMemory(first: register(19), second: register(21), base: register(0), displacement: 0, adjustsBase: false),
            .loadFromMemory(destination: register(0), base: register(19), displacement: 0),
            .branchIfZero(register: register(0), target: 0x6000 + 7 * 4),
            .moveRegister(destination: register(1), source: register(19)),
            .moveImmediate(destination: register(0), value: 0),
            .branch(target: Self.stateAccessor),
            .unmodelled(writtenRegisters: []),
            .moveRegister(destination: register(1), source: register(otherArmArgumentRegister)),
            .moveImmediate(destination: register(0), value: 0),
            .branch(target: Self.stateAccessor),
        ], startingAt: 0x6000)
    }

    /// A conditional that is no recognized check and selects between two
    /// different types — both arms read — is a selection nobody can name:
    /// the thunk answers nothing. The first landing took the run that
    /// assumed the condition false and printed its type as the answer.
    @Test func unreadConditionBetweenTwoTypesAnswersNothing() throws {
        let program = AccessorThunkAnalyzer.analyze(instructions: unreadConditionThunk(otherArmArgumentRegister: 21), environment: OutlinedHelperEnvironment())
        expectUnrecognizedCheckAnswersNothing(program, "two types")
    }

    /// Both arms reading the same type is one answer, whatever the
    /// condition.
    @Test func unreadConditionBetweenOneTypeIsThatType() throws {
        let program = AccessorThunkAnalyzer.analyze(instructions: unreadConditionThunk(otherArmArgumentRegister: 19), environment: OutlinedHelperEnvironment())
        #expect(program.availabilityCheck == nil)
        #expect(program.limitations.isEmpty, "\(program.limitations)")
        #expect(program.candidates == [ThunkCandidate(reference: stateBound(toArgument: 0), condition: .unconditional)])
    }

    /// The noncopyable field gate as a dyld cache holds it: the flag's slot
    /// a bare zero nothing names, so the `cbz` is the policy's; the old
    /// runtime's arm loads `$sytN`'s address from a slot and returns it
    /// plus 8. Holds the two slots and the empty tuple's full record.
    private struct NoncopyableGateEnvironment: ThunkEvaluationEnvironment {
        static let page: UInt64 = 0x9000_0000
        static let flagSlot: UInt64 = page + 0x9A8
        static let emptyTupleSlot: UInt64 = page + 0x8E8
        static let emptyTupleFullMetadata: UInt64 = 0x7_0000_1000

        func callee(at address: UInt64) -> ThunkCallee {
            address == stateAccessor ? .metadataAccessor(address: address, argumentSlots: [.type]) : .unknown
        }

        func pointer(at address: UInt64) -> UInt64? {
            address == Self.emptyTupleSlot ? Self.emptyTupleFullMetadata : nil
        }

        func slotSymbolName(at address: UInt64) -> String? { nil }

        func dataSymbol(at address: UInt64) -> ThunkBoundDataSymbol? {
            address == Self.emptyTupleFullMetadata ? ThunkBoundDataSymbol(name: "_$sytN", kind: .fullTypeMetadata) : nil
        }
    }

    /// SwiftUICore's `PlatformAccessibilitySettingsDefinition.cache` thunk
    /// in the macOS 26.6 cache, in shape. `standInCalls` makes the old
    /// runtime's arm call something first, which the compiler never emits.
    private func noncopyableGateThunk(standInCalls: Bool = false) -> [ThunkInstruction] {
        let supported: [ThunkOperation] = [
            .loadFromMemory(destination: register(1), base: register(0), displacement: 0),
            .moveImmediate(destination: register(0), value: 0),
            .branch(target: Self.stateAccessor),
        ]
        let standInStart = 0x6000 + UInt64((3 + supported.count) * 4)
        let standIn: [ThunkOperation] = (standInCalls ? [.call(target: Self.stateAccessor)] : []) + [
            .materializePageAddress(destination: register(8), pageBaseAddress: NoncopyableGateEnvironment.page),
            .loadFromMemory(destination: register(8), base: register(8), displacement: Int64(NoncopyableGateEnvironment.emptyTupleSlot - NoncopyableGateEnvironment.page)),
            .addImmediate(destination: register(0), source: register(8), addend: 8),
            .returnFromFunction,
        ]
        return sequence([
            .materializePageAddress(destination: register(8), pageBaseAddress: NoncopyableGateEnvironment.page),
            .loadFromMemory(destination: register(8), base: register(8), displacement: Int64(NoncopyableGateEnvironment.flagSlot - NoncopyableGateEnvironment.page)),
            .branchIfZero(register: register(8), target: standInStart),
        ] + supported + standIn, startingAt: 0x6000)
    }

    /// The arm answering the empty tuple without calling anything is the
    /// lie an old runtime is told; the other arm is the field's type.
    @Test func noncopyableFieldGateAnswersTheSupportedArm() throws {
        let program = AccessorThunkAnalyzer.analyze(instructions: noncopyableGateThunk(), environment: NoncopyableGateEnvironment())
        #expect(program.limitations.isEmpty, "\(program.limitations)")
        #expect(program.candidates == [ThunkCandidate(reference: stateBound(toArgument: 0), condition: .unconditional)])
    }

    /// An arm that calls something before answering the empty tuple is no
    /// stand-in the compiler writes: the selection stays unrecognized.
    @Test func emptyTupleArmThatCallsSomethingIsNoStandIn() throws {
        let program = AccessorThunkAnalyzer.analyze(instructions: noncopyableGateThunk(standInCalls: true), environment: NoncopyableGateEnvironment())
        expectUnrecognizedCheckAnswersNothing(program, "a calling arm")
    }

    /// A function an arm of a version check calls, followed by the
    /// evaluator, that selects between two types on a value it cannot read
    /// returns neither: the arm then reads as nothing. Before, the callee
    /// ran with the policy the run chose for the version check, and the
    /// type that guess led to was the arm's — reported under a version
    /// condition that never decided it.
    @Test func followedCalleeSelectingBetweenTwoTypesReturnsNothingKnown() throws {
        let selectingCallee: UInt64 = 0xD000
        var environment = OutlinedHelperEnvironment()
        environment.functionsByAddress[selectingCallee] = sequence([
            .loadFromMemory(destination: register(8), base: register(19), displacement: 0),
            .branchIfZero(register: register(8), target: selectingCallee + 5 * 4),
            .moveRegister(destination: register(1), source: register(19)),
            .moveImmediate(destination: register(0), value: 0),
            .branch(target: Self.stateAccessor),
            .moveRegister(destination: register(1), source: register(21)),
            .moveImmediate(destination: register(0), value: 0),
            .branch(target: Self.stateAccessor),
        ], startingAt: selectingCallee)
        let notSatisfiedIndex = 1 + 4 + 2 + 4
        let thunk = sequence([
            .loadPairFromMemory(first: register(19), second: register(21), base: register(0), displacement: 0, adjustsBase: false),
        ] + checkArgumentLoads() + [
            .call(target: Self.platformVersionCheck),
            .branchIfZero(register: register(0), target: 0x6000 + UInt64(notSatisfiedIndex * 4)),
            // Satisfied: the callee's type, bound into the state accessor.
            .call(target: selectingCallee),
            .moveRegister(destination: register(1), source: register(0)),
            .moveImmediate(destination: register(0), value: 0),
            .branch(target: Self.stateAccessor),
            // Not satisfied.
            .moveRegister(destination: register(1), source: register(21)),
            .moveImmediate(destination: register(0), value: 0),
            .branch(target: Self.stateAccessor),
        ], startingAt: 0x6000)
        let program = AccessorThunkAnalyzer.analyze(instructions: thunk, environment: environment)
        #expect(program.availabilityCheck != nil)
        #expect(!program.candidates.contains { $0.condition == .availabilitySatisfied }, "\(program.candidates)")

        // A callee selecting one type either way returns it.
        environment.functionsByAddress[selectingCallee]?[5] = ThunkInstruction(
            address: selectingCallee + 5 * 4,
            operation: .moveRegister(destination: register(1), source: register(19)),
            mnemonic: "test"
        )
        let agreeing = AccessorThunkAnalyzer.analyze(instructions: thunk, environment: environment)
        #expect(agreeing.candidates.first == ThunkCandidate(
            reference: .constructed(.bound(accessorAddress: Self.stateAccessor, typeArguments: [.bound(accessorAddress: Self.stateAccessor, typeArguments: [.argument(index: 0)])])),
            condition: .availabilitySatisfied
        ))
    }

    // MARK: - A thunk whose first instruction jumps ahead

    /// LinearMouse's shape, decoded the way the decoder decodes a `b` to an
    /// address ahead within its window: the `b`, then the function lying
    /// between the thunk and the target — here one with a version check of
    /// its own, for macOS 99 — then the target, which checks 26.4 through
    /// an outlined helper. The thunk is the target; the function in
    /// between is not part of it.
    @Test func leadingBranchAheadReadsItsTargetNotTheFunctionInBetween() throws {
        let thunkAddress: UInt64 = 0x7000
        let neighbor: [ThunkOperation] = checkArgumentLoads(platform: 1, major: 99, minor: 0, patch: 0) + [
            .call(target: Self.platformVersionCheck),
            .branchIfZero(register: register(0), target: thunkAddress + 4 + 8 * 4),
            .moveImmediate(destination: register(0), value: 0),
            .returnFromFunction,
        ]
        let targetAddress = thunkAddress + UInt64((1 + neighbor.count) * 4)
        let target = outlinedCheckThunk(startingAt: targetAddress)
        var environment = outlinedHelperEnvironment(helper: authenticatedCheckHelper())
        environment.functionsByAddress[targetAddress] = target
        let decodedThunk = sequence([.branch(target: targetAddress)] + neighbor, startingAt: thunkAddress) + target

        let program = AccessorThunkAnalyzer.analyze(instructions: decodedThunk, environment: environment)
        #expect(program.availabilityCheck == PlatformAvailabilityCheck(platform: 1, major: 26, minor: 4, patch: 0, checkFunctionAddress: Self.platformVersionCheck))
        #expect(program.candidates.map(\.reference) == [stateBound(toArgument: 0), stateBound(toArgument: 1)])
    }

    // MARK: - A thunk that only branches to another

    /// Where the branch-only thunks and the function they reach live.
    private static let branchOnlyThunk: UInt64 = 0xA000
    private static let branchTargets: [UInt64] = [0xA100, 0xA200, 0xA300]

    /// `b <first target>` alone, with each target but the last also a lone
    /// `b` to the next, and the last the version-checked thunk
    /// `outlinedCheckThunk` reads — at its own address.
    private func branchChainEnvironment(hops: Int, decodingLog: FunctionDecodingLog) -> (thunk: [ThunkInstruction], environment: LoggingEnvironment) {
        var environment = LoggingEnvironment(decodingLog: decodingLog)
        environment.functionsByAddress[Self.outlinedHelper] = authenticatedCheckHelper()
        environment.functionsByAddress[Self.platformVersionCheck] = sequence([
            .moveImmediate(destination: register(0), value: 1),
            .returnFromFunction,
        ], startingAt: Self.platformVersionCheck)
        for hop in 0 ..< hops - 1 {
            environment.functionsByAddress[Self.branchTargets[hop]] = sequence([
                .branch(target: Self.branchTargets[hop + 1]),
            ], startingAt: Self.branchTargets[hop])
        }
        let checkedAddress = Self.branchTargets[hops - 1]
        environment.functionsByAddress[checkedAddress] = outlinedCheckThunk(startingAt: checkedAddress)
        let thunk = sequence([.branch(target: Self.branchTargets[0])], startingAt: Self.branchOnlyThunk)
        return (thunk, environment)
    }

    /// Decodes from a table and records every address it was asked for.
    private struct LoggingEnvironment: ThunkEvaluationEnvironment {
        var functionsByAddress: [UInt64: [ThunkInstruction]] = [:]
        let decodingLog: FunctionDecodingLog

        func callee(at address: UInt64) -> ThunkCallee {
            address == stateAccessor ? .metadataAccessor(address: address, argumentSlots: [.type]) : .unknown
        }

        func pointer(at address: UInt64) -> UInt64? { nil }
        func slotSymbolName(at address: UInt64) -> String? { nil }

        func instructions(ofFunctionAt address: UInt64) -> [ThunkInstruction]? {
            decodingLog.requestedAddresses.append(address)
            return functionsByAddress[address]
        }
    }

    /// LinearMouse's thunk `0x1001fa340` (arm64) is one `b` to an unnamed
    /// function that holds the version check; the thunk is read as that
    /// function — one hop, or two when the target is a lone `b` again.
    @Test func thunkThatOnlyBranchesToAnotherThunkReadsThatThunk() throws {
        for hops in 1 ... 2 {
            let (thunk, environment) = branchChainEnvironment(hops: hops, decodingLog: FunctionDecodingLog())
            let program = AccessorThunkAnalyzer.analyze(instructions: thunk, environment: environment)
            #expect(program.availabilityCheck?.checkFunctionAddress == Self.platformVersionCheck, "\(hops) hops")
            #expect(program.limitations.isEmpty, "\(hops) hops: \(program.limitations)")
            #expect(program.candidates.map(\.condition) == [.availabilitySatisfied, .availabilityNotSatisfied], "\(hops) hops")
            #expect(program.candidates.map(\.reference) == [stateBound(toArgument: 0), stateBound(toArgument: 1)], "\(hops) hops")
        }
    }

    /// A third lone `b` is not followed: the function it reaches is never
    /// decoded, and the thunk answers nothing rather than whatever an
    /// unrecognized version check would read as.
    @Test func branchChainLongerThanTwoIsNotFollowed() throws {
        let decodingLog = FunctionDecodingLog()
        let (thunk, environment) = branchChainEnvironment(hops: 3, decodingLog: decodingLog)
        let program = AccessorThunkAnalyzer.analyze(instructions: thunk, environment: environment)
        #expect(program.availabilityCheck == nil)
        #expect(program.candidates.isEmpty, "\(program.candidates)")
        #expect(!program.limitations.isEmpty)
        #expect(!decodingLog.requestedAddresses.contains(Self.branchTargets[2]), "\(decodingLog.requestedAddresses)")
    }

    // MARK: - A version check read at the call

    /// `__isPlatformVersionAtLeast`, as the environment names it.
    private static let namedPlatformVersionCheck: UInt64 = 0xC700
    /// An outlined helper that loads `w0` and `w1` and returns.
    private static let argumentReturningHelper: UInt64 = 0xC800
    /// The body a thunk branches into after loading `w1`.
    private static let sharedCheckBody: UInt64 = 0xC900

    /// GameCenterUI's `_OUTLINED_FUNCTION_13` (macOS 27.2, arm64e) in
    /// shape: `mov w0, #1; mov w1, #<major>; ret`.
    private func argumentReturningHelper(platform: Int64) -> [ThunkInstruction] {
        sequence([
            .moveImmediate(destination: register(0), value: platform),
            .moveImmediate(destination: register(1), value: 26),
            .returnFromFunction,
        ], startingAt: Self.argumentReturningHelper)
    }

    /// Ghostty's `0x1001460e8` (1.3.1, arm64) in shape: a frame, the
    /// owner's arguments, `w0`, `w2` and `w3` — `w1` is the thunk's — the
    /// call to the check, and `cbz w0` between two accessor calls; the arms
    /// join and return.
    private func sharedCheckBody() -> [ThunkInstruction] {
        let start = Self.sharedCheckBody
        return sequence([
            .addImmediate(destination: .stackPointer, source: .stackPointer, addend: -16),
            .loadPairFromMemory(first: register(19), second: register(21), base: register(0), displacement: 0, adjustsBase: false),
            .moveImmediate(destination: register(0), value: 1),
            .moveImmediate(destination: register(2), value: 0),
            .moveImmediate(destination: register(3), value: 0),
            .call(target: Self.namedPlatformVersionCheck),
            .branchIfZero(register: register(0), target: start + 11 * 4),
            // Satisfied.
            .moveRegister(destination: register(1), source: register(19)),
            .moveImmediate(destination: register(0), value: 0),
            .call(target: Self.stateAccessor),
            .branch(target: start + 14 * 4),
            // Not satisfied.
            .moveRegister(destination: register(1), source: register(21)),
            .moveImmediate(destination: register(0), value: 0),
            .call(target: Self.stateAccessor),
            // Joined.
            .addImmediate(destination: .stackPointer, source: .stackPointer, addend: 16),
            .returnFromFunction,
        ], startingAt: start)
    }

    /// The thunk's half of Ghostty's shape: `mov w1, #<major>; b <body>`.
    private func sharedCheckBodyThunk() -> [ThunkInstruction] {
        sequence([
            .moveImmediate(destination: register(1), value: 15),
            .branch(target: Self.sharedCheckBody),
        ], startingAt: 0x6000)
    }

    /// The check named `.availabilityCheck` — or, with `namesTheCheck`
    /// false, not named and not decodable, as a stripped one is to the
    /// evaluator — beside the helper and the shared body.
    private func namedCheckEnvironment(namesTheCheck: Bool = true, helperPlatform: Int64 = 1) -> NamedRuntimeEntryEnvironment {
        var environment = NamedRuntimeEntryEnvironment()
        if namesTheCheck {
            environment.calleesByAddress[Self.namedPlatformVersionCheck] = .availabilityCheck
        }
        environment.functionsByAddress[Self.argumentReturningHelper] = argumentReturningHelper(platform: helperPlatform)
        environment.functionsByAddress[Self.sharedCheckBody] = sharedCheckBody()
        return environment
    }

    /// GameCenterUI's thunk `0x21d7a02cc` in shape: the helper loads `w0`
    /// and `w1` and returns, the thunk loads the rest right before calling
    /// the check, then `cbz w0` with one accessor call per arm.
    private func helperReturnedArgumentsThunk(lateArgumentLoads: [ThunkOperation]) -> [ThunkInstruction] {
        let notSatisfiedIndex = 7 + lateArgumentLoads.count
        return sequence([
            .loadPairFromMemory(first: register(19), second: register(21), base: register(0), displacement: 0, adjustsBase: false),
            .call(target: Self.argumentReturningHelper),
        ] + lateArgumentLoads + [
            .call(target: Self.namedPlatformVersionCheck),
            .branchIfZero(register: register(0), target: 0x6000 + UInt64(notSatisfiedIndex * 4)),
            // Satisfied.
            .moveRegister(destination: register(1), source: register(19)),
            .moveImmediate(destination: register(0), value: 0),
            .branch(target: Self.stateAccessor),
            // Not satisfied.
            .moveRegister(destination: register(1), source: register(21)),
            .moveImmediate(destination: register(0), value: 0),
            .branch(target: Self.stateAccessor),
        ], startingAt: 0x6000)
    }

    /// The same, the answer selected with `cmp w0, #0; csel x1, x19, x21,
    /// ne` and handed to one tail call.
    private func helperReturnedArgumentsSelectThunk() -> [ThunkInstruction] {
        sequence([
            .loadPairFromMemory(first: register(19), second: register(21), base: register(0), displacement: 0, adjustsBase: false),
            .call(target: Self.argumentReturningHelper),
            .moveImmediate(destination: register(2), value: 4),
            .moveImmediate(destination: register(3), value: 0),
            .call(target: Self.namedPlatformVersionCheck),
            .compareImmediate(register: register(0), value: 0),
            .conditionalSelect(destination: register(1), whenConditionHolds: register(19), otherwise: register(21), condition: .notEqual),
            .moveImmediate(destination: register(0), value: 0),
            .branch(target: Self.stateAccessor),
        ], startingAt: 0x6000)
    }

    private var lateArgumentLoads: [ThunkOperation] {
        [
            .moveImmediate(destination: register(2), value: 4),
            .moveImmediate(destination: register(3), value: 0),
        ]
    }

    private func expectBothArmsBound(_ program: AccessorThunkProgram, checking expectedCheck: PlatformAvailabilityCheck, _ name: String, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(program.availabilityCheck == expectedCheck, "\(name)", sourceLocation: sourceLocation)
        #expect(program.limitations.isEmpty, "\(name): \(program.limitations)", sourceLocation: sourceLocation)
        #expect(program.candidates == [
            ThunkCandidate(reference: stateBound(toArgument: 0), condition: .availabilitySatisfied),
            ThunkCandidate(reference: stateBound(toArgument: 1), condition: .availabilityNotSatisfied),
        ], "\(name)", sourceLocation: sourceLocation)
    }

    /// No shape holds all four immediates — two come back from a helper that
    /// returns, two are loaded before the call — but at the call to the
    /// function the environment names as the check, `w0`–`w3` are four
    /// known immediates: that call is the version check, and its arms are
    /// read. Before, the thunk had no recognized check, its two arms read
    /// as different types, and it answered nothing (13 thunks of the macOS
    /// 27.2 cache, GameCenterUI's among them).
    @Test func checkWhoseImmediatesAnOutlinedHelperReturnsIsRecognizedAtTheCall() throws {
        let expectedCheck = PlatformAvailabilityCheck(platform: 1, major: 26, minor: 4, patch: 0, checkFunctionAddress: Self.namedPlatformVersionCheck)
        for (name, thunk) in [
            ("cbz", helperReturnedArgumentsThunk(lateArgumentLoads: lateArgumentLoads)),
            ("csel ne", helperReturnedArgumentsSelectThunk()),
        ] {
            let program = AccessorThunkAnalyzer.analyze(instructions: thunk, environment: namedCheckEnvironment())
            expectBothArmsBound(program, checking: expectedCheck, name)
        }
    }

    /// The thunk loads `w1` and branches into a body shared with other
    /// thunks, which loads the other three, calls the check and decides on
    /// its answer — inside the function the evaluator follows. That
    /// decision is the version check's: the body's run is not retried the
    /// other way (which would see two types and answer nothing), and the
    /// thunk's two runs are the two arms.
    @Test func checkWhoseImmediatesASharedBodyWritesIsRecognizedAtTheCall() throws {
        let program = AccessorThunkAnalyzer.analyze(instructions: sharedCheckBodyThunk(), environment: namedCheckEnvironment())
        expectBothArmsBound(
            program,
            checking: PlatformAvailabilityCheck(platform: 1, major: 15, minor: 0, patch: 0, checkFunctionAddress: Self.namedPlatformVersionCheck),
            "shared body"
        )
    }

    /// A function nothing names is not taken for the check by the values in
    /// `w0`–`w3` when it is called: any call can be handed four small
    /// constants. Photos' and AgenticFeedbackUI's stripped checks stay
    /// placeholders.
    @Test func checkFunctionWithoutANameIsNotRecognizedFromRegisters() throws {
        let environment = namedCheckEnvironment(namesTheCheck: false)
        for (name, thunk) in [
            ("helper returning the immediates", helperReturnedArgumentsThunk(lateArgumentLoads: lateArgumentLoads)),
            ("shared body", sharedCheckBodyThunk()),
        ] {
            let program = AccessorThunkAnalyzer.analyze(instructions: thunk, environment: environment)
            #expect(program.availabilityCheck == nil, "\(name)")
            #expect(program.candidates.isEmpty, "\(name): \(program.candidates)")
        }
    }

    /// The named check is recognized from the registers only when all four
    /// are immediates a version check can take: each a 32-bit value, the
    /// first a Mach-O platform.
    @Test func registersNotAllKnownAtTheCallAreNotRecognized() throws {
        let cases: [String: (lateArgumentLoads: [ThunkOperation], helperPlatform: Int64)] = [
            "w3 never loaded": ([.moveImmediate(destination: register(2), value: 4)], 1),
            "w2 holding a type": ([.moveRegister(destination: register(2), source: register(19)), .moveImmediate(destination: register(3), value: 0)], 1),
            "w3 negative": ([.moveImmediate(destination: register(2), value: 4), .moveImmediate(destination: register(3), value: -1)], 1),
            "PLATFORM_UNKNOWN": (lateArgumentLoads, 0),
            "function type flags for a platform": (lateArgumentLoads, 0x7400_0000),
        ]
        for (name, testCase) in cases {
            let program = AccessorThunkAnalyzer.analyze(
                instructions: helperReturnedArgumentsThunk(lateArgumentLoads: testCase.lateArgumentLoads),
                environment: namedCheckEnvironment(helperPlatform: testCase.helperPlatform)
            )
            expectUnrecognizedCheckAnswersNothing(program, name)
        }
    }

    /// Two version checks in one thunk select among three types, which no
    /// pair of arms describes: `if #available(26) { A } else if
    /// #available(15) { B } else { C }`. The first check alone read as
    /// "26 or later: A, before: C", and B was never printed.
    @Test func twoVersionCheckCallsAnswerNothing() throws {
        let secondCheckIndex = 11
        let lastArmIndex = 21
        let thunk = sequence([
            .loadPairFromMemory(first: register(19), second: register(21), base: register(0), displacement: 0, adjustsBase: false),
            .loadFromMemory(destination: register(20), base: register(0), displacement: 16),
        ] + checkArgumentLoads(platform: 1, major: 26, minor: 0, patch: 0) + [
            .call(target: Self.namedPlatformVersionCheck),
            .branchIfZero(register: register(0), target: 0x6000 + UInt64(secondCheckIndex * 4)),
            .moveRegister(destination: register(1), source: register(19)),
            .moveImmediate(destination: register(0), value: 0),
            .branch(target: Self.stateAccessor),
        ] + checkArgumentLoads(platform: 1, major: 15, minor: 0, patch: 0) + [
            .call(target: Self.namedPlatformVersionCheck),
            .branchIfZero(register: register(0), target: 0x6000 + UInt64(lastArmIndex * 4)),
            .moveRegister(destination: register(1), source: register(21)),
            .moveImmediate(destination: register(0), value: 0),
            .branch(target: Self.stateAccessor),
            .unmodelled(writtenRegisters: []),
            .moveRegister(destination: register(1), source: register(20)),
            .moveImmediate(destination: register(0), value: 0),
            .branch(target: Self.stateAccessor),
        ], startingAt: 0x6000)
        let program = AccessorThunkAnalyzer.analyze(instructions: thunk, environment: namedCheckEnvironment())
        #expect(program.candidates.isEmpty, "\(program.candidates)")
        #expect(program.limitations.contains(.selectionNotRecognized), "\(program.limitations)")
    }

    /// `if #available(26) { A } else <second check> { B } else { C }`, the
    /// first check loaded inline before a call to `checkFunctionAddress`
    /// and `secondCheck` standing for the second; `A`, `B` and `C` are the
    /// thunk's arguments 0, 2 and 1.
    private func threeWaySelectionThunk(checkFunctionAddress: UInt64, secondCheck: [ThunkOperation]) -> [ThunkInstruction] {
        let secondCheckIndex = 11
        let secondCheckEndIndex = secondCheckIndex + secondCheck.count
        let lastArmIndex = secondCheckEndIndex + 5
        return sequence([
            .loadPairFromMemory(first: register(19), second: register(21), base: register(0), displacement: 0, adjustsBase: false),
            .loadFromMemory(destination: register(20), base: register(0), displacement: 16),
        ] + checkArgumentLoads(platform: 1, major: 26, minor: 0, patch: 0) + [
            .call(target: checkFunctionAddress),
            .branchIfZero(register: register(0), target: 0x6000 + UInt64(secondCheckIndex * 4)),
            .moveRegister(destination: register(1), source: register(19)),
            .moveImmediate(destination: register(0), value: 0),
            .branch(target: Self.stateAccessor),
        ] + secondCheck + [
            .branchIfZero(register: register(0), target: 0x6000 + UInt64(lastArmIndex * 4)),
            .moveRegister(destination: register(1), source: register(21)),
            .moveImmediate(destination: register(0), value: 0),
            .branch(target: Self.stateAccessor),
            .unmodelled(writtenRegisters: []),
            .moveRegister(destination: register(1), source: register(20)),
            .moveImmediate(destination: register(0), value: 0),
            .branch(target: Self.stateAccessor),
        ], startingAt: 0x6000)
    }

    /// The ways a second check can follow the first, each to the function
    /// at `checkFunctionAddress`: inline, behind an outlined helper that
    /// tail-calls it, and with an argument the evaluator cannot read.
    private func secondCheckShapes(checkFunctionAddress: UInt64) -> [(name: String, operations: [ThunkOperation])] {
        [
            ("inline", checkArgumentLoads(platform: 1, major: 15, minor: 0, patch: 0) + [.call(target: checkFunctionAddress)]),
            ("behind an outlined helper", [.call(target: Self.outlinedHelper)]),
            ("an argument unreadable", [
                .moveImmediate(destination: register(0), value: 1),
                .moveImmediate(destination: register(1), value: 15),
                .moveRegister(destination: register(2), source: register(19)),
                .moveImmediate(destination: register(3), value: 0),
                .call(target: checkFunctionAddress),
            ]),
        ]
    }

    /// The same three-way selection with `__isPlatformVersionAtLeast`
    /// stripped, as it is in most third-party apps. The shapes find the
    /// first check, whose function the evaluator leaves opaque; the second
    /// call to it was then neither followed nor recognized, its answer
    /// unknown, and its `cbz` the policy's — so the thunk read as "26 or
    /// later: A, before: C", B never printed. Any second call to the check
    /// function answers nothing, whatever its shape.
    @Test func twoVersionCheckCallsToAStrippedCheckAnswerNothing() throws {
        let environment = undecodableCheckEnvironment(helper: authenticatedCheckHelper(major: 15, minor: 0))
        for (name, secondCheck) in secondCheckShapes(checkFunctionAddress: Self.platformVersionCheck) {
            let program = AccessorThunkAnalyzer.analyze(
                instructions: threeWaySelectionThunk(checkFunctionAddress: Self.platformVersionCheck, secondCheck: secondCheck),
                environment: environment
            )
            #expect(program.candidates.isEmpty, "\(name): \(program.candidates)")
            #expect(program.limitations.contains(.selectionNotRecognized), "\(name): \(program.limitations)")
        }
    }

    /// The same with the check named: a second call is a second check
    /// whether or not its arguments can be read — read at the call, it
    /// was only noticed when all four were known.
    @Test func twoVersionCheckCallsToANamedCheckAnswerNothing() throws {
        var environment = NamedRuntimeEntryEnvironment()
        environment.calleesByAddress[Self.platformVersionCheck] = .availabilityCheck
        environment.functionsByAddress[Self.outlinedHelper] = authenticatedCheckHelper(major: 15, minor: 0)
        for (name, secondCheck) in secondCheckShapes(checkFunctionAddress: Self.platformVersionCheck) {
            let program = AccessorThunkAnalyzer.analyze(
                instructions: threeWaySelectionThunk(checkFunctionAddress: Self.platformVersionCheck, secondCheck: secondCheck),
                environment: environment
            )
            #expect(program.candidates.isEmpty, "\(name): \(program.candidates)")
            #expect(program.limitations.contains(.selectionNotRecognized), "\(name): \(program.limitations)")
        }
    }

    /// A call to the function the environment names as the check whose
    /// arguments cannot all be read, with no shape finding a check: one arm
    /// leaves with a type, the other with nothing. Without a recognized
    /// check the rule for an unread conditional took the arm that named a
    /// type as the answer on every OS — the rule meant for a cache probe,
    /// whose warm arm returns an unnameable word. The conditional is the
    /// check's, so the thunk answers nothing: in the thunk itself, in a
    /// function it calls (whose other-way rule took the same pick), and
    /// through a GOT slot binding to the check, which leaves no address to
    /// read the call at.
    @Test func unreadableCallToANamedCheckAnswersNothing() throws {
        let unreadableArm: UInt64 = 0xCF00
        let checkSlot: UInt64 = 0xE000
        /// The arguments, `w3` never loaded, the call, `cbz`; satisfied
        /// reads argument 0, not satisfied jumps to an undecodable function.
        func splitOnCheck(_ checkCall: [ThunkOperation], startingAt start: UInt64, leavesThroughReturn: Bool) -> [ThunkInstruction] {
            let prefix: [ThunkOperation] = [
                .loadPairFromMemory(first: register(19), second: register(21), base: register(0), displacement: 0, adjustsBase: false),
                .moveImmediate(destination: register(0), value: 1),
                .moveImmediate(destination: register(1), value: 26),
                .moveImmediate(destination: register(2), value: 0),
            ] + checkCall
            let notSatisfiedIndex = prefix.count + 5
            return sequence(prefix + [
                .branchIfZero(register: register(0), target: start + UInt64(notSatisfiedIndex * 4)),
                .moveRegister(destination: register(1), source: register(19)),
                .moveImmediate(destination: register(0), value: 0),
                leavesThroughReturn ? .call(target: Self.stateAccessor) : .branch(target: Self.stateAccessor),
                leavesThroughReturn ? .returnFromFunction : .unmodelled(writtenRegisters: []),
                .branch(target: unreadableArm),
            ], startingAt: start)
        }
        var environment = namedCheckEnvironment()
        environment.calleesBoundBySlot[checkSlot] = .availabilityCheck
        environment.functionsByAddress[Self.sharedCheckBody] = splitOnCheck([.call(target: Self.namedPlatformVersionCheck)], startingAt: Self.sharedCheckBody, leavesThroughReturn: true)
        let throughSlot: [ThunkOperation] = [
            .materializePageAddress(destination: register(16), pageBaseAddress: checkSlot),
            .loadFromMemory(destination: register(16), base: register(16), displacement: 0),
            .moveImmediate(destination: register(3), value: 0),
            .indirectCall(register: register(16)),
        ]
        for (name, thunk) in [
            ("in the thunk", splitOnCheck([.call(target: Self.namedPlatformVersionCheck)], startingAt: 0x6000, leavesThroughReturn: false)),
            ("in a function the thunk calls", sequence([
                .call(target: Self.sharedCheckBody),
                .returnFromFunction,
            ], startingAt: 0x6000)),
            ("through a GOT slot, arguments all known", splitOnCheck(throughSlot, startingAt: 0x6000, leavesThroughReturn: false)),
        ] {
            let program = AccessorThunkAnalyzer.analyze(instructions: thunk, environment: environment)
            expectUnrecognizedCheckAnswersNothing(program, name)
        }
    }

    /// A check the shapes recognize through a function the environment
    /// names is also seen at the call; the two are one check, read once.
    @Test func checkRecognizedByItsShapeAndAtTheCallIsOneCheck() throws {
        let program = AccessorThunkAnalyzer.analyze(
            instructions: fourImmediatesThenCallThunk(platform: 1, callTarget: Self.namedPlatformVersionCheck),
            environment: namedCheckEnvironment()
        )
        #expect(program.availabilityCheck == PlatformAvailabilityCheck(platform: 1, major: 0, minor: 0, patch: 0, checkFunctionAddress: Self.namedPlatformVersionCheck))
        #expect(program.limitations.isEmpty, "\(program.limitations)")
        #expect(program.candidates.map(\.condition) == [.availabilitySatisfied, .availabilityNotSatisfied])
    }

    // MARK: - Register tracking

    /// A call clobbers the caller-saved registers, so an address materialized
    /// before one must not be read back after it.
    @Test func forgetsCallerSavedRegistersAcrossACall() throws {
        var tracker = ThunkRegisterTracker()
        tracker.apply(.materializePageAddress(destination: register(8), pageBaseAddress: 0x1000))
        tracker.apply(.materializePageAddress(destination: register(19), pageBaseAddress: 0x2000))
        #expect(tracker.address(of: register(8)) == 0x1000)

        tracker.apply(.call(target: 0x3000))
        #expect(tracker.address(of: register(8)) == nil, "x8 is caller-saved")
        #expect(tracker.address(of: register(19)) == 0x2000, "x19 is callee-saved")
    }

    /// `add` completes an address when the base is one and computes an integer
    /// when it is not — conflating them would let a counter be read as a
    /// candidate address.
    @Test func keepsAddressesAndIntegersApart() throws {
        var tracker = ThunkRegisterTracker()
        tracker.apply(.materializePageAddress(destination: register(8), pageBaseAddress: 0x1F22C5000))
        tracker.apply(.addImmediate(destination: register(8), source: register(8), addend: 0x810))
        #expect(tracker.address(of: register(8)) == 0x1F22C5810)

        tracker.apply(.moveImmediate(destination: register(9), value: 16))
        tracker.apply(.addImmediate(destination: register(9), source: register(9), addend: 8))
        #expect(tracker.address(of: register(9)) == nil)
        #expect(tracker.immediate(of: register(9)) == 24)
    }

    /// A load's value lives in the binary, not the instruction, so the
    /// destination becomes unknown rather than keeping a stale address.
    @Test func forgetsARegisterLoadedFromMemory() throws {
        var tracker = ThunkRegisterTracker()
        tracker.apply(.materializePageAddress(destination: register(16), pageBaseAddress: 0x1F22C5000))
        tracker.apply(.loadFromMemory(destination: register(16), base: register(16), displacement: 0x3D0))
        #expect(tracker.address(of: register(16)) == nil)
    }
}
