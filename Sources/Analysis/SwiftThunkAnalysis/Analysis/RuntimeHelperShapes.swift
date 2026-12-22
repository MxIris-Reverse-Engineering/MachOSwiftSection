import Foundation

/// Recognizes, by the shape of their instructions, the runtime helpers a
/// compiler emits into an image and a strip leaves nameless.
///
/// An unstripped image names its copy of
/// `__swift_instantiateConcreteTypeFromMangledName*` with a local symbol,
/// which the environment classifies by name; `strip -x` — what a shipped app
/// is — removes it, and the thunk then calls a function nothing names. The
/// evaluator could follow it, but the copy computes the name's address with
/// arithmetic it does not model (`asr`, `add x1, x1, w8, sxtw`) and calls an
/// entry point it does not model either. Recognized here, the copy is
/// classified like the named one and the thunk's own arguments — the cache
/// and the mangled-name reference — go down the existing path.
///
/// The same holds for the shim `libswiftCompatibilityConcurrency.a` links
/// into an app for `swift_getFunctionTypeMetadataGlobalActor`: it reaches
/// the runtime's entry point through a slot a `dispatch_once` block fills
/// from `dlsym`, which the evaluator cannot follow, and is recognized by
/// that whole chain instead.
///
/// Every criterion is an exact one: a function that differs in any of them
/// is not the helper and stays unknown, because a real, wrong type is worse
/// than a placeholder.
package enum RuntimeHelperShapes {
    /// How many frame-setup instructions may come before the copy loads its
    /// cache word: two register-pair saves, the frame pointer, the saved
    /// cache address, and a return-address signature, with room to spare.
    package static let maximumFrameSetupCount = 6

    /// Whether `instructions` is a copy of `__swift_instantiateConcreteTypeFromMangledName*`
    /// the compiler emitted into the image and the strip removed the name of.
    ///
    /// The four spellings (version 1 and 2, concrete and abstract) share the
    /// criteria:
    ///
    /// 1. The first thing the function does, after at most a frame set up,
    ///    is load the cache word from `[x0]`, with `x0` as it was handed
    ///    over, or from a copy of it (``loadsTheCacheWordFirst(_:)``).
    /// 2. It makes exactly one call — a `bl`, a `b` out of the function, or
    ///    a call or jump through a register — and the environment knows its
    ///    target as one of the runtime's mangled-name entry points.
    /// 3. Before that call, the two registers that carry the entry point's
    ///    generic environment and generic arguments hold zero: the helper
    ///    instantiates a concrete type, and a name resolved against an
    ///    environment the caller chose would be a different type.
    package static func isMangledNameInstantiationCopy(
        _ instructions: [ThunkInstruction],
        environment: any ThunkEvaluationEnvironment
    ) -> Bool {
        guard loadsTheCacheWordFirst(instructions),
              let firstAddress = instructions.first?.address,
              let lastAddress = instructions.last?.address
        else { return false }

        var callIndices: [Int] = []
        for (index, instruction) in instructions.enumerated() {
            switch instruction.operation {
            case .call, .indirectCall, .indirectBranch:
                callIndices.append(index)
            case .branch(let target) where target < firstAddress || target > lastAddress:
                callIndices.append(index)
            default:
                break
            }
        }
        guard callIndices.count == 1, let callIndex = callIndices.first else { return false }

        let target: UInt64
        switch instructions[callIndex].operation {
        case .call(let callTarget), .branch(let callTarget):
            target = callTarget
        default:
            return false
        }
        guard case .typeByMangledNameInContext(let entryPoint) = environment.callee(at: target) else { return false }

        var tracker = ThunkRegisterTracker()
        for instruction in instructions[..<callIndex] {
            tracker.apply(instruction.operation)
        }
        return entryPoint.genericEnvironmentRegisters.allSatisfy { tracker.immediate(of: $0) == 0 }
    }

    /// Whether the first instructions of a function load a word from `[x0]`
    /// before doing anything but set up a frame — the copy's first criterion,
    /// and all a caller needs to decode to rule most functions out.
    ///
    /// A frame set up is: storing registers to the stack, moving `sp` into
    /// `x29` or adjusting it, copying a register into a callee-saved one
    /// (the probe's copy keeps the cache address in `x19`), and signing the
    /// return address. None of those writes `x0`, so the load reads the
    /// cache address the caller passed.
    ///
    /// The address may also be copied into another register first and the
    /// word loaded through either: Context's stripped copy begins
    /// `mov x8, x0; ldr x0, [x0]` and computes the name's address from `x8`.
    /// A copy of `x0` holds the cache address too, for as long as nothing
    /// writes it; a write to `x0` or to any copy before the load — another
    /// value moved in, a pointer signed in place — rules the function out,
    /// so the load always reads through the address the caller passed.
    package static func loadsTheCacheWordFirst(_ instructions: [ThunkInstruction]) -> Bool {
        var cacheAddressRegisters: Set<ThunkRegister> = [ThunkRegister(number: 0)]
        for (index, instruction) in instructions.enumerated() {
            guard index <= maximumFrameSetupCount else { return false }
            switch instruction.operation {
            case .loadFromMemory(_, let base, let displacement):
                return cacheAddressRegisters.contains(base) && displacement == 0
            case .moveRegister(let destination, let source)
                where cacheAddressRegisters.contains(source) && cacheAddressCopyDestinations.contains(destination):
                cacheAddressRegisters.insert(destination)
                continue
            case .storePairToMemory(_, _, let base, _, _), .storeToMemory(_, let base, _):
                guard base == .stackPointer else { return false }
            case .addImmediate(let destination, let source, _):
                guard source == .stackPointer, destination == .stackPointer || destination == framePointer else { return false }
            case .moveRegister(let destination, let source):
                guard (destination == framePointer && source == .stackPointer) || calleeSavedRegisters.contains(destination) else { return false }
            case .signOrAuthenticatePointer(let register):
                guard !cacheAddressRegisters.contains(register) else { return false }
            case .unmodelled where instruction.mnemonic == "pacibsp":
                // arm64e signs the return address before saving it; the
                // decoder models the register-operand forms only.
                continue
            default:
                return false
            }
            if writtenRegisters(of: instruction.operation).contains(where: cacheAddressRegisters.contains) { return false }
        }
        return false
    }

    // MARK: - The global actor function type shim

    /// The names the shim asks `dlsym` for: the runtime's entry point, and
    /// the one a back-deployed concurrency runtime exports. Both take the
    /// arguments the shim passes on.
    package static let globalActorFunctionTypeEntryPointNames: Set<String> = [
        "swift_getFunctionTypeMetadataGlobalActor",
        "swift_getFunctionTypeMetadataGlobalActorStandalone",
    ]

    /// How many leading instructions ``mayBeGlobalActorFunctionTypeShim(_:)``
    /// looks at: the inlined `dispatch_once` fast path is four, a frame set
    /// up and the six saves of the slow path eleven.
    package static let globalActorShimLeadingInstructionCount = 12

    /// The registers the shim passes on unchanged: the global actor entry
    /// point's six arguments.
    private static let shimArgumentRegisters = (0 ... 5).map { ThunkRegister(number: $0) }

    /// How many states the shim's paths are explored through before giving
    /// up; the shim has two paths of about twenty instructions.
    private static let maximumShimExplorationSteps = 512

    /// Whether the first instructions of a function could begin the shim —
    /// all a caller needs to decode to rule most functions out. Two
    /// beginnings pass, with nothing before them but a frame set up and
    /// writes of registers other than `x0`–`x5`:
    ///
    /// - a conditional branch: the inlined `dispatch_once` fast path
    ///   testing the token (`ldr x8, [token]; cmn x8, #1; b.ne`);
    /// - a call made after all six of `x0`–`x5` were copied into
    ///   callee-saved registers: the slow path keeping the arguments
    ///   across the once call.
    package static func mayBeGlobalActorFunctionTypeShim(_ leadingInstructions: [ThunkInstruction]) -> Bool {
        var savedArgumentRegisters: Set<ThunkRegister> = []
        for instruction in leadingInstructions.prefix(globalActorShimLeadingInstructionCount) {
            switch instruction.operation {
            case .conditionalBranchNotModelled, .branchIfZero, .branchIfNotZero:
                return true
            case .call:
                return savedArgumentRegisters.count == shimArgumentRegisters.count
            case .moveRegister(let destination, let source) where shimArgumentRegisters.contains(source):
                guard calleeSavedRegisters.contains(destination) else { return false }
                savedArgumentRegisters.insert(source)
            case .materializePageAddress, .addImmediate, .moveImmediate, .moveImmediateKeepingOtherBits, .moveRegister,
                 .moveLowSIMDWord, .loadFromMemory, .loadFromSlot, .loadPairFromMemory, .storeToMemory, .storePairToMemory,
                 .compareImmediate, .signOrAuthenticatePointer, .unmodelled:
                if writtenRegisters(of: instruction.operation).contains(where: shimArgumentRegisters.contains) { return false }
            default:
                return false
            }
        }
        return false
    }

    /// Whether `instructions` is the back-deployment shim
    /// `libswiftCompatibilityConcurrency.a` links into an app for
    /// `swift_getFunctionTypeMetadataGlobalActor`
    /// (`swift_getFunctionTypeMetadataGlobalActorBackDeploy`), which reaches
    /// the runtime's entry point through a slot `dlsym` fills once.
    ///
    /// Every link is checked, and any one that differs is some other
    /// function:
    ///
    /// 1. Every path through the function ends in `br xN`, `xN` loaded from
    ///    one constant slot `S`, with `x0`–`x5` as the function was entered
    ///    — the shim passes its six arguments on unchanged. A path that
    ///    returns, calls through a register or leaves through a `b` ends
    ///    elsewhere.
    /// 2. The function calls something, and every call is the once call:
    ///    `dispatch_once` with a block, made directly or by a function that
    ///    sets the token and the block and tail-calls it
    ///    (``isOnceCall(to:argumentValues:filling:environment:)``).
    /// 3. The block is a global block whose invoke function asks `dlsym`
    ///    only for the global actor entry point's names and stores each
    ///    answer, and nothing else, into `S`
    ///    (``fillsSlotFromDlsym(_:initializer:environment:)``).
    ///
    /// The fast path of an inlined `dispatch_once` (`cmn x8, #-1; b.ne`)
    /// is a conditional branch the walk takes both ways; the shim in the
    /// apps measured (Arc, Pasteboard Viewer) has one, a shim written as the
    /// slow path alone has none, and both pass.
    package static func isGlobalActorFunctionTypeShim(
        _ instructions: [ThunkInstruction],
        environment: any ThunkEvaluationEnvironment
    ) -> Bool {
        guard !instructions.isEmpty else { return false }
        var indicesByAddress: [UInt64: Int] = [:]
        for (index, instruction) in instructions.enumerated() where indicesByAddress[instruction.address] == nil {
            indicesByAddress[instruction.address] = index
        }
        var entryValues: [ThunkRegister: ShimValue] = [:]
        for register in shimArgumentRegisters {
            entryValues[register] = .entryArgument(register.number)
        }

        var pending: [ShimPathState] = [ShimPathState(index: 0, valuesByRegister: entryValues)]
        var visited: Set<ShimPathState> = []
        var jumpSlots: Set<UInt64> = []
        var onceCalls: [(target: UInt64, argumentValues: [ShimValue?])] = []
        var steps = 0
        while let state = pending.popLast() {
            guard visited.insert(state).inserted else { continue }
            steps += 1
            guard steps <= maximumShimExplorationSteps, state.index < instructions.count else { return false }
            var valuesByRegister = state.valuesByRegister
            let operation = instructions[state.index].operation
            var successors: [Int] = []
            switch operation {
            case .indirectBranch(let register):
                guard case .loadedFromSlot(let slot) = valuesByRegister[register],
                      shimArgumentRegisters.allSatisfy({ valuesByRegister[$0] == .entryArgument($0.number) })
                else { return false }
                jumpSlots.insert(slot)
                continue
            case .branch(let target):
                guard let targetIndex = indicesByAddress[target] else { return false }
                successors = [targetIndex]
            case .branchIfZero(_, let target), .branchIfNotZero(_, let target), .conditionalBranchNotModelled(let target):
                guard let targetIndex = indicesByAddress[target] else { return false }
                successors = [state.index + 1, targetIndex]
            case .call(let target):
                onceCalls.append((target, [valuesByRegister[ThunkRegister(number: 0)], valuesByRegister[ThunkRegister(number: 1)]]))
                apply(operation, to: &valuesByRegister)
                successors = [state.index + 1]
            case .returnFromFunction, .indirectCall, .trap:
                return false
            default:
                apply(operation, to: &valuesByRegister)
                successors = [state.index + 1]
            }
            for successor in successors {
                pending.append(ShimPathState(index: successor, valuesByRegister: valuesByRegister))
            }
        }
        guard jumpSlots.count == 1, let slot = jumpSlots.first, !onceCalls.isEmpty else { return false }
        return onceCalls.allSatisfy { isOnceCall(to: $0.target, argumentValues: $0.argumentValues, filling: slot, environment: environment) }
    }

    /// What the shim's walk knows a register holds.
    private enum ShimValue: Hashable {
        /// `x<number>` as the function was entered.
        case entryArgument(Int)
        /// A materialized address.
        case address(UInt64)
        /// The word at a constant address.
        case loadedFromSlot(UInt64)
        /// What `dlsym` answered for one of the global actor entry point's
        /// names.
        case globalActorEntryPoint
    }

    /// One point of the walk: an instruction and what the registers hold
    /// on the way into it.
    private struct ShimPathState: Hashable {
        let index: Int
        let valuesByRegister: [ThunkRegister: ShimValue]
    }

    /// What `operation` leaves in the registers, as far as the shim's walk
    /// follows: copies, materialized addresses and words loaded from a
    /// constant address. Anything else a register is written with is
    /// forgotten, and a call forgets what AAPCS64 lets it clobber.
    private static func apply(_ operation: ThunkOperation, to valuesByRegister: inout [ThunkRegister: ShimValue]) {
        switch operation {
        case .materializePageAddress(let destination, let pageBaseAddress):
            valuesByRegister[destination] = .address(pageBaseAddress)
        case .addImmediate(let destination, let source, let addend):
            if case .address(let base) = valuesByRegister[source] {
                valuesByRegister[destination] = .address(base &+ UInt64(bitPattern: addend))
            } else {
                valuesByRegister.removeValue(forKey: destination)
            }
        case .moveRegister(let destination, let source):
            valuesByRegister[destination] = valuesByRegister[source]
        case .loadFromMemory(let destination, let base, let displacement):
            if case .address(let address) = valuesByRegister[base] {
                valuesByRegister[destination] = .loadedFromSlot(address &+ UInt64(bitPattern: displacement))
            } else {
                valuesByRegister.removeValue(forKey: destination)
            }
        case .loadFromSlot(let destination, let slotAddress):
            valuesByRegister[destination] = .loadedFromSlot(slotAddress)
        default:
            for register in writtenRegisters(of: operation) {
                valuesByRegister.removeValue(forKey: register)
            }
        }
        valuesByRegister.removeValue(forKey: .zeroRegister)
    }

    /// The registers `operation` writes: what the walks above must forget.
    /// A call writes every register AAPCS64 lets it clobber, `x0`–`x17`
    /// and the link register.
    private static func writtenRegisters(of operation: ThunkOperation) -> [ThunkRegister] {
        switch operation {
        case .materializePageAddress(let destination, _), .addImmediate(let destination, _, _), .moveImmediate(let destination, _),
             .moveRegister(let destination, _), .moveImmediateKeepingOtherBits(let destination, _, _),
             .moveLowSIMDWord(let destination, _),
             .loadFromMemory(let destination, _, _), .loadFromSlot(let destination, _), .conditionalSelect(let destination, _, _, _):
            return [destination]
        case .loadPairFromMemory(let first, let second, let base, _, let adjustsBase):
            return [first, second] + (adjustsBase ? [base] : [])
        case .storePairToMemory(_, _, let base, _, let adjustsBase):
            return adjustsBase ? [base] : []
        case .loadSIMDRegistersFromMemory(let destinations, _, _, _):
            return destinations
        case .call, .indirectCall:
            return (0 ... 17).map { ThunkRegister(number: $0) } + [ThunkRegister(number: 30)]
        case .unmodelled(let writtenRegisters):
            return writtenRegisters
        case .storeToMemory, .storeSIMDRegistersToMemory, .branch, .indirectBranch, .branchIfZero, .branchIfNotZero,
             .compareImmediate, .returnFromFunction, .conditionalBranchNotModelled, .trap, .signOrAuthenticatePointer:
            return []
        }
    }

    /// Whether a call to `target` with `x0` and `x1` holding
    /// `argumentValues` runs the once block that fills `slot`: `dispatch_once`
    /// itself with the block in `x1`, or a function — no call, no branch —
    /// that sets `x1` to the block and tail-calls `dispatch_once`.
    private static func isOnceCall(to target: UInt64, argumentValues: [ShimValue?], filling slot: UInt64, environment: any ThunkEvaluationEnvironment) -> Bool {
        if isDispatchOnce(environment.importedFunctionName(calledAt: target)) {
            guard argumentValues.count == 2, case .address(let blockAddress)? = argumentValues[1] else { return false }
            return isOnceBlock(at: blockAddress, filling: slot, environment: environment)
        }
        guard let instructions = environment.instructions(ofFunctionAt: target) else { return false }
        var valuesByRegister: [ThunkRegister: ShimValue] = [:]
        for instruction in instructions {
            switch instruction.operation {
            case .branch(let tailCallTarget):
                guard isDispatchOnce(environment.importedFunctionName(calledAt: tailCallTarget)),
                      case .address(let blockAddress) = valuesByRegister[ThunkRegister(number: 1)]
                else { return false }
                return isOnceBlock(at: blockAddress, filling: slot, environment: environment)
            case .call, .indirectCall, .indirectBranch, .returnFromFunction, .trap,
                 .branchIfZero, .branchIfNotZero, .conditionalBranchNotModelled:
                return false
            default:
                apply(instruction.operation, to: &valuesByRegister)
            }
        }
        return false
    }

    /// Whether a bind name is `dispatch_once`'s — with or without the
    /// leading underscore. `dispatch_once_f` takes a function, not a block.
    private static func isDispatchOnce(_ name: String?) -> Bool {
        name == "_dispatch_once" || name == "dispatch_once"
    }

    /// The offset of a block literal's invoke pointer: after the `isa`, the
    /// flags and the reserved word.
    private static let blockInvokeOffset: UInt64 = 16

    /// Whether `blockAddress` is a global block literal — its `isa` slot
    /// bound to `_NSConcreteGlobalBlock` — whose invoke function fills
    /// `slot` from `dlsym`.
    private static func isOnceBlock(at blockAddress: UInt64, filling slot: UInt64, environment: any ThunkEvaluationEnvironment) -> Bool {
        guard let isaName = environment.slotSymbolName(at: blockAddress),
              isaName == "__NSConcreteGlobalBlock" || isaName == "_NSConcreteGlobalBlock",
              let invokeAddress = environment.pointer(at: blockAddress &+ blockInvokeOffset),
              let initializer = environment.instructions(ofFunctionAt: invokeAddress)
        else { return false }
        return fillsSlotFromDlsym(slot, initializer: initializer, environment: environment)
    }

    /// Whether the block's invoke function stores into `slot` what `dlsym`
    /// answers for the global actor entry point's names, and nothing else:
    /// every call it makes is `dlsym` with `x1` one of those names, every
    /// store into `slot` stores such an answer, and there is at least one.
    ///
    /// Every store is accounted for, so that nothing else can reach the
    /// slot and the answer reaches nothing else: a store through a base
    /// that is neither the stack pointer nor a known address may write the
    /// slot, and is refused; an answer stored anywhere but the slot — the
    /// stack included — is refused too. The library's invoke function
    /// writes the slot and its own frame, nothing more.
    ///
    /// Read in address order: the function is straight-line but for the
    /// `cbnz` that skips the second lookup, and every register the reading
    /// relies on is set before the branch or again after it.
    private static func fillsSlotFromDlsym(_ slot: UInt64, initializer: [ThunkInstruction], environment: any ThunkEvaluationEnvironment) -> Bool {
        var valuesByRegister: [ThunkRegister: ShimValue] = [:]
        var storeCount = 0
        /// Where a store writes: the stack, which never holds the slot — a
        /// global — a known address, or somewhere nobody knows.
        enum StoreBase {
            case stack
            case address(UInt64)
            case unknown
        }
        func storeBase(_ base: ThunkRegister, displacement: Int64) -> StoreBase {
            if base.isStackPointer { return .stack }
            guard case .address(let baseAddress) = valuesByRegister[base] else { return .unknown }
            return .address(baseAddress &+ UInt64(bitPattern: displacement))
        }
        for instruction in initializer {
            switch instruction.operation {
            case .call(let target):
                let name = environment.importedFunctionName(calledAt: target)
                guard name == "_dlsym" || name == "dlsym",
                      case .address(let nameAddress) = valuesByRegister[ThunkRegister(number: 1)],
                      let symbolName = environment.cString(at: nameAddress),
                      globalActorFunctionTypeEntryPointNames.contains(symbolName)
                else { return false }
                apply(instruction.operation, to: &valuesByRegister)
                valuesByRegister[ThunkRegister(number: 0)] = .globalActorEntryPoint
            case .storeToMemory(let source, let base, let displacement):
                let storesAnswer = valuesByRegister[source] == .globalActorEntryPoint
                switch storeBase(base, displacement: displacement) {
                case .address(slot):
                    guard storesAnswer else { return false }
                    storeCount += 1
                case .address, .stack:
                    guard !storesAnswer else { return false }
                case .unknown:
                    return false
                }
            case .storePairToMemory(let first, let second, let base, let displacement, _):
                guard valuesByRegister[first] != .globalActorEntryPoint, valuesByRegister[second] != .globalActorEntryPoint else { return false }
                switch storeBase(base, displacement: displacement) {
                case .address(let pairStart):
                    if slot == pairStart || slot == pairStart &+ 8 { return false }
                case .stack:
                    break
                case .unknown:
                    return false
                }
                apply(instruction.operation, to: &valuesByRegister)
            case .storeSIMDRegistersToMemory(let sources, let base, let displacement, let wordsPerRegister):
                switch storeBase(base, displacement: displacement) {
                case .address(let start):
                    let byteCount = UInt64(sources.count * wordsPerRegister * 8)
                    if slot >= start, slot &- start < byteCount { return false }
                case .stack:
                    break
                case .unknown:
                    return false
                }
            case .indirectCall, .indirectBranch, .branch, .trap:
                return false
            default:
                apply(instruction.operation, to: &valuesByRegister)
            }
        }
        return storeCount > 0
    }

    private static let framePointer = ThunkRegister(number: 29)
    private static let calleeSavedRegisters = Set((19 ... 28).map { ThunkRegister(number: $0) })

    /// The registers a copy of the cache address may go to before the
    /// load: any general-purpose register but the frame pointer and the
    /// link register, which a frame set up writes for its own ends.
    private static let cacheAddressCopyDestinations = Set((0 ... 28).map { ThunkRegister(number: $0) })
}

