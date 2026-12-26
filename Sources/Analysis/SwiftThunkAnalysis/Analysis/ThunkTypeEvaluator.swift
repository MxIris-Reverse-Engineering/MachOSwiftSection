import Foundation

/// Runs a thunk's instructions symbolically and reports the type left in
/// `x0` when the function leaves.
///
/// Symbolic, not simulated: registers and stack slots hold
/// ``ThunkTypeExpression`` terms, addresses and small integers — never bytes
/// — and a call to a known runtime entry point produces a term rather than
/// running anything. The thunks measured (SwiftUI, macOS 26; the fixture's
/// noncopyable fields) are built from three such calls only: a nominal
/// type's metadata accessor, `swift_getWitnessTable`, and
/// `__swift_instantiateConcreteTypeFromMangledNameV2`. A fourth,
/// `swift_getOpaqueTypeMetadata2`, names an opaque type by its descriptor —
/// an address in the image or the name a GOT slot binds to — an ordinal and
/// the arguments in a buffer (ControlCenter, macOS 27.2). Third-party apps
/// build function types at run time: `swift_getFunctionTypeMetadata0`…`3`,
/// `swift_getFunctionTypeMetadata`, `swift_getFunctionTypeMetadataGlobalActor`
/// and `swift_getExtendedFunctionTypeMetadata` name one from a flags word,
/// the parameters and the result — and the last two from a global actor,
/// extended flags and a thrown error type (``ThunkFunctionTypeDecoding``).
/// An Objective-C class is a class reference — a slot bound to its
/// `_OBJC_CLASS_$_` symbol, or rebased onto a class object of the image —
/// handed through `objc_opt_self` to `swift_getObjCClassMetadata`.
/// A generic owner's associated type comes from
/// `swift_getAssociatedTypeWitness`, which names the member of a generic
/// parameter — or of another associated type — a protocol's descriptor
/// names (`A.Element`); `swift_getAssociatedConformanceWitness` yields the
/// witness table a member of a member is asked through.
/// Every call the environment does not recognize makes the value that
/// depends on it unknown, and an unknown result is reported as `nil`, never
/// as a guess.
///
/// A call to the function the environment names as
/// `__isPlatformVersionAtLeast`, made with four known arguments, is a
/// version check read at its call: its answer is
/// ``Value/availabilityCheckResult(_:)``, and the run records the call and
/// the arm each conditional on that answer took, for the shape analyzer.
///
/// Control flow is followed, not flattened: a `b` inside the function jumps,
/// a `b` to a known callee is a tail call, and a conditional branch is
/// *decided* when its register is known — a runtime-capability flag such as
/// `_swift_runtimeSupportsNoncopyableTypes` counts as set, an address as
/// non-zero — and otherwise resolved by the caller's ``BranchPolicy``, which
/// is how the shape analyzer explores both arms of a version check.
///
/// ## Following a call the environment cannot name
///
/// A call whose target is neither an accessor nor a runtime entry point is
/// not the end of the road when the environment can hand over the callee's
/// instructions: the evaluator runs *them*, with the registers as they are
/// at the call, and takes what the callee leaves in `x0` as the call's
/// result. This is what reads a compiler-merged accessor (`…MaTm`): the
/// compiler folds every "check the cache, else call the accessor with this
/// argument" body into one function whose parameters are the cache slot,
/// the argument and the accessor itself — the type is entirely in the
/// caller's registers, and the merged body's own symbol names one of the
/// bodies folded into it, never the callee. The rules that keep this
/// honest: the callee is run with the caller's policy first and, when that
/// run decides a conditional and answers nothing, once more the other way
/// (the cache probe's warm path returns the unreadable cached word, its
/// cold path builds the type — the same rule the shape analyzer applies to
/// an unconditional thunk), and when both ways name types and the types
/// differ, the call's result is unknown rather than the policy's pick;
/// the availability check is never followed, so
/// its result stays unknown and the arms stay the analyzer's to explore; a
/// function already being followed is entered again only with other
/// arguments — the same `x0`–`x7` as the level already running it is a
/// recursion, and is refused; and the depth is capped. A lazy-cache helper
/// is re-entered that way: the constructor it calls through `x2` may end
/// by branching back into it with another cache, constructor and accessor
/// (Pasteboard Viewer's `0x1000229d4`). After the callee returns, `x1`–`x17` are forgotten and the
/// caller's own stack model is kept, as AAPCS64 promises — unless the callee
/// never moved the stack pointer. Such a callee is a helper the machine
/// outliner cut out of its caller's own body: it runs in the caller's frame,
/// sets the caller's registers and writes the caller's stack, so its whole
/// state when it leaves becomes the caller's, exactly as if inlined. A tail
/// call into a function the evaluator can neither name nor follow forgets
/// `x0`–`x17` before leaving, so a helper ending in one (the outlined version
/// check's `b <check>`) leaves nothing of its outgoing arguments behind.
///
/// Only a callee that *left* — through `ret` or a tail call — has a state
/// to take. A run that ended partway (a trap, a conditional branch the
/// evaluator cannot model, a jump out of the decoded range, the step
/// budget) stopped somewhere no running program returns from, so the
/// direction the policy chose is retried the other way, and when neither
/// leaves, the callee is taken as AAPCS64 describes it whatever its frame.
///
/// SIMD&FP registers are tracked as 64-bit words, two per register: enough
/// for the `q` register a thunk carries two argument words in from the
/// buffer to the stack. Across a call only word 0 of `v8`–`v15` survives.
/// `fmov xN, dM` reads word 0 into a general-purpose register — how an
/// outlined version-checked thunk's fallback arm returns the owner's
/// argument (`ldr q0, [sp]; fmov x0, d0`) — and `fmov dM, xN` writes it
/// and forgets word 1.
///
/// The stack is modelled as slots keyed by their offset from the stack
/// pointer *at entry*: `sub sp, sp, #48` moves the pointer, and every later
/// `[sp, #k]` is resolved through the moved value, so a buffer the thunk
/// builds with `str` / `stp` and hands to an accessor via `add x1, sp, #k`
/// reads back consistently. A prologue's pre-index pair store
/// (`stp x29, x30, [sp, #-16]!`) moves the pointer by its displacement and
/// keeps the stack, so a framed callee still reads the buffer its caller
/// built; any other write-back access makes the pointer unknown and forgets
/// the stack rather than being modelled.
public struct ThunkTypeEvaluator {
    /// What a register or stack slot is known to hold.
    public enum Value: Sendable, Hashable {
        case type(ThunkTypeExpression)
        case witnessTable
        case immediate(Int64)
        case address(UInt64)
        /// `x0` at entry: the argument buffer the runtime hands the thunk.
        case argumentBuffer
        /// A stack address, as an offset from the stack pointer at entry.
        case stackAddress(Int64)
        /// A runtime-capability flag (`_swift_runtimeSupportsNoncopyableTypes`)
        /// loaded from its GOT slot. Any runtime this analysis targets has
        /// the capability, so the flag reads as set.
        case runtimeCapabilityFlag(String)
        /// A function, loaded from a GOT slot that *binds* to it by name — a
        /// standalone file's pointer to another image's accessor, which the
        /// file itself holds no address for. Calling through the register
        /// (`blr`) applies the callee like a direct call.
        case functionReference(ThunkCallee)
        /// Another image's opaque type descriptor, loaded from a GOT slot
        /// that binds to it by name (``ThunkEvaluationEnvironment/opaqueTypeDescriptorName(boundInSlotAt:)``)
        /// — the file holds no address for it. Never zero, and no type. A
        /// bind to anything else the environment cannot classify is not
        /// one: it loads as unknown.
        case boundSymbol(String)
        /// A data symbol a slot binds to by name — or the symbol at an
        /// address — plus what was added to it: `$sytN + 8`. Never known to
        /// be zero or not: the symbol may be weakly imported and null.
        case boundDataSymbol(ThunkBoundDataSymbol, addend: Int64)
        /// What `__isPlatformVersionAtLeast` returned for this check: a
        /// call to the function the environment names as the check, made
        /// with four known arguments. Never known to be zero or not — a
        /// conditional on it is the policy's, and the arm the policy chose
        /// is recorded as one of the check's.
        case availabilityCheckResult(PlatformAvailabilityCheck)
        /// What a call returned that nobody can say more about: one to a
        /// function the environment does not know, or to an accessor whose
        /// arguments could not be named. As unknown as no value at all — but
        /// a conditional on it tests an answer somebody was asked for, a
        /// stripped version check's for one, not a word read from memory.
        /// `callNumber` tells one call of a run from another.
        case unreadCallResult(callNumber: Int)
        /// A word a followed function running in its caller's frame read from
        /// memory and returned. To a conditional it is that word and no
        /// call's answer — the function may be the caller's own load, cut out
        /// by the outliner — and to a caller returning it, what the call
        /// returned.
        case wordReturnedByCall(callNumber: Int)
    }

