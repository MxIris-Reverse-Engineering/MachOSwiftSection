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
    ///    over (``loadsTheCacheWordFirst(_:)``).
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
    package static func loadsTheCacheWordFirst(_ instructions: [ThunkInstruction]) -> Bool {
        for (index, instruction) in instructions.enumerated() {
            guard index <= maximumFrameSetupCount else { return false }
            switch instruction.operation {
            case .loadFromMemory(_, let base, let displacement):
                return base == ThunkRegister(number: 0) && displacement == 0
            case .storePairToMemory(_, _, let base, _, _), .storeToMemory(_, let base, _):
                guard base == .stackPointer else { return false }
            case .addImmediate(let destination, let source, _):
                guard source == .stackPointer, destination == .stackPointer || destination == framePointer else { return false }
            case .moveRegister(let destination, let source):
                guard (destination == framePointer && source == .stackPointer) || calleeSavedRegisters.contains(destination) else { return false }
            case .signOrAuthenticatePointer:
                continue
            case .unmodelled where instruction.mnemonic == "pacibsp":
                // arm64e signs the return address before saving it; the
                // decoder models the register-operand forms only.
                continue
            default:
                return false
            }
        }
        return false
    }

    /// Whether `instructions` is the back-deployment shim a compatibility
    /// library links into an app for `swift_getFunctionTypeMetadataGlobalActor`,
    /// which reaches the runtime's entry point through a slot `dlsym` fills
    /// once.
    package static func isGlobalActorFunctionTypeShim(
        _ instructions: [ThunkInstruction],
        environment: any ThunkEvaluationEnvironment
    ) -> Bool {
        false
    }

    private static let framePointer = ThunkRegister(number: 29)
    private static let calleeSavedRegisters = Set((19 ... 28).map { ThunkRegister(number: $0) })
}

/// Recognizes the runtime helper copies among the functions an environment
/// cannot name, and keeps recognition from re-entering itself.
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
    /// helper copy; `nil` otherwise, and while it is already being
    /// recognized.
    package func callee(ofFunctionAt address: UInt64, in environment: any ThunkEvaluationEnvironment) -> ThunkCallee? {
        guard functionAddressesBeingRecognized.insert(address).inserted else { return nil }
        defer { functionAddressesBeingRecognized.remove(address) }
        guard let instructions = environment.instructions(ofFunctionAt: address) else { return nil }
        if RuntimeHelperShapes.isMangledNameInstantiationCopy(instructions, environment: environment) {
            return .mangledNameInstantiation
        }
        return nil
    }
}
