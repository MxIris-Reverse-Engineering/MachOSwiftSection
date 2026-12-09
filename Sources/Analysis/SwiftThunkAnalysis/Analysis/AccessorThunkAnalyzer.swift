import Foundation

/// Reads a decoded thunk and says what it computes.
///
/// Works purely on ``ThunkInstruction`` values plus a
/// ``ThunkEvaluationEnvironment``, so it is exercised from synthesized
/// sequences with no binary and no disassembler in the way.
///
/// ## The shapes, as measured
///
/// The three thunks found in SwiftUI (macOS 26 shared cache) all start the
/// same way — four immediates into `w0`–`w3`, then a call to
/// `__isPlatformVersionAtLeast` — and then differ in how they use the result:
///
/// 1. `cmp w0, #0` + `csel` between two **metadata** addresses materialized by
///    `adrp` / `add` (`SwiftUI.ResolvedMenuStyle.Body`).
/// 2. `cbz w0` splitting into two branches, each calling one metadata
///    **accessor** (`SwiftUI.OnModifierKeysChangedModifier.Body`).
/// 3. The same split, but one branch *builds* its type through a chain of
///    calls rather than looking one up
///    (`SwiftUI.DefinesSearchCompletionModifier.Body`).
///
/// Code built for size can move the four immediates out of the thunk: the
/// machine outliner shares one helper per checked version — the immediates,
/// then a tail call to the check — and the thunk calls that helper instead
/// (ControlCenter, macOS 27.2). Such a `bl` is the version check too; the
/// arguments are read in the helper.
///
/// A kind-9 *field record*'s thunk has no version check at all (the fixture's
/// noncopyable fields, `SwiftUI.Drag.LazyItem<A>.state`): it tests a
/// runtime-capability flag, or probes a cache and builds the type on a miss.
///
/// All of them are read the same way, by ``ThunkTypeEvaluator``: the thunk
/// is run symbolically twice, once assuming every conditional it cannot
/// decide is false and once assuming it is true. With a version check the
/// two runs are the two arms of `if #available`, and the instruction the
/// policy decided says which run is which; without one, the first run that
/// leaves with a type is the answer (a capability flag is decided by the
/// evaluator itself — the runtime has the capability — and a cache probe's
/// warm arm returns something unnameable, so the cold arm wins).
///
/// What the evaluator cannot name it does not guess at. A branch of a
/// version check that evaluates to nothing falls back to the *single-lookup*
/// reading — the run made exactly one call after the branch and returned
/// straight after it, so that call's callee is the answer — and otherwise
/// is reported as
/// ``ThunkAnalysisLimitation/branchIsNotASingleLookup(condition:callCount:)``
/// with no candidate. The rule is stated over the **whole path the arm
/// runs**, join point and shared tail included, and a tail call counts as a
/// call: the first version sliced the arm at the join point, so a thunk
/// whose two arms each look one type up and then jointly hand it to
/// `ModifiedContent`'s accessor with a tail `b` read as two single lookups
/// and printed `_TaskModifier2` for a `Body` that is really
/// `ModifiedContent<_ViewModifier_Content<…>, _TaskModifier2>` (measured on
/// iOS 26.5 simulator SwiftUI, where the tail call goes through a GOT bind
/// the evaluator could not name). Naming an intermediate call's result
/// produces a real, fully-qualified, wrong type — the exact failure mode the
/// `.children` bug in `Node+OpaqueType.swift` had, and the one worth avoiding
/// twice.
public enum AccessorThunkAnalyzer {
    public static func analyze(
        instructions: [ThunkInstruction],
        environment: any ThunkEvaluationEnvironment = EmptyThunkEvaluationEnvironment()
    ) -> AccessorThunkProgram {
        let availabilityCall = availabilityCallSite(in: instructions, environment: environment)
        let availabilityCallIndex = availabilityCall?.instructionIndex
        let availabilityCheck = availabilityCall?.check

        // The availability check is the one call the evaluator must not
        // follow into: its result has to stay unknown for the conditional
        // after it to be the policy's to decide, both ways. Behind an
        // outlined helper that is the function the helper tail-calls; the
        // helper itself is followed, so what it does before the check —
        // loading the thunk's arguments — is kept.
        var callTargetsLeftOpaque: Set<UInt64> = []
        if let availabilityCall {
            callTargetsLeftOpaque.insert(availabilityCall.checkFunctionAddress)
        }
        var conditionFalseRun = ThunkTypeEvaluator(environment: environment, instructions: instructions, callTargetsLeftOpaque: callTargetsLeftOpaque)
        let conditionFalse = conditionFalseRun.run(policy: .assumeConditionFalse)
        var conditionTrueRun = ThunkTypeEvaluator(environment: environment, instructions: instructions, callTargetsLeftOpaque: callTargetsLeftOpaque)
        let conditionTrue = conditionTrueRun.run(policy: .assumeConditionTrue)

        guard let availabilityCallIndex else {
            return unconditionalProgram(conditionFalse: conditionFalse, conditionTrue: conditionTrue)
        }
        return availabilityProgram(
            availabilityCheck: availabilityCheck,
            availabilityCallIndex: availabilityCallIndex,
            conditionFalse: conditionFalse,
            conditionTrue: conditionTrue,
            in: instructions
        )
    }