    /// How a conditional the evaluator cannot decide is resolved.
    public enum BranchPolicy: Sendable, Hashable {
        /// Fall through a `cbz` / `cbnz`; take a `csel`'s `otherwise` operand.
        case assumeConditionFalse
        /// Take the branch; take a `csel`'s `whenConditionHolds` operand.
        case assumeConditionTrue

        fileprivate var opposite: BranchPolicy {
            self == .assumeConditionFalse ? .assumeConditionTrue : .assumeConditionFalse
        }
    }

    /// One call a run made: which instruction made it and where it went.
    public struct CallSite: Sendable, Hashable {
        public let instructionIndex: Int
        /// The static target of a `bl` / `b`; `nil` for a call through a
        /// register, which has none — and which the shape analyzer's
        /// single-lookup fallback therefore never names.
        public let target: UInt64?

        public init(instructionIndex: Int, target: UInt64?) {
            self.instructionIndex = instructionIndex
            self.target = target
        }
    }

    /// One run's result.
    public struct Outcome: Sendable, Hashable {
        /// The type in `x0` when the function left; `nil` when it is unknown
        /// or the run never left the function.
        public let result: ThunkTypeExpression?
        /// The first conditional the policy had to decide, if any — the
        /// instruction the shape analyzer reads the branch condition off.
        public let decidedInstructionIndex: Int?
        /// Every call the run made, in order: each `bl` and `blr`, and each
        /// `b` or `br` that left the function (a tail call, whether or not
        /// the environment could name its target). An in-function jump is
        /// not a call. A call made inside a followed callee is listed under
        /// the instruction that entered the callee. The instruction index
        /// lets the shape analyzer separate an arm's calls from the
        /// availability check's own.
        public let callSites: [CallSite]
        /// `true` when the run left through `ret`. `false` for a tail call,
        /// a register jump, and a run that never left — the cases where the
        /// value in `x0` is *not* what the last call returned.
        public let leftThroughReturn: Bool
        public let limitations: [ThunkAnalysisLimitation]
        /// Every call the run made to the function the environment names as
        /// the version check with four known arguments, in order.
        var availabilityCheckCalls: [AvailabilityCheckCall] = []
        /// Every conditional the policy decided on such a call's answer, in
        /// order.
        var availabilityArms: [AvailabilityArm] = []
        /// The instructions that called a function the environment names as
        /// the version check — or entered the followed function calling it —
        /// where the call was not read as one: an argument unknown, or the
        /// function reached through a register. Its answer is unknown, and
        /// the conditional on it is a version check nobody read.
        var unrecognizedAvailabilityCheckCallIndices: [Int] = []
        /// Whether the first conditional the policy decided tests what a call
        /// returned (``Value/unreadCallResult``).
        var decidesOnUnreadCallResult = false
        /// Whether the function left with the last call's result still in
        /// `x0`, unread.
        var returnsUnreadCallResult = false
        /// Whether the run ended on a trap: a way through the function that
        /// no program that goes on takes.
        var endedInTrap = false

        /// Whether `answering`, the way the other policy went, says what the
        /// function returns although this one named nothing.
        ///
        /// It does for a cache probe: this way found the cache filled and
        /// returned the word in it, and `answering` built what goes in there.
        /// It does not when the conditional selects between two types and only
        /// one could be read: a version check nobody recognized, stripped of
        /// its name, whose readable arm would then print as the type on every
        /// system. Two things tell such a selection from a probe — the
        /// conditional tests what a call returned, where a probe tests a word
        /// it loaded, and this way makes a call the other does not, where a
        /// probe has nothing to build.
        func isAnswered(by answering: Outcome) -> Bool {
            if endedInTrap { return true }
            guard !decidesOnUnreadCallResult else { return false }
            let answeringCallIndices = Set(answering.callSites.map(\.instructionIndex))
            return callSites.allSatisfy { answeringCallIndices.contains($0.instructionIndex) }
        }

        public init(
            result: ThunkTypeExpression?,
            decidedInstructionIndex: Int?,
            callSites: [CallSite] = [],
            leftThroughReturn: Bool = false,
            limitations: [ThunkAnalysisLimitation]
        ) {
            self.result = result
            self.decidedInstructionIndex = decidedInstructionIndex
            self.callSites = callSites
            self.leftThroughReturn = leftThroughReturn
            self.limitations = limitations
        }
    }

    /// A call to the version check whose arguments were all known: the
    /// instruction that made it — or that entered the followed function
    /// making it — and what it checks.
    struct AvailabilityCheckCall: Sendable, Hashable {
        let instructionIndex: Int
        let check: PlatformAvailabilityCheck
    }

    /// A conditional the policy decided on a version check's answer: the
    /// instruction that decided it — or that entered the followed function
    /// deciding it — and whether the way the run went is the one the check
    /// takes when satisfied.
    struct AvailabilityArm: Sendable, Hashable {
        let check: PlatformAvailabilityCheck
        let decidedInstructionIndex: Int
        let isSatisfied: Bool
    }

    /// The runtime-capability flags a thunk tests, by GOT symbol name.
    static let runtimeCapabilityFlagNames: Set<String> = [
        "_swift_runtimeSupportsNoncopyableTypes",
        "swift_runtimeSupportsNoncopyableTypes",
    ]

    /// A run never steps more than this many instructions, so a loop the
    /// policy cannot escape ends instead of hanging.
    private static let maximumStepCount = 1024

    /// How many steps one top-level run takes in all, the functions it
    /// follows into included. The per-run bound alone let followed loops
    /// multiply: three levels of functions each looping round a call to the
    /// next ran about 512³ × 1024 steps (2026-12-04 codebase audit,
    /// finding 12). A thunk the compiler emits takes a few hundred.
    private static let maximumTotalStepCount = 16 * maximumStepCount

    /// How many functions deep a call is followed. A merged accessor is one
    /// level; two is a merged accessor reached through a local wrapper; four
    /// is a lazy-cache helper whose constructor re-enters it, around the
    /// constructor that builds the innermost type (helper, constructor,
    /// helper, constructor).
    private static let maximumFollowDepth = 4

    /// The argument registers a followed function's entry is told apart by:
    /// the same function entered again with the same `x0`–`x7` is a recursion.
    private static let argumentRegisters = (0...7).map { ThunkRegister(number: $0) }

    /// A function being followed: where it starts, and what its argument
    /// registers held when it was entered.
    private struct FollowedFunction {
        let entry: UInt64
        let argumentValues: [Value?]
    }

    private let environment: any ThunkEvaluationEnvironment
    private let instructions: [ThunkInstruction]
    private let indicesByAddress: [UInt64: Int]
    /// Call targets never followed into, whatever the environment says:
    /// the availability check, whose result must stay unknown.
    private let callTargetsLeftOpaque: Set<UInt64>
    /// The functions being followed, outermost first; empty for the thunk
    /// itself.
    private let followedFunctions: [FollowedFunction]
    private var valuesByRegister: [ThunkRegister: Value] = [:]
    /// The SIMD&FP registers, by 64-bit word.
    private var valuesBySIMDWord: [SIMDWord: Value] = [:]
    private var valuesByStackOffset: [Int64: Value] = [:]
    /// Whether any step assigned or forgot the stack pointer, or wrote
    /// back a base register — a function that did opened a frame of its
    /// own, and its state is not its caller's.
    private var movedStackPointer = false
    private var lastComparison: (register: ThunkRegister, value: Int64)?
    private var callSites: [CallSite] = []
    private var limitations: [ThunkAnalysisLimitation] = []
    private var availabilityCheckCalls: [AvailabilityCheckCall] = []
    private var availabilityArms: [AvailabilityArm] = []
    private var unrecognizedAvailabilityCheckCallIndices: [Int] = []
    /// Set by a step whose followed callee decided a version check's arm
    /// first: that step is then the run's decision too.
    private var followedCallDecidedAvailabilityArm = false
    /// What is left of `maximumTotalStepCount`, handed to each followed
    /// callee and taken back from it.
    private var remainingStepCount = ThunkTypeEvaluator.maximumTotalStepCount
    /// What `x0` held when the last run left the function, when it left
    /// with a meaningful `x0`: after `ret`, or after a tail call whose
    /// callee was applied. A tail call to an unknown callee leaves nothing.
    private var valueOnLeaving: Value?
    /// Whether the first conditional the policy decided tested an unread
    /// call result; `nil` until it has decided one.
    private var decidesOnUnreadCallResult: Bool?
    /// The number of the last call made, those inside followed callees
    /// counted: handed to each of them and taken back from it, so that no two
    /// calls whose results one state can hold share a number.
    private var lastCallNumber = 0
    /// Whether the last run left the function — through `ret` or a tail
    /// call — rather than ending partway. Only such a run's state is one the
    /// function's caller can be in afterwards.
    private var leftFunction = false