/// Recognizes the runtime helpers among the functions an environment cannot
/// name — the mangled-name helper's copies, the global actor function type
/// shim — and keeps recognition from re-entering itself.
///
/// Recognizing a function asks the environment what its one call reaches,
/// and an environment answers an unnamed address by recognizing the function
/// there — which may be the function being recognized. While a function is
/// being recognized, asking about it again answers `nil` (the environment's
/// `.unknown`), so a function calling itself is not taken for the helper and
/// the question ends.
///
/// A class so the environment can hold it in a constant and still record,
/// while it is itself being asked a nested question, which functions are
/// under way.
package final class RuntimeHelperRecognition {
    private var functionAddressesBeingRecognized: Set<UInt64> = []

    package init() {}

    /// What the function at `address` is when it is a recognized runtime
    /// helper; `nil` otherwise, and while it is already being recognized.
    package func callee(ofFunctionAt address: UInt64, in environment: any ThunkEvaluationEnvironment) -> ThunkCallee? {
        guard functionAddressesBeingRecognized.insert(address).inserted else { return nil }
        defer { functionAddressesBeingRecognized.remove(address) }
        guard let instructions = environment.instructions(ofFunctionAt: address) else { return nil }
        if RuntimeHelperShapes.isMangledNameInstantiationCopy(instructions, environment: environment) {
            return .mangledNameInstantiation
        }
        if RuntimeHelperShapes.isGlobalActorFunctionTypeShim(instructions, environment: environment) {
            return .functionTypeMetadata(.globalActor)
        }
        return nil
    }
}