    // MARK: - No version check

    private static func unconditionalProgram(
        conditionFalse: ThunkTypeEvaluator.Outcome,
        conditionTrue: ThunkTypeEvaluator.Outcome
    ) -> AccessorThunkProgram {
        for outcome in [conditionFalse, conditionTrue] {
            guard let expression = outcome.result else { continue }
            return AccessorThunkProgram(
                availabilityCheck: nil,
                candidates: [ThunkCandidate(reference: reference(for: expression), condition: .unconditional)],
                limitations: outcome.limitations
            )
        }
        return AccessorThunkProgram(
            availabilityCheck: nil,
            candidates: [],
            limitations: [.noRecognizedShape] + conditionFalse.limitations
        )
    }

    // MARK: - A version check

    private static func availabilityProgram(
        availabilityCheck: PlatformAvailabilityCheck?,
        availabilityCallIndex: Int,
        conditionFalse: ThunkTypeEvaluator.Outcome,
        conditionTrue: ThunkTypeEvaluator.Outcome,
        in instructions: [ThunkInstruction]
    ) -> AccessorThunkProgram {
        var limitations: [ThunkAnalysisLimitation] = []
        for limitation in conditionFalse.limitations + conditionTrue.limitations where !limitations.contains(limitation) {
            limitations.append(limitation)
        }
        guard limitations.isEmpty else {
            return AccessorThunkProgram(availabilityCheck: availabilityCheck, candidates: [], limitations: limitations)
        }
        // The check's result lands in `x0`, unknown to the evaluator, so the
        // first conditional it had to decide is the one that reads it.
        guard let decidedIndex = conditionFalse.decidedInstructionIndex ?? conditionTrue.decidedInstructionIndex,
              decidedIndex > availabilityCallIndex
        else {
            return AccessorThunkProgram(availabilityCheck: availabilityCheck, candidates: [], limitations: [.selectionNotRecognized])
        }

        // Which run is the satisfied arm. The comparison is against zero on
        // the check's own result, so "condition true" means the check
        // returned **false** for `cbz` and `csel … eq`, and **true** for
        // `cbnz` and `csel … ne`. Getting this backwards would attribute
        // each type to the wrong OS version — an error no amount of reading
        // the output would reveal, since both answers are real types.
        let conditionTrueIsSatisfied: Bool
        let isBranchSplit: Bool
        switch instructions[decidedIndex].operation {
        case .branchIfZero: (conditionTrueIsSatisfied, isBranchSplit) = (false, true)
        case .branchIfNotZero: (conditionTrueIsSatisfied, isBranchSplit) = (true, true)
        case .conditionalSelect(_, _, _, .equal): (conditionTrueIsSatisfied, isBranchSplit) = (false, false)
        case .conditionalSelect(_, _, _, .notEqual): (conditionTrueIsSatisfied, isBranchSplit) = (true, false)
        default:
            return AccessorThunkProgram(availabilityCheck: availabilityCheck, candidates: [], limitations: [.selectionNotRecognized])
        }
        let satisfiedOutcome = conditionTrueIsSatisfied ? conditionTrue : conditionFalse
        let notSatisfiedOutcome = conditionTrueIsSatisfied ? conditionFalse : conditionTrue

        var candidates: [ThunkCandidate] = []
        var fallbackLimitations: [ThunkAnalysisLimitation] = []
        // The satisfied branch comes first, so a caller that wants the one
        // answer today's OS gives can take `candidates.first` without
        // re-deriving the condition.
        for (outcome, condition) in [
            (satisfiedOutcome, ThunkCandidate.Condition.availabilitySatisfied),
            (notSatisfiedOutcome, ThunkCandidate.Condition.availabilityNotSatisfied),
        ] {
            if let expression = outcome.result {
                candidates.append(ThunkCandidate(reference: reference(for: expression), condition: condition))
                continue
            }
            // The single-lookup reading of that arm: the run made exactly one
            // call after the branch — join point and shared tail included, a
            // tail call counting as a call — to a static target, and left
            // through `ret` right after, so the callee's identity is the
            // type (an accessor the environment does not know is still an
            // accessor). A `csel` has no arms to read this way, and a call
            // through a register has no target to name.
            guard isBranchSplit else {
                fallbackLimitations.append(.selectionNotRecognized)
                continue
            }
            let armCallSites = outcome.callSites.filter { $0.instructionIndex > decidedIndex }
            guard armCallSites.count == 1, let target = armCallSites[0].target, outcome.leftThroughReturn else {
                fallbackLimitations.append(.branchIsNotASingleLookup(condition: condition, callCount: armCallSites.count))
                continue
            }
            candidates.append(ThunkCandidate(reference: .metadataAccessor(address: target), condition: condition))
        }
        var uniqueLimitations: [ThunkAnalysisLimitation] = []
        for limitation in fallbackLimitations where !uniqueLimitations.contains(limitation) {
            uniqueLimitations.append(limitation)
        }
        return AccessorThunkProgram(availabilityCheck: availabilityCheck, candidates: candidates, limitations: uniqueLimitations)
    }