    /// `callTargetsLeftOpaque` names call targets the evaluator must not
    /// follow into even when the environment could decode them.
    public init(
        environment: any ThunkEvaluationEnvironment,
        instructions: [ThunkInstruction],
        callTargetsLeftOpaque: Set<UInt64> = []
    ) {
        self.init(environment: environment, instructions: instructions, callTargetsLeftOpaque: callTargetsLeftOpaque, followedFunctions: [])
        valuesByRegister[ThunkRegister(number: 0)] = .argumentBuffer
        valuesByRegister[.stackPointer] = .stackAddress(0)
    }

    private init(
        environment: any ThunkEvaluationEnvironment,
        instructions: [ThunkInstruction],
        callTargetsLeftOpaque: Set<UInt64>,
        followedFunctions: [FollowedFunction]
    ) {
        self.environment = environment
        self.instructions = instructions
        self.callTargetsLeftOpaque = callTargetsLeftOpaque
        self.followedFunctions = followedFunctions
        var indicesByAddress: [UInt64: Int] = [:]
        for (index, instruction) in instructions.enumerated() where indicesByAddress[instruction.address] == nil {
            indicesByAddress[instruction.address] = index
        }
        self.indicesByAddress = indicesByAddress
    }

    public func value(of register: ThunkRegister) -> Value? {
        valuesByRegister[register]
    }

    /// Runs from `startIndex` until the function leaves.
    public mutating func run(from startIndex: Int = 0, policy: BranchPolicy) -> Outcome {
        var index = startIndex
        var decidedInstructionIndex: Int?
        var steps = 0
        callSites = []
        limitations = []
        availabilityCheckCalls = []
        availabilityArms = []
        unrecognizedAvailabilityCheckCallIndices = []
        valueOnLeaving = nil
        leftFunction = false
        decidesOnUnreadCallResult = nil
        if followedFunctions.isEmpty {
            remainingStepCount = Self.maximumTotalStepCount
        }
        func finishedOutcome(result: ThunkTypeExpression?, leftThroughReturn: Bool = false) -> Outcome {
            var outcome = Outcome(
                result: result,
                decidedInstructionIndex: decidedInstructionIndex,
                callSites: callSites,
                leftThroughReturn: leftThroughReturn,
                limitations: limitations
            )
            outcome.availabilityCheckCalls = availabilityCheckCalls
            outcome.availabilityArms = availabilityArms
            outcome.unrecognizedAvailabilityCheckCallIndices = unrecognizedAvailabilityCheckCallIndices
            outcome.decidesOnUnreadCallResult = decidesOnUnreadCallResult ?? false
            outcome.returnsUnreadCallResult = leftFunction
                && (valueOnLeaving == .unreadCallResult(callNumber: lastCallNumber) || valueOnLeaving == .wordReturnedByCall(callNumber: lastCallNumber))
            return outcome
        }
        while index < instructions.count, steps < Self.maximumStepCount, remainingStepCount > 0 {
            steps += 1
            remainingStepCount -= 1
            let instruction = instructions[index]
            index += 1
            let instructionIndex = index - 1
            followedCallDecidedAvailabilityArm = false
            let stepResult = step(instruction, at: instructionIndex, policy: policy)
            if followedCallDecidedAvailabilityArm, decidedInstructionIndex == nil {
                decidedInstructionIndex = instructionIndex
            }
            switch stepResult {
            case .continue:
                continue
            case .jump(let target):
                guard let targetIndex = indicesByAddress[target] else {
                    return finishedOutcome(result: nil)
                }
                index = targetIndex
            case .decided(let jumpTarget):
                if decidedInstructionIndex == nil { decidedInstructionIndex = instructionIndex }
                if let jumpTarget {
                    guard let targetIndex = indicesByAddress[jumpTarget] else {
                        return finishedOutcome(result: nil)
                    }
                    index = targetIndex
                }
            case .unsupportedCondition:
                limitations.append(.unsupportedConditionCode)
            case .abandoned:
                var outcome = finishedOutcome(result: nil)
                if case .trap = instruction.operation { outcome.endedInTrap = true }
                return outcome
            case .left(let value, let throughReturn):
                valueOnLeaving = value
                leftFunction = true
                return finishedOutcome(result: Self.typeExpression(of: value), leftThroughReturn: throughReturn)
            }
        }
        return finishedOutcome(result: nil)
    }

    /// One 64-bit word of a SIMD&FP register: `index` 0 is the low half.
    private struct SIMDWord: Hashable {
        let register: ThunkRegister
        let index: Int
    }

    /// The number of 64-bit words a SIMD&FP register holds.
    private static let wordsPerSIMDRegister = 2

    private enum Step {
        case `continue`
        case jump(UInt64)
        /// A conditional the policy decided; the target when it jumped.
        case decided(jumpTarget: UInt64?)
        case unsupportedCondition
        /// The run ends here without the function leaving: a trap, or a
        /// conditional the evaluator cannot follow either way.
        case abandoned
        /// The function left, with this in `x0` when that is meaningful;
        /// `throughReturn` only for `ret`.
        case left(Value?, throughReturn: Bool)
    }

