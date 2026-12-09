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

    /// ControlCenter's thunk 42264 in shape: `bl <helper>; cbz w0`, each arm
    /// handing one of the thunk's arguments to an accessor. The arguments
    /// are in `x19` / `x21`, loaded by the thunk itself or — when
    /// `loadsItsOwnArguments` is false — by the helper.
    private func outlinedCheckThunk(loadsItsOwnArguments: Bool = true) -> [ThunkInstruction] {
        let notSatisfiedStart: UInt64 = 0x6000 + 7 * 4
        let prologue: [ThunkOperation] = loadsItsOwnArguments
            ? [.loadPairFromMemory(first: register(19), second: register(21), base: register(0), displacement: 0, adjustsBase: false)]
            : [.unmodelled(writtenRegisters: [])]
        return sequence(prologue + [
            .call(target: Self.outlinedHelper),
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
        ], startingAt: 0x6000)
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
    /// not the version check.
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
                environment: outlinedHelperEnvironment(helper: helper)
            )
            #expect(program.availabilityCheck == nil, "\(name)")
            #expect(program.candidates.allSatisfy { $0.condition == .unconditional }, "\(name): \(program.candidates)")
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
