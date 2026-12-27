import Foundation
import MachOKit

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
/// arguments are read in the helper — or in both, when the outliner cut
/// them in two (Rex: three in the thunk, the fourth in the helper). And a
/// thunk can be nothing but a `b` to the function holding all of this
/// (LinearMouse), which is then read in its place.
///
/// Where no one place holds the four immediates — an outlined helper loads
/// `w0` and `w1` and *returns*, the thunk loading the rest before calling
/// the check (the macOS 27.2 cache); a thunk loads `w1` and branches into
/// a body shared with other thunks, which loads the rest (Ghostty) — the
/// check is read at its call instead: the evaluator, calling the function
/// the environment names as `__isPlatformVersionAtLeast` with all four
/// arguments known, reports the call and the arm each run took on its
/// answer. One such call is the thunk's check; two answer nothing, as does
/// one beside the check the shapes found.
///
/// A second check is not always read as one: the check is usually
/// stripped, and a call to a function the evaluator leaves opaque answers
/// nothing it can name; or the second call's arguments are unknown. So the
/// check function the shapes found is counted at every call the runs made —
/// more than one call to it answers nothing — and a call to the function
/// the environment names as the check that was not read as one answers
/// nothing too, except at the check the shapes found: the conditional on
/// its answer is a version check, not a probe whose readable arm is the
/// answer.
///
/// A kind-9 *field record*'s thunk has no version check at all (the fixture's
/// noncopyable fields, `SwiftUI.Drag.LazyItem<A>.state`): it tests a
/// runtime-capability flag, or probes a cache and builds the type on a miss.
///
/// All of them are read the same way, by ``ThunkTypeEvaluator``: the thunk
/// is run symbolically twice, once assuming every conditional it cannot
/// decide is false and once assuming it is true. With a version check the
/// two runs are the two arms of `if #available`, and the instruction the
/// policy decided says which run is which; without one, the type the runs
/// leave with is the answer (a capability flag is decided by the evaluator
/// itself — the runtime has the capability — and a cache probe's warm arm
/// returns something unnameable, so the cold arm wins), and two runs
/// leaving with different types answer nothing: the conditional between
/// them is one the analysis did not recognize.
///
/// What the evaluator cannot name it does not guess at. A branch of a
/// version check that evaluates to nothing falls back to the *single-lookup*
/// reading — the run made exactly one call after the branch and returned
/// straight after it, so that call's callee is the answer, unless the
/// environment recognizes the callee as one of the runtime's entry points
/// rather than an accessor — and otherwise is reported as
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
        instructions thunkInstructions: [ThunkInstruction],
        environment: any ThunkEvaluationEnvironment = EmptyThunkEvaluationEnvironment()
    ) -> AccessorThunkProgram {
        guard let instructions = functionReachedThroughLoneBranches(from: thunkInstructions, environment: environment) else {
            return AccessorThunkProgram(availabilityCheck: nil, candidates: [], limitations: [.noRecognizedShape])
        }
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

        // The calls the runs saw the check named and its four arguments
        // known at — one per call, whichever run saw it.
        var checkCalls: [ThunkTypeEvaluator.AvailabilityCheckCall] = []
        for checkCall in conditionFalse.availabilityCheckCalls + conditionTrue.availabilityCheckCalls where !checkCalls.contains(checkCall) {
            checkCalls.append(checkCall)
        }

        // Calls to the function the environment names as the check whose
        // arguments the runs could not read, or that went through a
        // register.
        let unrecognizedCheckCallIndices = Set(
            conditionFalse.unrecognizedAvailabilityCheckCallIndices + conditionTrue.unrecognizedAvailabilityCheckCallIndices
        )

        guard let availabilityCallIndex, let availabilityCall else {
            // Without a check the shapes found, a conditional on an unread
            // check's answer would be taken for one the evaluator cannot
            // read — a cache probe — and its readable arm for the answer.
            guard unrecognizedCheckCallIndices.isEmpty else {
                return AccessorThunkProgram(availabilityCheck: nil, candidates: [], limitations: [.selectionNotRecognized])
            }
            if checkCalls.isEmpty {
                return unconditionalProgram(conditionFalse: conditionFalse, conditionTrue: conditionTrue, in: instructions, environment: environment)
            }
            return programOfCheckReadAtItsCall(checkCalls: checkCalls, conditionFalse: conditionFalse, conditionTrue: conditionTrue, in: instructions, environment: environment)
        }
        // A check the shapes found through a function the environment names
        // is seen at its call too, as that same call; any other call is a
        // second check — read at the call or not, and to the check function
        // by name or not.
        guard checkCalls.allSatisfy({ $0.instructionIndex == availabilityCallIndex && $0.check == availabilityCheck }),
              unrecognizedCheckCallIndices.isSubset(of: [availabilityCallIndex]),
              callsCheckFunctionAtMostOnce(availabilityCall.checkFunctionAddress, conditionFalse: conditionFalse, conditionTrue: conditionTrue)
        else {
            return AccessorThunkProgram(availabilityCheck: nil, candidates: [], limitations: [.selectionNotRecognized])
        }
        guard let selection = armSelection(decidedBy: conditionFalse.decidedInstructionIndex ?? conditionTrue.decidedInstructionIndex, in: instructions),
              selection.decidedIndex > availabilityCallIndex
        else {
            return availabilityProgram(availabilityCheck: availabilityCheck, selection: nil, conditionFalse: conditionFalse, conditionTrue: conditionTrue, environment: environment)
        }
        return availabilityProgram(
            availabilityCheck: availabilityCheck,
            selection: selection,
            conditionFalse: conditionFalse,
            conditionTrue: conditionTrue,
            environment: environment
        )
    }

    /// Whether the runs called `checkFunctionAddress` — the check the
    /// shapes found — from one instruction at most, and no run called it
    /// twice. A call made inside a followed function counts at the
    /// instruction that entered it, so a check behind an outlined helper
    /// is one call.
    ///
    /// This is what tells a second check apart when the check is stripped:
    /// the evaluator leaves the function opaque, so a second call to it is
    /// neither followed nor read — its answer is just unknown, and the
    /// conditional on it the policy's. `if #available(A) … else if
    /// #available(B) … else …` then read as two arms, "A: first, else:
    /// last", the middle type never printed.
    private static func callsCheckFunctionAtMostOnce(
        _ checkFunctionAddress: UInt64,
        conditionFalse: ThunkTypeEvaluator.Outcome,
        conditionTrue: ThunkTypeEvaluator.Outcome
    ) -> Bool {
        var callingInstructionIndices: Set<Int> = []
        for outcome in [conditionFalse, conditionTrue] {
            let calls = outcome.callSites.filter { $0.target == checkFunctionAddress }
            guard calls.count <= 1 else { return false }
            callingInstructionIndices.formUnion(calls.map(\.instructionIndex))
        }
        return callingInstructionIndices.count <= 1
    }

    // MARK: - A thunk that only branches to another

    /// How many lone `b`s in a row the analysis follows.
    private static let maximumLoneBranchHopCount = 2

    /// The instructions to analyze: the thunk's own, or — when the thunk
    /// begins with `b X` to a function the environment cannot name but can
    /// decode — that function's, up to ``maximumLoneBranchHopCount`` hops;
    /// `nil` when the chain is longer.
    ///
    /// The compiler can emit an accessor thunk as nothing but a jump to a
    /// shared body (LinearMouse's `0x1001fa340`, arm64: `b 0x1001f9c9c`),
    /// and the version check then lives in the body. Read in place, the
    /// thunk's instructions hold no check, so the evaluator would follow the
    /// jump as a tail call and run the check's own code — and the thunk
    /// would read as whichever arm that run took, unconditionally. Reading
    /// the body as the thunk is exact: a lone `b` hands over every argument
    /// register unchanged. A longer chain is not followed, and answers
    /// nothing rather than that unconditional reading.
    ///
    /// The `b` need not be all the decoder returned. When `X` lies ahead
    /// within the decoded window, the decoder reads the `b` as a jump inside
    /// the function and decodes on, through whatever functions sit between
    /// the thunk and `X`; their instructions are no part of the thunk, and
    /// a version check among them would be reported as the thunk's. So a
    /// leading `b` to an unnamed function is always read through, and when
    /// the function cannot be decoded the `b` alone is what is analyzed.
    private static func functionReachedThroughLoneBranches(
        from thunkInstructions: [ThunkInstruction],
        environment: any ThunkEvaluationEnvironment
    ) -> [ThunkInstruction]? {
        var instructions = thunkInstructions
        var hopCount = 0
        while let firstInstruction = instructions.first,
              case .branch(let target) = firstInstruction.operation,
              case .unknown = environment.callee(at: target) {
            guard hopCount < maximumLoneBranchHopCount else { return nil }
            guard let targetInstructions = environment.instructions(ofFunctionAt: target), !targetInstructions.isEmpty else {
                return [firstInstruction]
            }
            instructions = targetInstructions
            hopCount += 1
        }
        return instructions
    }

    // MARK: - No version check

    /// The answer of a thunk with no recognized version check: the type the
    /// runs leave with, when they agree on one.
    ///
    /// Without a check, a conditional the policy decided tests something
    /// the evaluator could not read. When one way answers nothing — a cache
    /// probe's warm arm returns the cached word — the other way's type is
    /// the answer, unless the silent way is an arm of its own whose type
    /// could not be read (``ThunkTypeEvaluator/Outcome/isAnswered(by:)``):
    /// a stripped version check in no shape the analysis knows, whose
    /// fallback type was then presented as the one on every OS.
    /// When both ways leave with a type and the types differ,
    /// the conditional selects between them, and taking either as the one
    /// answer prints a real type for a condition nobody named: a version
    /// check the analysis did not recognize (a platform out of range, an
    /// argument loaded out of order) reads this way, its unsatisfied arm
    /// presented as the type on every OS. The thunk then answers nothing —
    /// unless one arm is the empty-tuple stand-in a noncopyable field
    /// reports to a runtime without noncopyable generics
    /// (``isOldRuntimeStandIn(_:decidedBy:environment:)``), whose other
    /// arm is the field's type.
    private static func unconditionalProgram(
        conditionFalse: ThunkTypeEvaluator.Outcome,
        conditionTrue: ThunkTypeEvaluator.Outcome,
        in instructions: [ThunkInstruction],
        environment: any ThunkEvaluationEnvironment
    ) -> AccessorThunkProgram {
        if let conditionFalseExpression = conditionFalse.result,
           let conditionTrueExpression = conditionTrue.result,
           conditionFalseExpression != conditionTrueExpression {
            let decidingInstruction = (conditionFalse.decidedInstructionIndex ?? conditionTrue.decidedInstructionIndex).map { instructions[$0] }
            for (standIn, answer, answerExpression) in [
                (conditionTrue, conditionFalse, conditionFalseExpression),
                (conditionFalse, conditionTrue, conditionTrueExpression),
            ] where isOldRuntimeStandIn(standIn, decidedBy: decidingInstruction, environment: environment)
                && !isOldRuntimeStandIn(answer, decidedBy: decidingInstruction, environment: environment) {
                return AccessorThunkProgram(
                    availabilityCheck: nil,
                    candidates: [ThunkCandidate(reference: reference(for: answerExpression), condition: .unconditional)],
                    limitations: answer.limitations
                )
            }
            var limitations: [ThunkAnalysisLimitation] = [.selectionNotRecognized]
            for limitation in conditionFalse.limitations + conditionTrue.limitations where !limitations.contains(limitation) {
                limitations.append(limitation)
            }
            return AccessorThunkProgram(availabilityCheck: nil, candidates: [], limitations: limitations)
        }
        for (outcome, otherOutcome) in [(conditionFalse, conditionTrue), (conditionTrue, conditionFalse)] {
            guard let expression = outcome.result else { continue }
            guard otherOutcome.result != nil || otherOutcome.isAnswered(by: outcome) else {
                return AccessorThunkProgram(availabilityCheck: nil, candidates: [], limitations: [.selectionNotRecognized])
            }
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

    /// Whether `outcome` is the arm a noncopyable field's accessor takes on
    /// a runtime without noncopyable generics: it answers the empty tuple's
    /// metadata — `$sytN` plus 8, the runtime's full record at its address
    /// point — having called nothing, after the run decided a `cbz` /
    /// `cbnz`.
    ///
    /// The compiler emits it before the field's real metadata
    /// (`GenReflection.cpp`): `if !&swift_runtimeSupportsNoncopyableTypes {
    /// return &$sytN + 8 }`, the flag a weakly imported absolute symbol, so
    /// that an old runtime reflecting the field sees nothing it would
    /// mishandle. A standalone file's slot for the flag binds to its name,
    /// which decides the branch; in a dyld cache the slot is a bare zero
    /// with no name left, so the branch is the policy's, and the stand-in
    /// arm is what tells it apart. The field's type is the other arm.
    private static func isOldRuntimeStandIn(
        _ outcome: ThunkTypeEvaluator.Outcome,
        decidedBy decidingInstruction: ThunkInstruction?,
        environment: any ThunkEvaluationEnvironment
    ) -> Bool {
        guard outcome.callSites.isEmpty, let decidingInstruction else { return false }
        switch decidingInstruction.operation {
        case .branchIfZero, .branchIfNotZero: break
        default: return false
        }
        let symbol: ThunkBoundDataSymbol?
        switch outcome.result {
        case .namedByMetadataSymbol(let symbolName)?:
            symbol = ThunkBoundDataSymbol(name: symbolName, kind: .fullTypeMetadata)
        case .constantMetadata(let address)?:
            // The full record starts one word before the address point.
            symbol = address >= 8 ? environment.dataSymbol(at: address - 8) : nil
        default:
            symbol = nil
        }
        guard let symbol, symbol.kind == .fullTypeMetadata else { return false }
        return emptyTupleMetadataSymbolNames.contains(symbol.name)
    }

    /// `$sytN`, with and without the underscore a bind or an export spells.
    private static let emptyTupleMetadataSymbolNames: Set<String> = ["$sytN", "_$sytN"]

    // MARK: - A version check

    /// Which run took which arm of the version check: the instruction the
    /// runs first decided, whether the run that assumed the condition true
    /// took the satisfied arm, and whether that instruction is a branch
    /// with arms the single-lookup reading can slice.
    private struct ArmSelection {
        let decidedIndex: Int
        let conditionTrueIsSatisfied: Bool
        let isBranchSplit: Bool
    }

    /// The arms as the instruction the runs first decided reads the check's
    /// answer; `nil` when there is none, or it is no `cbz`, `cbnz` or `csel`
    /// on `eq` / `ne`.
    ///
    /// The comparison is against zero on the check's own result, so
    /// "condition true" means the check returned **false** for `cbz` and
    /// `csel … eq`, and **true** for `cbnz` and `csel … ne`. Getting this
    /// backwards would attribute each type to the wrong OS version — an
    /// error no amount of reading the output would reveal, since both
    /// answers are real types.
    private static func armSelection(decidedBy decidedIndex: Int?, in instructions: [ThunkInstruction]) -> ArmSelection? {
        guard let decidedIndex else { return nil }
        switch instructions[decidedIndex].operation {
        case .branchIfZero: return ArmSelection(decidedIndex: decidedIndex, conditionTrueIsSatisfied: false, isBranchSplit: true)
        case .branchIfNotZero: return ArmSelection(decidedIndex: decidedIndex, conditionTrueIsSatisfied: true, isBranchSplit: true)
        case .conditionalSelect(_, _, _, .equal): return ArmSelection(decidedIndex: decidedIndex, conditionTrueIsSatisfied: false, isBranchSplit: false)
        case .conditionalSelect(_, _, _, .notEqual): return ArmSelection(decidedIndex: decidedIndex, conditionTrueIsSatisfied: true, isBranchSplit: false)
        default: return nil
        }
    }

    /// The program of a thunk whose version check no shape found, but whose
    /// runs called the function the environment names as the check with
    /// all four arguments known (``ThunkTypeEvaluator``'s reading at the
    /// call): exactly one such call, and each run's first decision an arm
    /// of it, the two runs on opposite arms. The arm a run took is what the
    /// evaluator recorded — the conditional may lie inside a function the
    /// thunk branched into (Ghostty's shared body), where no instruction of
    /// the thunk's own says which way is which. Anything else answers
    /// nothing: two calls select among more types than two arms can name,
    /// and a run whose first decision was another conditional did not split
    /// on the check alone.
    private static func programOfCheckReadAtItsCall(
        checkCalls: [ThunkTypeEvaluator.AvailabilityCheckCall],
        conditionFalse: ThunkTypeEvaluator.Outcome,
        conditionTrue: ThunkTypeEvaluator.Outcome,
        in instructions: [ThunkInstruction],
        environment: any ThunkEvaluationEnvironment
    ) -> AccessorThunkProgram {
        guard checkCalls.count == 1 else {
            return AccessorThunkProgram(availabilityCheck: nil, candidates: [], limitations: [.selectionNotRecognized])
        }
        let checkCall = checkCalls[0]
        /// The arm a run took: its first decision, and every arm it recorded
        /// the same check and the same way.
        func arm(of outcome: ThunkTypeEvaluator.Outcome) -> ThunkTypeEvaluator.AvailabilityArm? {
            guard let first = outcome.availabilityArms.first,
                  first.decidedInstructionIndex == outcome.decidedInstructionIndex,
                  outcome.availabilityArms.allSatisfy({ $0.check == checkCall.check && $0.isSatisfied == first.isSatisfied })
            else { return nil }
            return first
        }
        guard let conditionFalseArm = arm(of: conditionFalse),
              let conditionTrueArm = arm(of: conditionTrue),
              conditionFalseArm.decidedInstructionIndex == conditionTrueArm.decidedInstructionIndex,
              conditionFalseArm.isSatisfied != conditionTrueArm.isSatisfied
        else {
            return availabilityProgram(availabilityCheck: checkCall.check, selection: nil, conditionFalse: conditionFalse, conditionTrue: conditionTrue, environment: environment)
        }
        let decidedIndex = conditionTrueArm.decidedInstructionIndex
        // A decision made inside a followed function is recorded at the
        // instruction that entered it, whose call sites cannot be sliced
        // into arms.
        let isBranchSplit: Bool
        switch instructions[decidedIndex].operation {
        case .branchIfZero, .branchIfNotZero: isBranchSplit = true
        default: isBranchSplit = false
        }
        return availabilityProgram(
            availabilityCheck: checkCall.check,
            selection: ArmSelection(decidedIndex: decidedIndex, conditionTrueIsSatisfied: conditionTrueArm.isSatisfied, isBranchSplit: isBranchSplit),
            conditionFalse: conditionFalse,
            conditionTrue: conditionTrue,
            environment: environment
        )
    }

    /// The candidates of a thunk with a version check, given which run took
    /// which arm; no candidate when `selection` is `nil` (the arms were not
    /// told apart) or either run met a limitation.
    private static func availabilityProgram(
        availabilityCheck: PlatformAvailabilityCheck?,
        selection: ArmSelection?,
        conditionFalse: ThunkTypeEvaluator.Outcome,
        conditionTrue: ThunkTypeEvaluator.Outcome,
        environment: any ThunkEvaluationEnvironment
    ) -> AccessorThunkProgram {
        var limitations: [ThunkAnalysisLimitation] = []
        for limitation in conditionFalse.limitations + conditionTrue.limitations where !limitations.contains(limitation) {
            limitations.append(limitation)
        }
        guard limitations.isEmpty else {
            return AccessorThunkProgram(availabilityCheck: availabilityCheck, candidates: [], limitations: limitations)
        }
        guard let selection else {
            return AccessorThunkProgram(availabilityCheck: availabilityCheck, candidates: [], limitations: [.selectionNotRecognized])
        }
        let decidedIndex = selection.decidedIndex
        let satisfiedOutcome = selection.conditionTrueIsSatisfied ? conditionTrue : conditionFalse
        let notSatisfiedOutcome = selection.conditionTrueIsSatisfied ? conditionFalse : conditionTrue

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
            // through `ret` with that call's result still in `x0` — a value
            // put there since is another one, and the callee's type is not
            // it — so the callee's identity is the
            // type (an accessor the environment does not know is still an
            // accessor). A `csel` has no arms to read this way, and a call
            // through a register has no target to name. Nor does a call the
            // environment recognizes as one of the runtime's entry points:
            // the arm then built its type and the evaluator could not name
            // it — `swift_getOpaqueTypeMetadata2` is no type's accessor.
            guard selection.isBranchSplit else {
                fallbackLimitations.append(.selectionNotRecognized)
                continue
            }
            let armCallSites = outcome.callSites.filter { $0.instructionIndex > decidedIndex }
            guard armCallSites.count == 1, let target = armCallSites[0].target, outcome.leftThroughReturn, outcome.returnsUnreadCallResult,
                  isLookupCallee(environment.callee(at: target))
            else {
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

    /// Whether a single lookup's one callee can be the type's accessor: one
    /// the environment names as an accessor, or one it cannot name at all.
    private static func isLookupCallee(_ callee: ThunkCallee) -> Bool {
        switch callee {
        case .metadataAccessor, .concreteTypeAccessor, .unknown:
            return true
        case .witnessTableLookup, .mangledNameInstantiation, .metadataStateCheck, .availabilityCheck, .opaqueTypeMetadata,
             .typeByMangledNameInContext, .functionTypeMetadata, .associatedTypeWitness, .associatedConformanceWitness,
             .tupleTypeMetadata, .objCClassObject, .objCClassMetadata:
            return false
        }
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
        /// The four immediate loads into `w0`–`w3`, in the thunk, in the
        /// helper, or split between the two.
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

    /// Finds the version check, trying three shapes in turn: a call preceded
    /// by exactly four immediates loaded into `w0`–`w3`; the call to an
    /// outlined helper that loads all four and tail-calls the check; and the
    /// call to one that loads the last of them, the thunk loading the first
    /// (``outlinedCheckCallSite(in:environment:)`` covers both).
    ///
    /// Shape-based rather than symbol-based because the function is
    /// compiler-rt's, statically linked, and carries no symbol in a stripped
    /// framework — there is nothing to match a name against. The immediates
    /// alone are not specific enough, though: a runtime call can take four
    /// small constants in argument order too (UTM's
    /// `swift_getFunctionTypeMetadataGlobalActor` call with flags
    /// `0x74000000` and three nulls was read as a check of "platform
    /// 1946157056"). So every shape also needs the first argument to be a
    /// Mach-O platform and the check function to be one the environment
    /// either cannot name or names as the check
    /// (``isAvailabilityCheck(argumentLoads:checkFunctionAddress:environment:)``).
    /// `PlatformAvailabilityCheck.checkFunctionAddress` carries the callee
    /// so a caller can cross-check it across thunks.
    private static func availabilityCallSite(
        in instructions: [ThunkInstruction],
        environment: any ThunkEvaluationEnvironment
    ) -> AvailabilityCallSite? {
        for (index, instruction) in instructions.enumerated() {
            guard case .call(let target) = instruction.operation,
                  let argumentLoads = immediateLoads(into: 0 ..< availabilityArgumentCount, endingBefore: index, in: instructions),
                  isAvailabilityCheck(argumentLoads: argumentLoads, checkFunctionAddress: target, environment: environment)
            else { continue }
            return AvailabilityCallSite(instructionIndex: index, argumentLoads: argumentLoads, checkFunctionAddress: target)
        }
        return outlinedCheckCallSite(in: instructions, environment: environment)
    }

    /// Whether four argument loads and the function they are handed to can
    /// be `__isPlatformVersionAtLeast`: the first argument is a platform
    /// `LC_BUILD_VERSION` can name — `PLATFORM_UNKNOWN` and `PLATFORM_ANY`
    /// are no platform a version is checked against — and the function is
    /// either the check as the environment names it, or one it cannot name
    /// at all (the check is often stripped: Eudic's `bl 0x10079eb90`). A
    /// function it names as anything else is that function, whatever its
    /// arguments look like.
    private static func isAvailabilityCheck(
        argumentLoads: [ThunkInstruction],
        checkFunctionAddress: UInt64,
        environment: any ThunkEvaluationEnvironment
    ) -> Bool {
        guard case .moveImmediate(_, let platformValue) = argumentLoads.first?.operation,
              isCheckedPlatform(platformValue)
        else { return false }
        switch environment.callee(at: checkFunctionAddress) {
        case .availabilityCheck, .unknown:
            return true
        default:
            return false
        }
    }

    /// Whether `value` is a platform a version is checked against: one
    /// `LC_BUILD_VERSION` can name, other than `PLATFORM_UNKNOWN` and
    /// `PLATFORM_ANY`. Shared with ``ThunkTypeEvaluator``, which reads the
    /// check's arguments from the registers at a call.
    static func isCheckedPlatform(_ value: Int64) -> Bool {
        guard value > 0, value <= Int64(UInt32.max), let platform = Platform(rawValue: UInt32(value)) else { return false }
        switch platform {
        case .unknown, .any:
            return false
        default:
            return true
        }
    }

    /// The instructions right before `endIndex` when they load immediates
    /// into exactly the registers `registerNumbers` names, in that order.
    private static func immediateLoads(into registerNumbers: Range<Int>, endingBefore endIndex: Int, in instructions: [ThunkInstruction]) -> [ThunkInstruction]? {
        guard endIndex >= registerNumbers.count else { return nil }
        let loads = Array(instructions[(endIndex - registerNumbers.count) ..< endIndex])
        let loadsInOrder = zip(loads, registerNumbers).allSatisfy { loadInstruction, registerNumber in
            guard case .moveImmediate(let destination, _) = loadInstruction.operation else { return false }
            return destination.number == registerNumber
        }
        return loadsInOrder ? loads : nil
    }

    /// A version check the machine outliner moved — wholly or in part — out
    /// of the thunk: a `bl H` where `H` runs in the thunk's frame and ends
    /// by loading the arguments the thunk did not and tail-calling the
    /// check.
    ///
    /// `-Osize` code (ControlCenter, macOS 27.2) shares one such helper per
    /// checked version among all the thunks that check it:
    /// `mov w0, #1; mov w1, #0x1a; mov w2, #4; mov w3, #0`, the arm64e
    /// return-address check, `b __isPlatformVersionAtLeast`. A helper may do
    /// other work before the immediates — loading the thunk's arguments —
    /// which is why the helper is followed rather than skipped. The outliner
    /// can also cut the immediates in two (Rex, arm64: `mov w0, #1; mov w1,
    /// #0xe; mov w2, #5; bl H` with `H` being `mov w3, #0; b <check>`), the
    /// thunk loading `w0`…`w(k−1)` right before the `bl` and the helper the
    /// rest.
    ///
    /// `H` counts only when all of these hold:
    /// - no instruction of `H` writes the stack pointer: a helper that opens
    ///   a frame of its own is not a piece of its caller;
    /// - `H` leaves through `b X` with `X` outside `H`;
    /// - right before that `b`, past the arm64e return-address check, are
    ///   the immediate loads into `wk`…`w3`, `k` being the number the thunk
    ///   loaded into `w0`…`w(k−1)` right before the `bl`;
    /// - when the thunk loaded any (`k > 0`), those loads are all of `H`
    ///   before the return-address check: anything else could overwrite an
    ///   argument the thunk loaded, and the check would read another
    ///   version than the one reported;
    /// - the arguments and `X` pass
    ///   ``isAvailabilityCheck(argumentLoads:checkFunctionAddress:environment:)``.
    ///
    /// A call to a function the environment names is never a helper, so
    /// only unnamed targets are decoded.
    private static func outlinedCheckCallSite(
        in instructions: [ThunkInstruction],
        environment: any ThunkEvaluationEnvironment
    ) -> AvailabilityCallSite? {
        for (index, instruction) in instructions.enumerated() {
            guard case .call(let helperAddress) = instruction.operation,
                  case .unknown = environment.callee(at: helperAddress)
            else { continue }
            guard let helperInstructions = environment.instructions(ofFunctionAt: helperAddress) else { continue }
            // The thunk's immediates are its share of a split check, or —
            // when the helper loads all four itself — dead loads the helper
            // overwrites.
            let leadingLoads = argumentLoadsLeadingIntoHelper(endingBefore: index, in: instructions)
            for thunkArgumentLoads in leadingLoads.isEmpty ? [leadingLoads] : [leadingLoads, []] {
                guard let (helperArgumentLoads, checkFunctionAddress) = outlinedCheck(
                    in: helperInstructions,
                    loadingArgumentsFrom: thunkArgumentLoads.count
                ) else { continue }
                let argumentLoads = thunkArgumentLoads + helperArgumentLoads
                guard isAvailabilityCheck(argumentLoads: argumentLoads, checkFunctionAddress: checkFunctionAddress, environment: environment) else { continue }
                return AvailabilityCallSite(instructionIndex: index, argumentLoads: argumentLoads, checkFunctionAddress: checkFunctionAddress)
            }
        }
        return nil
    }

    /// The thunk's share of a split check: the immediate loads into `w0`…
    /// `w(k−1)` right before the `bl` at `callIndex`, `k` read off the last
    /// of them; empty when the instruction before the `bl` is no such load,
    /// or when the run is not `w0`…`w(k−1)` in order with `k` below four.
    private static func argumentLoadsLeadingIntoHelper(endingBefore callIndex: Int, in instructions: [ThunkInstruction]) -> [ThunkInstruction] {
        guard callIndex > 0,
              case .moveImmediate(let lastDestination, _) = instructions[callIndex - 1].operation,
              lastDestination.number < availabilityArgumentCount - 1
        else { return [] }
        return immediateLoads(into: 0 ..< lastDestination.number + 1, endingBefore: callIndex, in: instructions) ?? []
    }

    /// The argument loads and check function of a helper that matches the
    /// shape ``outlinedCheckCallSite(in:environment:)`` describes, given
    /// that the thunk loaded the first `thunkArgumentCount` arguments.
    private static func outlinedCheck(
        in helper: [ThunkInstruction],
        loadingArgumentsFrom thunkArgumentCount: Int
    ) -> (argumentLoads: [ThunkInstruction], checkFunctionAddress: UInt64)? {
        guard let first = helper.first, let last = helper.last,
              case .branch(let checkFunctionAddress) = last.operation,
              checkFunctionAddress < first.address || checkFunctionAddress > last.address,
              !helper.contains(where: { writesStackPointer($0.operation) })
        else { return nil }
        var endIndex = helper.count - 1
        while endIndex > 0, isReturnAddressCheck(at: endIndex - 1, in: helper) {
            endIndex -= 1
        }
        let helperRegisters = thunkArgumentCount ..< availabilityArgumentCount
        guard let argumentLoads = immediateLoads(into: helperRegisters, endingBefore: endIndex, in: helper) else { return nil }
        if thunkArgumentCount > 0, endIndex != helperRegisters.count { return nil }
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