    private mutating func step(_ instruction: ThunkInstruction, at instructionIndex: Int, policy: BranchPolicy) -> Step {
        switch instruction.operation {
        case .materializePageAddress(let destination, let pageBaseAddress):
            assign(.address(pageBaseAddress), to: destination)
        case .addImmediate(let destination, let source, let addend):
            switch valuesByRegister[source] {
            case .address(let base):
                assign(.address(base &+ UInt64(bitPattern: addend)), to: destination)
            case .immediate(let base):
                assign(.immediate(base &+ addend), to: destination)
            case .stackAddress(let base):
                assign(.stackAddress(base &+ addend), to: destination)
            case .boundDataSymbol(let symbol, let base):
                assign(.boundDataSymbol(symbol, addend: base &+ addend), to: destination)
            default:
                forget(destination)
            }
        case .moveImmediate(let destination, let value):
            assign(.immediate(value), to: destination)
        case .moveImmediateKeepingOtherBits(let destination, let value, let shift):
            // Merged only into a known immediate; anything else — an
            // address, a type, an unknown word — has no bits to keep.
            assign(Self.mergingSixteenBits(value, shiftedBy: shift, into: valuesByRegister[destination]), to: destination)
        case .moveRegister(let destination, let source):
            assign(valuesByRegister[source], to: destination)
        case .loadFromMemory(let destination, let base, let displacement):
            assign(loaded(from: base, displacement: displacement), to: destination)
        case .loadFromSlot(let destination, let slotAddress):
            assign(loaded(fromSlotAt: slotAddress), to: destination)
        case .loadPairFromMemory(let first, let second, let base, let displacement, let adjustsBase):
            if adjustsBase {
                // A write-back moves the base past the pair, a general
                // register as much as the stack pointer.
                forgetStack()
                forget(base)
                forget(first)
                forget(second)
            } else {
                // Both words before either register: the base may be one of
                // the two (`ldp x0, x1, [x0]`).
                let firstWord = loaded(from: base, displacement: displacement)
                let secondWord = loaded(from: base, displacement: displacement + 8)
                assign(firstWord, to: first)
                assign(secondWord, to: second)
            }
        case .storeToMemory(let source, let base, let displacement):
            store(valuesByRegister[source], to: base, displacement: displacement)
        case .storePairToMemory(let first, let second, let base, let displacement, let adjustsBase):
            if adjustsBase {
                // A pre-index store onto the stack — a prologue's
                // `stp x29, x30, [sp, #-16]!` — stores the pair below the
                // pointer and moves the pointer there; what the stack held
                // stays, a buffer the caller built for an argument
                // included. A post-index store (the decoder keeps no
                // amount for it: its displacement is zero) or a base not
                // on the stack moves the base by an amount nobody knows.
                if displacement != 0, case .stackAddress(let baseOffset) = valuesByRegister[base] {
                    let movedBaseOffset = baseOffset &+ displacement
                    valuesByStackOffset[movedBaseOffset] = valuesByRegister[first]
                    valuesByStackOffset[movedBaseOffset &+ 8] = valuesByRegister[second]
                    assign(.stackAddress(movedBaseOffset), to: base)
                } else {
                    forgetStack()
                    forget(base)
                }
            } else {
                store(valuesByRegister[first], to: base, displacement: displacement)
                store(valuesByRegister[second], to: base, displacement: displacement + 8)
            }
        case .loadSIMDRegistersFromMemory(let destinations, let base, let displacement, let wordsPerRegister):
            for (registerIndex, destination) in destinations.enumerated() {
                for wordIndex in 0 ..< Self.wordsPerSIMDRegister {
                    let word = SIMDWord(register: destination, index: wordIndex)
                    guard wordIndex < wordsPerRegister else {
                        // A narrower load zeroes the rest of the register;
                        // nothing a thunk reads back as a type.
                        valuesBySIMDWord.removeValue(forKey: word)
                        continue
                    }
                    let wordDisplacement = displacement + Int64((registerIndex * wordsPerRegister + wordIndex) * 8)
                    valuesBySIMDWord[word] = loaded(from: base, displacement: wordDisplacement)
                }
            }
        case .storeSIMDRegistersToMemory(let sources, let base, let displacement, let wordsPerRegister):
            for (registerIndex, source) in sources.enumerated() {
                for wordIndex in 0 ..< min(wordsPerRegister, Self.wordsPerSIMDRegister) {
                    let wordDisplacement = displacement + Int64((registerIndex * wordsPerRegister + wordIndex) * 8)
                    store(valuesBySIMDWord[SIMDWord(register: source, index: wordIndex)], to: base, displacement: wordDisplacement)
                }
            }
        case .moveLowSIMDWord(let destination, let source):
            if source.isSIMD {
                // `fmov xN, dM`: word 0 of `vM`, whatever its high word holds.
                assign(valuesBySIMDWord[SIMDWord(register: source, index: 0)], to: destination)
            } else if destination.isSIMD {
                // `fmov dM, xN`: writing a `d` register zeroes its high word;
                // forgotten rather than modelled as zero, as a `d`-wide load
                // does — nothing a thunk reads back as a type.
                forget(destination)
                if let value = valuesByRegister[source] {
                    valuesBySIMDWord[SIMDWord(register: destination, index: 0)] = value
                }
            } else {
                forget(destination)
            }
        case .call(let target):
            recordCall(to: target, at: instructionIndex)
            call(environment.callee(at: target), staticTarget: target, at: instructionIndex, policy: policy)
        case .indirectCall(let register):
            recordCall(to: nil, at: instructionIndex)
            let (callee, staticTarget) = calleeHeld(by: register)
            call(callee, staticTarget: staticTarget, at: instructionIndex, policy: policy)
        case .branch(let target):
            // A branch to a known function is a tail call: the function's
            // result is that call's. A branch inside the function is a jump.
            // Anything else is a tail call to a function the environment
            // cannot name — followed when it can be decoded, and otherwise
            // leaving with an unknown result: the value in `x0` now is that
            // callee's first argument, not the answer.
            let callee = environment.callee(at: target)
            if case .unknown = callee, indicesByAddress[target] != nil {
                return .jump(target)
            }
            recordCall(to: target, at: instructionIndex)
            return tailCall(callee, staticTarget: target, at: instructionIndex, policy: policy)
        case .indirectBranch(let register):
            recordCall(to: nil, at: instructionIndex)
            let (callee, staticTarget) = calleeHeld(by: register)
            return tailCall(callee, staticTarget: staticTarget, at: instructionIndex, policy: policy)
        case .branchIfZero(let register, let target):
            guard let isZero = isZero(valuesByRegister[register]) else {
                let takesBranch = policy == .assumeConditionTrue
                noteDecision(on: valuesByRegister[register])
                // `cbz` jumps when the check answered false.
                recordAvailabilityArm(ifDecidingOn: valuesByRegister[register], at: instructionIndex, isSatisfied: !takesBranch)
                return .decided(jumpTarget: takesBranch ? target : nil)
            }
            return isZero ? .jump(target) : .continue
        case .branchIfNotZero(let register, let target):
            guard let isZero = isZero(valuesByRegister[register]) else {
                let takesBranch = policy == .assumeConditionTrue
                noteDecision(on: valuesByRegister[register])
                recordAvailabilityArm(ifDecidingOn: valuesByRegister[register], at: instructionIndex, isSatisfied: takesBranch)
                return .decided(jumpTarget: takesBranch ? target : nil)
            }
            return isZero ? .continue : .jump(target)
        case .compareImmediate(let register, let value):
            lastComparison = (register: register, value: value)
        case .conditionalSelect(let destination, let whenConditionHolds, let otherwise, let condition):
            let holds: Bool?
            switch condition {
            case .equal, .notEqual:
                if let lastComparison, let isEqual = isEqual(valuesByRegister[lastComparison.register], to: lastComparison.value) {
                    holds = condition == .equal ? isEqual : !isEqual
                } else {
                    holds = nil
                }
            case .unsupported:
                forget(destination)
                return .unsupportedCondition
            }
            if let holds {
                assign(valuesByRegister[holds ? whenConditionHolds : otherwise], to: destination)
                return .continue
            }
            let conditionHolds = policy == .assumeConditionTrue
            noteDecision(on: lastComparison.flatMap { valuesByRegister[$0.register] })
            if let lastComparison, lastComparison.value == 0 {
                // After `cmp w0, #0`, `eq` holds when the check answered
                // false and `ne` when it answered true.
                recordAvailabilityArm(
                    ifDecidingOn: valuesByRegister[lastComparison.register],
                    at: instructionIndex,
                    isSatisfied: condition == .notEqual ? conditionHolds : !conditionHolds
                )
            }
            assign(valuesByRegister[conditionHolds ? whenConditionHolds : otherwise], to: destination)
            return .decided(jumpTarget: nil)
        case .returnFromFunction:
            return .left(valuesByRegister[ThunkRegister(number: 0)], throughReturn: true)
        case .conditionalBranchNotModelled(let target):
            // Falling through onto a trap is not a path a running program
            // takes (the arm64e epilogue's pointer-authentication check:
            // `tbz x16, #62, Lreturn; brk`), so the branch is taken. Any
            // other case tests something unknown in a way the policy cannot
            // stand in for; the run ends here with no answer.
            if instructionIndex + 1 < instructions.count, case .trap = instructions[instructionIndex + 1].operation {
                return .jump(target)
            }
            limitations.append(.conditionalBranchNotModelled(mnemonic: instruction.mnemonic))
            return .abandoned
        case .trap:
            // The program would have crashed here; nothing it computed after
            // this point exists.
            return .abandoned
        case .signOrAuthenticatePointer:
            // The same pointer, signed or checked; the register keeps its value.
            break
        case .unmodelled(let writtenRegisters):
            for register in writtenRegisters {
                if register.isStackPointer { forgetStack() } else { forget(register) }
            }
        }
        return .continue
    }

    /// What `movk` leaves in a register that held `value`: the 16 bits at
    /// `shift` replaced by `bits`, the rest kept — or `nil` when the
    /// register held no known immediate.
    ///
    /// Merged across all 64 bits whatever the width the instruction named:
    /// a `w` register's reader (a function type's flags word) takes the low
    /// 32 bits, and those are exact either way.
    private static func mergingSixteenBits(_ bits: Int64, shiftedBy shift: Int, into value: Value?) -> Value? {
        guard case .immediate(let current) = value, (0 ..< 64).contains(shift) else { return nil }
        let mask = UInt64(0xFFFF) << UInt64(shift)
        let replacement = (UInt64(truncatingIfNeeded: bits) << UInt64(shift)) & mask
        return .immediate(Int64(bitPattern: (UInt64(bitPattern: current) & ~mask) | replacement))
    }

    /// The type a value stands for. A materialized address counts: a thunk
    /// that returns or passes an `adrp` / `add` address is handing over a
    /// metadata record (the `csel` shape returns one directly). So does a
    /// metadata symbol a slot binds to, at its address point: `$sSiN` as
    /// it is, the runtime's full record `$sytN` 8 bytes in — any other
    /// offset is the middle of a record.
    private static func typeExpression(of value: Value?) -> ThunkTypeExpression? {
        switch value {
        case .type(let expression): expression
        case .address(let address): .constantMetadata(address: address)
        case .boundDataSymbol(let symbol, let addend):
            symbol.metadataAddressPointOffset == addend ? .namedByMetadataSymbol(symbolName: symbol.name) : nil
        default: nil
        }
    }

    // MARK: - Deciding conditions

    /// Whether a value is zero, or `nil` when that is not known.
    private func isZero(_ value: Value?) -> Bool? {
        switch value {
        case .immediate(let immediate): immediate == 0
        case .runtimeCapabilityFlag, .address, .type, .witnessTable, .argumentBuffer, .stackAddress, .functionReference, .boundSymbol: false
        case .boundDataSymbol, .availabilityCheckResult, .unreadCallResult, .wordReturnedByCall, nil: nil
        }
    }

    private func isEqual(_ value: Value?, to immediate: Int64) -> Bool? {
        switch value {
        case .immediate(let known): known == immediate
        case .runtimeCapabilityFlag, .address, .type, .witnessTable, .argumentBuffer, .stackAddress, .functionReference, .boundSymbol: immediate == 0 ? false : nil
        case .boundDataSymbol, .availabilityCheckResult, .unreadCallResult, .wordReturnedByCall, nil: nil
        }
    }

    // MARK: - Memory

    private func loaded(from base: ThunkRegister, displacement: Int64) -> Value? {
        switch valuesByRegister[base] {
        case .argumentBuffer:
            guard displacement >= 0, displacement % 8 == 0 else { return nil }
            return .type(.argument(index: Int(displacement / 8)))
        case .stackAddress(let offset):
            return valuesByStackOffset[offset &+ displacement]
        case .address(let address):
            return loaded(fromSlotAt: address &+ UInt64(bitPattern: displacement))
        default:
            return nil
        }
    }