    /// A constant metadata address is reported as the `.metadata` reference
    /// the first landing introduced; everything the evaluator built is
    /// `.constructed`.
    private static func reference(for expression: ThunkTypeExpression) -> ThunkCandidate.Reference {
        if case .constantMetadata(let address) = expression { return .metadata(address: address) }
        return .constructed(expression)
    }

    // MARK: - The availability check

    /// The number of arguments `__isPlatformVersionAtLeast` takes, and so the
    /// number of consecutive immediate loads that identify the call.
    private static let availabilityArgumentCount = 4

    /// Where a thunk calls the version check, what it checks, and the
    /// function that performs it.
    private struct AvailabilityCallSite {
        /// The `bl` in the thunk: to the check itself, or to the outlined
        /// helper that tail-calls it.
        let instructionIndex: Int
        /// The four immediate loads into `w0`–`w3`, in the thunk or in the
        /// helper.
        let argumentLoads: [ThunkInstruction]
        /// The check function, which the evaluator must not follow into.
        let checkFunctionAddress: UInt64

        /// `nil` when an argument is negative, which no version is.
        var check: PlatformAvailabilityCheck? {
            var arguments: [UInt32] = []
            for instruction in argumentLoads {
                guard case .moveImmediate(_, let value) = instruction.operation, value >= 0 else { return nil }
                arguments.append(UInt32(truncatingIfNeeded: value))
            }
            return PlatformAvailabilityCheck(
                platform: arguments[0],
                major: arguments[1],
                minor: arguments[2],
                patch: arguments[3],
                checkFunctionAddress: checkFunctionAddress
            )
        }
    }

    /// Finds the call preceded by exactly four immediates loaded into
    /// `w0`–`w3` — or, when the thunk has none, the call to an outlined
    /// helper that loads them and tail-calls the check
    /// (``outlinedCheckCallSite(in:environment:)``).
    ///
    /// Shape-based rather than symbol-based because the function is
    /// compiler-rt's, statically linked, and carries no symbol in a stripped
    /// framework — there is nothing to match a name against. The shape is
    /// specific enough in practice: a Swift metadata accessor's own calling
    /// convention puts a `MetadataRequest` in `x0` and pointers elsewhere, so
    /// four consecutive small immediates in argument order do not occur by
    /// accident. `PlatformAvailabilityCheck.checkFunctionAddress` carries the
    /// callee so a caller can cross-check it across thunks.
    private static func availabilityCallSite(
        in instructions: [ThunkInstruction],
        environment: any ThunkEvaluationEnvironment
    ) -> AvailabilityCallSite? {
        for (index, instruction) in instructions.enumerated() {
            guard case .call(let target) = instruction.operation,
                  let argumentLoads = checkArgumentLoads(endingBefore: index, in: instructions)
            else { continue }
            return AvailabilityCallSite(instructionIndex: index, argumentLoads: argumentLoads, checkFunctionAddress: target)
        }
        return outlinedCheckCallSite(in: instructions, environment: environment)
    }

    /// The four instructions before `endIndex` when they load immediates
    /// into `w0`, `w1`, `w2` and `w3`, in that order.
    private static func checkArgumentLoads(endingBefore endIndex: Int, in instructions: [ThunkInstruction]) -> [ThunkInstruction]? {
        guard endIndex >= availabilityArgumentCount else { return nil }
        let argumentLoads = Array(instructions[(endIndex - availabilityArgumentCount) ..< endIndex])
        let loadsArgumentsInOrder = argumentLoads.enumerated().allSatisfy { position, loadInstruction in
            guard case .moveImmediate(let destination, _) = loadInstruction.operation else { return false }
            return destination.number == position
        }
        return loadsArgumentsInOrder ? argumentLoads : nil
    }