    /// What the slot at `slotAddress` holds: a runtime capability flag, a
    /// pointer the file stores, the function a bind names, the opaque type
    /// descriptor a bind names, or the data symbol a bind names (metadata,
    /// a descriptor, an Objective-C class). A bind to anything else is
    /// unknown.
    private func loaded(fromSlotAt slotAddress: UInt64) -> Value? {
        let symbolName = environment.slotSymbolName(at: slotAddress)
        if let symbolName, Self.runtimeCapabilityFlagNames.contains(symbolName) {
            return .runtimeCapabilityFlag(symbolName)
        }
        if let pointer = environment.pointer(at: slotAddress) {
            return .address(pointer)
        }
        // No pointer in the file: a bind, which holds only a name until dyld
        // fills the slot in. What that name is, as a callee.
        let boundCallee = environment.callee(boundInSlotAt: slotAddress)
        if case .unknown = boundCallee {
            // Not a function the environment can classify. An opaque type
            // descriptor, which the thunk hands to
            // `swift_getOpaqueTypeMetadata2`, is kept by name, and so is a
            // data symbol of a kind the environment knows (`$sytN`, which
            // the thunk adds 8 to); anything else — a function no
            // dependency image exports, a capability flag this analysis does
            // not know, a C global — is a value nobody knows. A test on a
            // data symbol stays the policy's too: it may be weak and null.
            if let descriptorName = environment.opaqueTypeDescriptorName(boundInSlotAt: slotAddress) {
                return .boundSymbol(descriptorName)
            }
            return environment.dataSymbol(boundInSlotAt: slotAddress).map { .boundDataSymbol($0, addend: 0) }
        }
        return .functionReference(boundCallee)
    }

    private mutating func store(_ value: Value?, to base: ThunkRegister, displacement: Int64) {
        guard case .stackAddress(let offset) = valuesByRegister[base] else { return }
        valuesByStackOffset[offset &+ displacement] = value
    }

    private mutating func forgetStack() {
        valuesByStackOffset.removeAll()
        forget(.stackPointer)
    }

    // MARK: - Calls

    /// What a register holds as a call target: a function reference from a
    /// bind, or an address the environment may know a function at. The
    /// address, when there is one, is what a follow needs.
    private func calleeHeld(by register: ThunkRegister) -> (callee: ThunkCallee, staticTarget: UInt64?) {
        switch valuesByRegister[register] {
        case .functionReference(let callee): (callee, nil)
        case .address(let address): (environment.callee(at: address), address)
        default: (.unknown, nil)
        }
    }

    private mutating func recordCall(to target: UInt64?, at instructionIndex: Int) {
        lastCallNumber += 1
        callSites.append(CallSite(instructionIndex: instructionIndex, target: target))
    }

    /// A call that returns here: applies a known callee, follows an unknown
    /// one into its body when it can be decoded, and otherwise forgets the
    /// result.
    private mutating func call(_ callee: ThunkCallee, staticTarget: UInt64?, at instructionIndex: Int, policy: BranchPolicy) {
        if case .unknown = callee, let staticTarget, let followed = follow(functionAt: staticTarget, calledFrom: instructionIndex, policy: policy) {
            takeEffects(of: followed)
            return
        }
        let availabilityCheck = availabilityCheck(madeBy: callee, at: staticTarget)
        apply(callee: callee)
        if let availabilityCheck {
            record(availabilityCheck, calledAt: instructionIndex)
        } else if case .availabilityCheck = callee {
            unrecognizedAvailabilityCheckCallIndices.append(instructionIndex)
        }
    }

    /// A call that does not return here: the function's result is the
    /// callee's.
    ///
    /// The state this function leaves with matters when it is itself a
    /// frameless callee being taken in whole: after a tail call it is what
    /// the tail-called function left, by the same rules as a call. A
    /// followed callee that never left counts as one nothing could follow:
    /// the tail call still leaves, with `x0`–`x17` forgotten and an unread
    /// result in `x0`, like a call's that nobody can say more about.
    private mutating func tailCall(_ callee: ThunkCallee, staticTarget: UInt64?, at instructionIndex: Int, policy: BranchPolicy) -> Step {
        if case .unknown = callee {
            guard let staticTarget, let followed = follow(functionAt: staticTarget, calledFrom: instructionIndex, policy: policy) else {
                // Unnamed and not followed — left opaque on purpose (the
                // availability check), or undecodable: it clobbers what any
                // callee may, and what it returns is unknown.
                apply(callee: callee)
                return .left(valuesByRegister[ThunkRegister(number: 0)], throughReturn: false)
            }
            takeEffects(of: followed)
            return .left(valuesByRegister[ThunkRegister(number: 0)], throughReturn: followed.leftThroughReturn)
        }
        let availabilityCheck = availabilityCheck(madeBy: callee, at: staticTarget)
        apply(callee: callee)
        if let availabilityCheck {
            record(availabilityCheck, calledAt: instructionIndex)
        } else if case .availabilityCheck = callee {
            unrecognizedAvailabilityCheckCallIndices.append(instructionIndex)
        }
        return .left(valuesByRegister[ThunkRegister(number: 0)], throughReturn: false)
    }

    // MARK: - The version check, read at its call

    /// The version check a call makes, read from the registers as they are:
    /// a call to the function the environment names as
    /// `__isPlatformVersionAtLeast`, at a static address, with `w0`–`w3`
    /// four known 32-bit immediates, the first a platform a version is
    /// checked against. `nil` for anything else.
    ///
    /// This is what reads a check whose immediates no one place holds:
    /// an outlined helper that loads `w0` and `w1` and *returns*, the thunk
    /// loading `w2` and `w3` before the call (13 thunks of the macOS 27.2
    /// cache); a thunk that loads `w1` and branches into a body shared with
    /// other thunks, which loads the rest (Ghostty). A function nothing
    /// names is never taken for the check this way — four small constants
    /// are what many calls take — so a stripped check is still recognized
    /// by the analyzer's shapes alone. A check reached through a register
    /// has no address to report, and is not recognized either.
    private func availabilityCheck(madeBy callee: ThunkCallee, at staticTarget: UInt64?) -> PlatformAvailabilityCheck? {
        guard case .availabilityCheck = callee, let staticTarget else { return nil }
        var arguments: [UInt32] = []
        for registerNumber in 0 ..< 4 {
            guard case .immediate(let value) = valuesByRegister[ThunkRegister(number: registerNumber)],
                  let argument = UInt32(exactly: value)
            else { return nil }
            arguments.append(argument)
        }
        guard AccessorThunkAnalyzer.isCheckedPlatform(Int64(arguments[0])) else { return nil }
        return PlatformAvailabilityCheck(
            platform: arguments[0],
            major: arguments[1],
            minor: arguments[2],
            patch: arguments[3],
            checkFunctionAddress: staticTarget
        )
    }

    /// Records a recognized check's call and leaves its answer in `x0`.
    private mutating func record(_ availabilityCheck: PlatformAvailabilityCheck, calledAt instructionIndex: Int) {
        availabilityCheckCalls.append(AvailabilityCheckCall(instructionIndex: instructionIndex, check: availabilityCheck))
        assign(.availabilityCheckResult(availabilityCheck), to: ThunkRegister(number: 0))
    }

    /// Notes what the first conditional the policy decides tests.
    private mutating func noteDecision(on value: Value?) {
        guard decidesOnUnreadCallResult == nil else { return }
        if case .unreadCallResult = value {
            decidesOnUnreadCallResult = true
        } else {
            decidesOnUnreadCallResult = false
        }
    }

    /// Records the arm a policy-decided conditional took when what it tests
    /// is a version check's answer.
    private mutating func recordAvailabilityArm(ifDecidingOn value: Value?, at instructionIndex: Int, isSatisfied: Bool) {
        guard case .availabilityCheckResult(let availabilityCheck) = value else { return }
        availabilityArms.append(AvailabilityArm(check: availabilityCheck, decidedInstructionIndex: instructionIndex, isSatisfied: isSatisfied))
    }

    private struct FollowedCall {
        let valueOnLeaving: Value?
        let leftThroughReturn: Bool
        /// `true` when the callee's run left it, through `ret` or a tail
        /// call; `false` when it ended partway, in a state no caller is in.
        let leftFunction: Bool
        /// `true` when the callee never moved the stack pointer: a helper
        /// the outliner cut out of its caller, running in the caller's
        /// frame. The state below is then the caller's — if it left.
        let ranInCallersFrame: Bool
        let valuesByRegister: [ThunkRegister: Value]
        let valuesBySIMDWord: [SIMDWord: Value]
        let valuesByStackOffset: [Int64: Value]
    }

    /// What a followed callee leaves its caller. A frameless one that left
    /// has its whole state become the caller's, as if inlined; any other is
    /// a callee as AAPCS64 describes it, which keeps the callee-saved
    /// registers and the caller's stack and clobbers the rest, with its
    /// result in `x0` — unknown when it never left.
    private mutating func takeEffects(of followed: FollowedCall) {
        let resultRegister = ThunkRegister(number: 0)
        let valueBeforeCall = valuesByRegister[resultRegister]
        if followed.leftFunction, followed.ranInCallersFrame {
            valuesByRegister = followed.valuesByRegister
            valuesBySIMDWord = followed.valuesBySIMDWord
            valuesByStackOffset = followed.valuesByStackOffset
            lastComparison = nil
            // A helper that left `x0` as it was returned nothing in it.
            guard valuesByRegister[resultRegister] != valueBeforeCall else { return }
        } else {
            forgetCallerSavedRegisters()
            assign(followed.valueOnLeaving ?? .unreadCallResult(callNumber: lastCallNumber), to: resultRegister)
        }
        // Whatever call inside the callee the result came from, here it is
        // this call's, and gets a number no other call's result has.
        switch valuesByRegister[resultRegister] {
        case nil, .wordReturnedByCall:
            lastCallNumber += 1
            assign(.wordReturnedByCall(callNumber: lastCallNumber), to: resultRegister)
        case .unreadCallResult(let callNumber) where callNumber != lastCallNumber:
            lastCallNumber += 1
            assign(.unreadCallResult(callNumber: lastCallNumber), to: resultRegister)
        default:
            break
        }
    }

    /// Runs the function at `target` with the registers as they are now and
    /// reports what it left in `x0`; `nil` when it is not one to follow —
    /// left opaque on purpose, already being followed with these very
    /// arguments, too deep, or not decodable. The callee's calls are
    /// recorded under `instructionIndex`.
    private mutating func follow(functionAt target: UInt64, calledFrom instructionIndex: Int, policy: BranchPolicy) -> FollowedCall? {
        let argumentValues = Self.argumentRegisters.map { valuesByRegister[$0] }
        guard !callTargetsLeftOpaque.contains(target),
              followedFunctions.count < Self.maximumFollowDepth,
              !followedFunctions.contains(where: { $0.entry == target && $0.argumentValues == argumentValues }),
              let calleeInstructions = environment.instructions(ofFunctionAt: target),
              !calleeInstructions.isEmpty
        else { return nil }
        let followedFunction = FollowedFunction(entry: target, argumentValues: argumentValues)
        var callee = followedEvaluator(instructions: calleeInstructions, followedFunction: followedFunction)
        var outcome = callee.run(policy: policy)
        remainingStepCount = callee.remainingStepCount
        lastCallNumber = callee.lastCallNumber
        // A callee that had to decide a conditional and answered nothing —
        // a run that never left answers nothing either — may have taken the
        // wrong arm: one that traps (a probe's failure path), or one that
        // returns something unnameable (a cache probe's warm path, where the
        // other arm builds the type). The other way is taken when it names a
        // type, which only a run that left does, or when it left and the
        // first did not — unless the way that named nothing is an arm of its
        // own (``Outcome/isAnswered(by:)``), which leaves the callee one that
        // selects between two types.
        //
        // A callee that decided a conditional and named a type is run the
        // other way too: when that way names a different type, the
        // conditional selects between the two, and which one the call
        // returns is not known — taking the policy's guess would hand the
        // caller a real type for a condition nobody read. The call then
        // returns nothing known.
        //
        // Neither applies when the first conditional the callee decided
        // tests a version check's answer: the policy's way is then an arm
        // of that check — the caller's runs take both — and the arm is the
        // caller's to report, at the instruction that entered the callee.
        let decidedAvailabilityArmFirst = outcome.decidedInstructionIndex != nil
            && outcome.availabilityArms.first?.decidedInstructionIndex == outcome.decidedInstructionIndex
        var selectsBetweenTypes = false
        // A call to the named check that was not read as one, made either
        // way, is the caller's to know of: the conditional this rule decides
        // may be that check's, which no pick between the ways answers.
        var callsUnrecognizedAvailabilityCheck = !outcome.unrecognizedAvailabilityCheckCallIndices.isEmpty
        if outcome.decidedInstructionIndex != nil, !decidedAvailabilityArmFirst {
            var otherWay = followedEvaluator(instructions: calleeInstructions, followedFunction: followedFunction)
            let otherOutcome = otherWay.run(policy: policy.opposite)
            remainingStepCount = otherWay.remainingStepCount
            lastCallNumber = max(lastCallNumber, otherWay.lastCallNumber)
            if !otherOutcome.unrecognizedAvailabilityCheckCallIndices.isEmpty {
                callsUnrecognizedAvailabilityCheck = true
            }
            if let result = outcome.result {
                if let otherResult = otherOutcome.result {
                    selectsBetweenTypes = otherResult != result
                } else {
                    selectsBetweenTypes = !otherOutcome.isAnswered(by: outcome)
                }
            } else if otherOutcome.result != nil, !outcome.isAnswered(by: otherOutcome) {
                selectsBetweenTypes = true
            } else if otherOutcome.result != nil || (otherWay.leftFunction && !callee.leftFunction) {
                callee = otherWay
                outcome = otherOutcome
            }
        }
        callSites += outcome.callSites.map { CallSite(instructionIndex: instructionIndex, target: $0.target) }
        limitations += outcome.limitations
        availabilityCheckCalls += outcome.availabilityCheckCalls.map { AvailabilityCheckCall(instructionIndex: instructionIndex, check: $0.check) }
        if callsUnrecognizedAvailabilityCheck {
            unrecognizedAvailabilityCheckCallIndices.append(instructionIndex)
        }
        if decidedAvailabilityArmFirst {
            availabilityArms += outcome.availabilityArms.map {
                AvailabilityArm(check: $0.check, decidedInstructionIndex: instructionIndex, isSatisfied: $0.isSatisfied)
            }
            followedCallDecidedAvailabilityArm = true
        }
        if selectsBetweenTypes {
            // Taken as AAPCS64 describes a callee whatever its frame: no
            // state of either way becomes the caller's.
            return FollowedCall(
                valueOnLeaving: nil,
                leftThroughReturn: outcome.leftThroughReturn,
                leftFunction: callee.leftFunction,
                ranInCallersFrame: false,
                valuesByRegister: [:],
                valuesBySIMDWord: [:],
                valuesByStackOffset: [:]
            )
        }
        return FollowedCall(
            valueOnLeaving: callee.valueOnLeaving,
            leftThroughReturn: outcome.leftThroughReturn,
            leftFunction: callee.leftFunction,
            ranInCallersFrame: !callee.movedStackPointer,
            valuesByRegister: callee.valuesByRegister,
            valuesBySIMDWord: callee.valuesBySIMDWord,
            valuesByStackOffset: callee.valuesByStackOffset
        )
    }

    private func followedEvaluator(instructions: [ThunkInstruction], followedFunction: FollowedFunction) -> ThunkTypeEvaluator {
        var followed = ThunkTypeEvaluator(
            environment: environment,
            instructions: instructions,
            callTargetsLeftOpaque: callTargetsLeftOpaque,
            followedFunctions: followedFunctions + [followedFunction]
        )
        followed.valuesByRegister = valuesByRegister
        followed.valuesBySIMDWord = valuesBySIMDWord
        followed.valuesByStackOffset = valuesByStackOffset
        followed.remainingStepCount = remainingStepCount
        followed.lastCallNumber = lastCallNumber
        return followed
    }

    private mutating func apply(callee: ThunkCallee) {
        let result: Value?
        switch callee {
        case .metadataAccessor(let address, let argumentSlots):
            result = boundType(accessorAddress: address, argumentSlots: argumentSlots).map { .type($0) } ?? .unreadCallResult(callNumber: lastCallNumber)
        case .witnessTableLookup:
            result = .witnessTable
        case .mangledNameInstantiation:
            let argumentAddresses = [ThunkRegister(number: 0), ThunkRegister(number: 1)].compactMap { register -> UInt64? in
                guard case .address(let address) = valuesByRegister[register] else { return nil }
                return address
            }
            result = argumentAddresses.isEmpty ? nil : .type(.instantiatedFromMangledName(argumentAddresses: argumentAddresses))
        case .metadataStateCheck:
            result = valuesByRegister[ThunkRegister(number: 1)]
        case .concreteTypeAccessor(let symbolName):
            result = .type(.namedByAccessorSymbol(symbolName: symbolName))
        case .opaqueTypeMetadata:
            result = opaqueType().map { .type($0) }
        case .functionTypeMetadata(let entryPoint):
            result = functionType(enteredThrough: entryPoint).map { .type(.function($0)) }
        case .associatedTypeWitness:
            result = associatedType().map { .type($0) }
        case .associatedConformanceWitness:
            result = .witnessTable
        case .tupleTypeMetadata(let entryPoint):
            result = tupleType(enteredThrough: entryPoint).map { .type(.tuple($0)) }
        case .objCClassObject:
            result = valuesByRegister[ThunkRegister(number: 0)]
        case .objCClassMetadata:
            result = objCClass().map { .type($0) }
        case .availabilityCheck, .unknown:
            result = .unreadCallResult(callNumber: lastCallNumber)
        case .typeByMangledNameInContext:
            result = nil
        }
        forgetCallerSavedRegisters()
        assign(result, to: ThunkRegister(number: 0))
    }