    /// A version check the machine outliner moved out of the thunk: a `bl H`
    /// where `H` runs in the thunk's frame and ends by loading the four
    /// arguments and tail-calling the check.
    ///
    /// `-Osize` code (ControlCenter, macOS 27.2) shares one such helper per
    /// checked version among all the thunks that check it:
    /// `mov w0, #1; mov w1, #0x1a; mov w2, #4; mov w3, #0`, the arm64e
    /// return-address check, `b __isPlatformVersionAtLeast`. A helper may do
    /// other work before the immediates — loading the thunk's arguments —
    /// which is why the helper is followed rather than skipped.
    ///
    /// `H` counts only when all of these hold:
    /// - no instruction of `H` writes the stack pointer: a helper that opens
    ///   a frame of its own is not a piece of its caller;
    /// - `H` leaves through `b X` with `X` outside `H`;
    /// - right before that `b`, past the arm64e return-address check, are
    ///   the four immediate loads into `w0`–`w3`.
    ///
    /// A call to a function the environment names is never a helper, so
    /// only unnamed targets are decoded.
    private static func outlinedCheckCallSite(
        in instructions: [ThunkInstruction],
        environment: any ThunkEvaluationEnvironment
    ) -> AvailabilityCallSite? {
        for (index, instruction) in instructions.enumerated() {
            guard case .call(let helperAddress) = instruction.operation,
                  case .unknown = environment.callee(at: helperAddress),
                  let helperInstructions = environment.instructions(ofFunctionAt: helperAddress),
                  let (argumentLoads, checkFunctionAddress) = outlinedCheck(in: helperInstructions)
            else { continue }
            return AvailabilityCallSite(instructionIndex: index, argumentLoads: argumentLoads, checkFunctionAddress: checkFunctionAddress)
        }
        return nil
    }

    /// The argument loads and check function of a helper that matches the
    /// shape ``outlinedCheckCallSite(in:environment:)`` describes.
    private static func outlinedCheck(in helper: [ThunkInstruction]) -> (argumentLoads: [ThunkInstruction], checkFunctionAddress: UInt64)? {
        guard let first = helper.first, let last = helper.last,
              case .branch(let checkFunctionAddress) = last.operation,
              checkFunctionAddress < first.address || checkFunctionAddress > last.address,
              !helper.contains(where: { writesStackPointer($0.operation) })
        else { return nil }
        var endIndex = helper.count - 1
        while endIndex > 0, isReturnAddressCheck(at: endIndex - 1, in: helper) {
            endIndex -= 1
        }
        guard let argumentLoads = checkArgumentLoads(endingBefore: endIndex, in: helper) else { return nil }
        return (argumentLoads, checkFunctionAddress)
    }

    /// Whether the instruction at `index` is part of the arm64e
    /// return-address check before a tail call — `eor x16, x30, x30, lsl #1;
    /// tbz x16, #62, <tail>; brk #0xc471`: something writing only `x16` /
    /// `x17`, a conditional branch over a trap, or the trap.
    private static func isReturnAddressCheck(at index: Int, in instructions: [ThunkInstruction]) -> Bool {
        switch instructions[index].operation {
        case .unmodelled(let writtenRegisters):
            return !writtenRegisters.isEmpty && writtenRegisters.allSatisfy { $0.number == 16 || $0.number == 17 }
        case .conditionalBranchNotModelled:
            guard index + 1 < instructions.count, case .trap = instructions[index + 1].operation else { return false }
            return true
        case .trap:
            return true
        default:
            return false
        }
    }

    /// Whether an operation assigns or writes back the stack pointer.
    private static func writesStackPointer(_ operation: ThunkOperation) -> Bool {
        switch operation {
        case .materializePageAddress(let destination, _),
             .addImmediate(let destination, _, _),
             .moveImmediate(let destination, _),
             .moveImmediateKeepingOtherBits(let destination, _, _),
             .moveRegister(let destination, _),
             .moveLowSIMDWord(let destination, _),
             .loadFromMemory(let destination, _, _),
             .loadFromSlot(let destination, _),
             .conditionalSelect(let destination, _, _, _):
            return destination.isStackPointer
        case .loadPairFromMemory(let first, let second, let base, _, let adjustsBase):
            return first.isStackPointer || second.isStackPointer || (adjustsBase && base.isStackPointer)
        case .storePairToMemory(_, _, let base, _, let adjustsBase):
            return adjustsBase && base.isStackPointer
        case .unmodelled(let writtenRegisters):
            return writtenRegisters.contains(where: \.isStackPointer)
        case .storeToMemory, .loadSIMDRegistersFromMemory, .storeSIMDRegistersToMemory,
             .call, .branch, .indirectBranch, .indirectCall, .branchIfZero, .branchIfNotZero,
             .compareImmediate, .returnFromFunction, .conditionalBranchNotModelled,
             .signOrAuthenticatePointer, .trap:
            return false
        }
    }
}