    /// AAPCS64: x0–x17 are caller-saved; the result lands in x0 afterwards.
    /// Of the SIMD&FP registers only the low 64 bits of `v8`–`v15` are
    /// callee-saved.
    private mutating func forgetCallerSavedRegisters() {
        for registerNumber in 0 ... 17 {
            forget(ThunkRegister(number: registerNumber))
        }
        valuesBySIMDWord = valuesBySIMDWord.filter { word, _ in
            word.index == 0 && (8 ... 15).contains(word.register.number - ThunkRegister.simd(0).number)
        }
        lastComparison = nil
    }

    /// The accessor's key arguments as the calling convention places them:
    /// `x1`–`x3` for up to three, else a buffer `x1` points at.
    private func accessorArgumentValues(count: Int) -> [Value?] {
        guard count > 0 else { return [] }
        if count <= 3 {
            return (1 ... count).map { valuesByRegister[ThunkRegister(number: $0)] }
        }
        guard case .stackAddress(let bufferOffset) = valuesByRegister[ThunkRegister(number: 1)] else {
            return Array(repeating: nil, count: count)
        }
        return (0 ..< count).map { valuesByStackOffset[bufferOffset &+ Int64($0 * 8)] }
    }

    private func boundType(accessorAddress: UInt64, argumentSlots: [ThunkArgumentSlot]) -> ThunkTypeExpression? {
        guard let typeArguments = Self.typeArguments(slots: argumentSlots, values: accessorArgumentValues(count: argumentSlots.count)) else { return nil }
        return .bound(accessorAddress: accessorAddress, typeArguments: typeArguments)
    }

    /// The type arguments among `values`, one per `.type` slot. A type
    /// argument the analysis cannot name makes the whole result unnameable;
    /// a witness-table slot's value is irrelevant to a name.
    private static func typeArguments(slots: [ThunkArgumentSlot], values: [Value?]) -> [ThunkTypeExpression]? {
        var typeArguments: [ThunkTypeExpression] = []
        for (slot, value) in zip(slots, values) {
            guard slot == .type else { continue }
            guard let expression = typeExpression(of: value) else { return nil }
            typeArguments.append(expression)
        }
        return typeArguments
    }

    /// What `swift_getOpaqueTypeMetadata2(request, arguments, descriptor,
    /// index)` returns for the registers as they are: the descriptor in
    /// `x2` — an address, or the name a GOT slot binds to — the ordinal as
    /// the immediate in `x3`, and the arguments in the buffer `x1` points at
    /// (a stack buffer, or the thunk's own). `nil` when any part is unknown.
    private func opaqueType() -> ThunkTypeExpression? {
        let descriptor: ThunkTypeExpression.OpaqueTypeDescriptorReference
        switch valuesByRegister[ThunkRegister(number: 2)] {
        case .address(let address): descriptor = .address(address)
        case .boundSymbol(let name): descriptor = .boundSymbol(name: name)
        default: return nil
        }
        guard case .immediate(let ordinal) = valuesByRegister[ThunkRegister(number: 3)], ordinal >= 0,
              let argumentSlots = environment.argumentSlots(ofOpaqueTypeDescriptor: descriptor)
        else { return nil }
        let argumentValues: [Value?]
        switch valuesByRegister[ThunkRegister(number: 1)] {
        case .stackAddress(let bufferOffset):
            argumentValues = argumentSlots.indices.map { valuesByStackOffset[bufferOffset &+ Int64($0 * 8)] }
        case .argumentBuffer:
            argumentValues = argumentSlots.indices.map { .type(.argument(index: $0)) }
        default:
            // No buffer a word can be read from; a descriptor that takes no
            // arguments still names its opaque type.
            argumentValues = Array(repeating: nil, count: argumentSlots.count)
        }
        guard let typeArguments = Self.typeArguments(slots: argumentSlots, values: argumentValues) else { return nil }
        return .opaqueType(descriptor: descriptor, ordinal: Int(ordinal), typeArguments: typeArguments)
    }

    /// What `swift_getAssociatedTypeWitness(request, witnessTable,
    /// conformingType, requirementsBase, associatedType)` returns for the
    /// registers as they are: the member the descriptor in `x4` names, of
    /// the type in `x2`. `nil` unless the type in `x2` is a generic
    /// parameter or another associated type — the compiler asks the runtime
    /// only for a type it does not know, so a concrete one means the call
    /// was misread — and `x3` and `x4` hold a requirements base and an
    /// associated type descriptor of one protocol, each a data symbol a
    /// slot binds to or one at an address the image names — by its symbol,
    /// or, stripped, by the protocol descriptor whose requirement it is.
    /// The witness table in `x1` names nothing.
    private func associatedType() -> ThunkTypeExpression? {
        guard case .type(let conformingType) = valuesByRegister[ThunkRegister(number: 2)] else { return nil }
        switch conformingType {
        case .argument, .associatedType:
            break
        default:
            return nil
        }
        guard let requirementsBase = descriptorSymbol(heldBy: ThunkRegister(number: 3), kind: .protocolRequirementsBaseDescriptor),
              let descriptor = descriptorSymbol(heldBy: ThunkRegister(number: 4), kind: .associatedTypeDescriptor),
              ProtocolDescriptorSymbols.belongToOneProtocol(
                  requirementsBaseNamed: requirementsBase.symbol.name,
                  associatedTypeDescriptorNamed: descriptor.symbol.name
              )
        else { return nil }
        let reference: ThunkTypeExpression.AssociatedTypeDescriptorReference = if let address = descriptor.address {
            .address(address, symbolName: descriptor.symbol.name)
        } else {
            .boundSymbol(name: descriptor.symbol.name)
        }
        return .associatedType(of: conformingType, descriptor: reference)
    }

    /// What `swift_getObjCClassMetadata(theClass)` returns for `x0` as it
    /// is: the class a slot binds to by its `_OBJC_CLASS_$_` symbol — the
    /// symbol itself, nothing added — a class object in the image whose
    /// runtime name the environment reads, or an address the environment
    /// names with an `_OBJC_CLASS_$_` symbol: in a dyld cache a class
    /// reference to another image's class holds that class's address, which
    /// the other image exports under the symbol. `nil` for anything else:
    /// the call would wrap any word as a class, so a word nobody can vouch
    /// for as one names nothing.
    private func objCClass() -> ThunkTypeExpression? {
        switch valuesByRegister[ThunkRegister(number: 0)] {
        case .boundDataSymbol(let symbol, let addend) where addend == 0:
            return symbol.objCClassRuntimeName.map { .objCClass(runtimeName: $0) }
        case .address(let address):
            if let runtimeName = environment.objCClassRuntimeName(at: address) {
                return .objCClass(runtimeName: runtimeName)
            }
            return environment.dataSymbol(at: address)?.objCClassRuntimeName.map { .objCClass(runtimeName: $0) }
        default:
            return nil
        }
    }

    /// The descriptor of `kind` `register` holds: a data symbol a slot
    /// binds to, at the symbol itself, or an address the image's symbol of
    /// that kind names — with the address. `nil` for anything else.
    private func descriptorSymbol(heldBy register: ThunkRegister, kind: ThunkBoundDataSymbol.Kind) -> (symbol: ThunkBoundDataSymbol, address: UInt64?)? {
        switch valuesByRegister[register] {
        case .boundDataSymbol(let symbol, let addend) where addend == 0 && symbol.kind == kind:
            return (symbol, nil)
        case .address(let address):
            guard let symbol = environment.dataSymbol(at: address), symbol.kind == kind else { return nil }
            return (symbol, address)
        default:
            return nil
        }
    }

    /// What a function type metadata entry point returns for the registers
    /// as they are: the flags word as the immediate in `w0`; the parameters
    /// in `x1`… for a register entry point, with the result after them, or
    /// in a stack buffer for the others, with the parameter flags in the
    /// constant array beside it — read only when the flags announce them.
    /// The general entry point takes the buffer in `x1`, the array in `x2`
    /// and the result in `x3`; the global actor and extended ones take a
    /// differentiability kind in `x1`, which must be zero, the buffer in
    /// `x2`, the array in `x3`, the result in `x4` and the global actor in
    /// `x5`, and the extended one the extended flags word in `w6` and the
    /// thrown error type in `x7` — a null `x5` or `x7` is none. `nil` when
    /// any word is unknown, any type unnameable, or the words are not ones
    /// ``ThunkFunctionTypeDecoding`` understands in full.
    private func functionType(enteredThrough entryPoint: ThunkCallee.FunctionTypeMetadataEntryPoint) -> ThunkTypeExpression.FunctionType? {
        guard case .immediate(let flagsValue) = valuesByRegister[ThunkRegister(number: 0)] else { return nil }
        // A `w` register: the word is the low 32 bits.
        let flagsWord = UInt32(truncatingIfNeeded: flagsValue)
        let parameterValues: [Value?]
        let parameterFlagsWords: [UInt32]?
        let resultValue: Value?
        var globalActor: ThunkTypeExpression?
        var extendedFlagsWord: UInt32?
        var thrownError: ThunkTypeExpression?
        switch entryPoint {
        case .parametersInRegisters(let count):
            guard (0 ... 3).contains(count) else { return nil }
            parameterValues = (0 ..< count).map { valuesByRegister[ThunkRegister(number: 1 + $0)] }
            // These entry points take no flags array; flags that announce
            // one are refused by the decoding.
            parameterFlagsWords = nil
            resultValue = valuesByRegister[ThunkRegister(number: 1 + count)]
        case .parameterBuffer:
            guard let buffered = bufferedParameters(flags: flagsWord, bufferRegister: ThunkRegister(number: 1), flagsArrayRegister: ThunkRegister(number: 2)) else { return nil }
            parameterValues = buffered.values
            parameterFlagsWords = buffered.flagsWords
            resultValue = valuesByRegister[ThunkRegister(number: 3)]
        case .globalActor, .extended:
            // A differentiable function type is built by an entry point
            // this does not model; any other kind here is not understood.
            guard case .immediate(0) = valuesByRegister[ThunkRegister(number: 1)],
                  let buffered = bufferedParameters(flags: flagsWord, bufferRegister: ThunkRegister(number: 2), flagsArrayRegister: ThunkRegister(number: 3)),
                  let globalActorArgument = Self.nullableType(of: valuesByRegister[ThunkRegister(number: 5)])
            else { return nil }
            parameterValues = buffered.values
            parameterFlagsWords = buffered.flagsWords
            resultValue = valuesByRegister[ThunkRegister(number: 4)]
            globalActor = globalActorArgument.type
            if entryPoint == .extended {
                guard case .immediate(let extendedFlagsValue) = valuesByRegister[ThunkRegister(number: 6)],
                      let thrownErrorArgument = Self.nullableType(of: valuesByRegister[ThunkRegister(number: 7)])
                else { return nil }
                // `w6`, like the flags word.
                extendedFlagsWord = UInt32(truncatingIfNeeded: extendedFlagsValue)
                thrownError = thrownErrorArgument.type
            }
        }
        var parameters: [ThunkTypeExpression] = []
        for value in parameterValues {
            guard let parameter = Self.typeExpression(of: value) else { return nil }
            parameters.append(parameter)
        }
        guard let result = Self.typeExpression(of: resultValue) else { return nil }
        return ThunkFunctionTypeDecoding.functionType(
            flags: flagsWord,
            extendedFlags: extendedFlagsWord,
            parameterFlags: parameterFlagsWords,
            parameters: parameters,
            result: result,
            globalActor: globalActor,
            thrownError: thrownError
        )
    }

    /// What a tuple type metadata entry point returns for the registers as
    /// they are: the elements in `x1`… for `swift_getTupleTypeMetadata2` /
    /// `3`, with the labels string in the register after them; for the
    /// general entry point, the flags word as the immediate in `x1`, as
    /// many elements as it counts from the stack buffer `x2` points at, and
    /// the labels string in `x3`. A null labels string is no labels; any
    /// other must be a constant the image holds that labels exactly the
    /// elements (``ThunkTupleTypeDecoding``). The request in `x0` and the
    /// proposed witnesses after the labels name nothing. `nil` when any
    /// element cannot be named, or any word is not understood.
    private func tupleType(enteredThrough entryPoint: ThunkCallee.TupleTypeMetadataEntryPoint) -> [ThunkTypeExpression.TupleElement]? {
        let elementValues: [Value?]
        let labelsValue: Value?
        switch entryPoint {
        case .elementsInRegisters(let count):
            guard (2 ... 3).contains(count) else { return nil }
            elementValues = (0 ..< count).map { valuesByRegister[ThunkRegister(number: 1 + $0)] }
            labelsValue = valuesByRegister[ThunkRegister(number: 1 + count)]
        case .elementBuffer:
            // `size_t` flags: the whole register.
            guard case .immediate(let flagsValue) = valuesByRegister[ThunkRegister(number: 1)],
                  let count = ThunkTupleTypeDecoding.elementCount(flags: UInt64(bitPattern: flagsValue)),
                  let values = stackBufferValues(count: count, at: ThunkRegister(number: 2))
            else { return nil }
            elementValues = values
            labelsValue = valuesByRegister[ThunkRegister(number: 3)]
        }
        var elementTypes: [ThunkTypeExpression] = []
        for value in elementValues {
            guard let elementType = Self.typeExpression(of: value) else { return nil }
            elementTypes.append(elementType)
        }
        let labels: [String?]
        switch labelsValue {
        case .immediate(0):
            labels = Array(repeating: nil, count: elementTypes.count)
        case .address(let labelsAddress):
            guard let labelsString = environment.cString(at: labelsAddress),
                  let parsedLabels = ThunkTupleTypeDecoding.labels(fromLabelsString: labelsString, elementCount: elementTypes.count)
            else { return nil }
            labels = parsedLabels
        default:
            return nil
        }
        return zip(labels, elementTypes).map { ThunkTypeExpression.TupleElement(label: $0, type: $1) }
    }

    /// The parameters of an entry point that takes them in a stack buffer:
    /// as many words as the flags count from the buffer `bufferRegister`
    /// points at, and — when the flags announce them — as many parameter
    /// flags words from the constant array `flagsArrayRegister` points at.
    /// `nil` when the buffer cannot be read, or announced flags cannot:
    /// those are no reason to assume the defaults.
    private func bufferedParameters(flags flagsWord: UInt32, bufferRegister: ThunkRegister, flagsArrayRegister: ThunkRegister) -> (values: [Value?], flagsWords: [UInt32]?)? {
        let announced = ThunkFunctionTypeDecoding.announcedParameters(flags: flagsWord)
        guard let values = stackBufferValues(count: announced.count, at: bufferRegister) else { return nil }
        guard announced.hasParameterFlags else { return (values, nil) }
        guard case .address(let arrayAddress) = valuesByRegister[flagsArrayRegister],
              let words = environment.uint32Values(at: arrayAddress, count: announced.count),
              words.count == announced.count
        else { return nil }
        return (values, words)
    }

    /// A type a runtime entry point takes as a pointer that may be null —
    /// the global actor, the thrown error type.
    private enum NullableType {
        case null
        case type(ThunkTypeExpression)

        var type: ThunkTypeExpression? {
            switch self {
            case .null: nil
            case .type(let type): type
            }
        }
    }

    /// What `value` passes for a nullable type: null for the immediate
    /// zero, a type when it names one, and `nil` — not understood — for
    /// anything else.
    private static func nullableType(of value: Value?) -> NullableType? {
        if case .immediate(0) = value { return .null }
        return typeExpression(of: value).map { .type($0) }
    }

    /// The `count` words of the stack buffer `register` points at — a
    /// function type's parameters, a tuple type's elements; `[]` for no
    /// words whatever it holds, `nil` when it is no stack address
    /// or a word was never stored.
    private func stackBufferValues(count: Int, at register: ThunkRegister) -> [Value?]? {
        guard count > 0 else { return [] }
        guard case .stackAddress(let bufferOffset) = valuesByRegister[register] else { return nil }
        var values: [Value?] = []
        for index in 0 ..< count {
            guard let value = valuesByStackOffset[bufferOffset &+ Int64(index * 8)] else { return nil }
            values.append(value)
        }
        return values
    }

    // MARK: - Registers

    private mutating func assign(_ value: Value?, to register: ThunkRegister) {
        guard !register.isZeroRegister else { return }
        if register.isStackPointer { movedStackPointer = true }
        guard !register.isSIMD else {
            // SIMD&FP registers hold words, set only by their own loads
            // and `fmov`.
            forget(register)
            return
        }
        if let value, !Self.isUnreasonablyLarge(value) {
            valuesByRegister[register] = value
        } else {
            valuesByRegister.removeValue(forKey: register)
        }
    }

    /// How many nodes a type may be made of before it counts as unknown.
    ///
    /// The step bounds do not bound a type: three instructions that hand an
    /// accessor its own result twice double it, and thirty rounds, a fraction
    /// of one function, make a term nothing could compare or print. The
    /// largest type a real thunk builds has a few dozen.
    private static let maximumTypeNodeCount = 1024

    private static func isUnreasonablyLarge(_ value: Value) -> Bool {
        guard case .type(let expression) = value else { return false }
        return !expression.hasAtMost(nodeCount: maximumTypeNodeCount)
    }

    private mutating func forget(_ register: ThunkRegister) {
        if register.isStackPointer { movedStackPointer = true }
        if register.isSIMD {
            for wordIndex in 0 ..< Self.wordsPerSIMDRegister {
                valuesBySIMDWord.removeValue(forKey: SIMDWord(register: register, index: wordIndex))
            }
        }
        valuesByRegister.removeValue(forKey: register)
    }
}
