import Foundation
import MachOSwiftSection
import FoundationToolbox

/// Turns the words a thunk hands `swift_getFunctionTypeMetadata*` into a
/// ``ThunkTypeExpression/FunctionType``, and refuses any word it does not
/// understand in full.
///
/// One place for the whole "cannot read it, leave the placeholder" rule of
/// function types: a flags word, an extended flags word or a parameter
/// flags word with a bit whose meaning this does not model answers `nil`,
/// never a function type with that bit dropped — a real but wrong type
/// is worse than none. The words are read through the ABI layer's own
/// models (``FunctionTypeFlags``, ``FunctionTypeExtendedFlags``,
/// ``FunctionParameterTypeFlags``), which name every bit the runtime
/// defines (`swift/ABI/MetadataValues.h`).
///
/// Refused, besides an unknown bit:
/// - a differentiable function, and a `@noDerivative` parameter — the
///   differentiable entry point is not modelled;
/// - suppressed invertible protocols in the extended flags (`~Copyable`
///   function types) — not modelled either;
/// - flags that disagree with what was passed: a parameter count other
///   than the parameters', parameter flags present without the flag or
///   missing with it, a global actor, extended flags or a thrown error type
///   without the flag that announces it, or the flag without the value;
/// - a global actor together with another isolation, and typed throws on
///   a function that does not throw.
enum ThunkFunctionTypeDecoding {
    /// The bits of the extended flags word this models: typed throws, the
    /// three isolation bits, a `sending` result. The rest — the unassigned
    /// bits and the inverted protocols in the high half — answer `nil`.
    private static let modelledExtendedFlagBits: UInt32 = 0x1F

    /// The three bits of the extended flags word that hold the isolation
    /// kind.
    private static let isolationKindBits: UInt32 = 0xE

    /// The bits of a parameter flags word the runtime defines: ownership,
    /// variadic, autoclosure, `@noDerivative`, isolated, sending.
    private static let definedParameterFlagBits: UInt32 = 0xFFF

    /// What the flags word says about where the parameters are: how many
    /// there are, and whether a parameter flags array comes with them —
    /// what a caller needs before it can gather the words
    /// ``functionType(flags:extendedFlags:parameterFlags:parameters:result:globalActor:thrownError:)``
    /// takes.
    static func announcedParameters(flags flagsWord: UInt32) -> (count: Int, hasParameterFlags: Bool) {
        let flags = FunctionTypeFlags<UInt32>(rawValue: flagsWord)
        return (Int(flags.numberOfParameters), flags.hasParameterFlags)
    }

    /// The function type the words describe, or `nil` when any of them
    /// carries something this does not model or they disagree.
    ///
    /// - Parameters:
    ///   - flags: the function type flags word (`w0`).
    ///   - extendedFlags: the extended flags word, for the extended entry
    ///     point; `nil` for the others.
    ///   - parameterFlags: one word per parameter, when the call passed an
    ///     array; `nil` when it passed none.
    ///   - parameters: the parameter types, in order.
    ///   - result: the result type.
    ///   - globalActor: the global actor type, when the call passed one.
    ///   - thrownError: the thrown error type, when the call passed one.
    static func functionType(
        flags flagsWord: UInt32,
        extendedFlags extendedFlagsWord: UInt32? = nil,
        parameterFlags parameterFlagsWords: [UInt32]? = nil,
        parameters: [ThunkTypeExpression],
        result: ThunkTypeExpression,
        globalActor: ThunkTypeExpression? = nil,
        thrownError: ThunkTypeExpression? = nil
    ) -> ThunkTypeExpression.FunctionType? {
        let flags = FunctionTypeFlags<UInt32>(rawValue: flagsWord)
        guard let convention = flags.convention,
              !flags.isDifferentiable,
              Int(flags.numberOfParameters) == parameters.count,
              flags.hasGlobalActor == (globalActor != nil)
        else { return nil }

        let representation: ThunkTypeExpression.FunctionType.Representation
        switch convention {
        case .swift: representation = .swift(isEscaping: flags.isEscaping)
        case .block: representation = .block
        case .thin: representation = .thin
        case .cFunctionPointer: representation = .cFunctionPointer
        }

        // The extended flags, defaulting to none when the word is absent
        // or the flags word does not announce it.
        var extendedFlags = FunctionTypeExtendedFlags(rawValue: 0)
        if flags.hasExtendedFlags {
            guard let extendedFlagsWord, extendedFlagsWord & ~modelledExtendedFlagBits == 0 else { return nil }
            extendedFlags = FunctionTypeExtendedFlags(rawValue: extendedFlagsWord)
        } else {
            guard extendedFlagsWord == nil || extendedFlagsWord == 0 else { return nil }
        }

        // The three isolation bits hold one kind; any kind but none and the
        // two named ones is one this does not know.
        guard extendedFlags.rawValue & isolationKindBits == 0 || extendedFlags.isIsolatedAny || extendedFlags.isNonIsolatedNonsending else { return nil }
        let isolation: ThunkTypeExpression.FunctionType.Isolation
        switch (globalActor, extendedFlags.isIsolatedAny, extendedFlags.isNonIsolatedNonsending) {
        case (let globalActor?, false, false): isolation = .globalActor(globalActor)
        case (nil, true, false): isolation = .isolatedAny
        case (nil, false, true): isolation = .nonisolatedNonsending
        case (nil, false, false): isolation = .nonisolated
        default: return nil
        }

        let throwing: ThunkTypeExpression.FunctionType.Throwing
        switch (flags.isThrowing, extendedFlags.isTypedThrows, thrownError) {
        case (false, false, nil): throwing = .nonthrowing
        case (true, false, nil): throwing = .untyped
        case (true, true, let thrownError?): throwing = .typed(thrownError)
        default: return nil
        }

        var functionParameters: [ThunkTypeExpression.FunctionType.Parameter] = []
        if flags.hasParameterFlags {
            guard let parameterFlagsWords, parameterFlagsWords.count == parameters.count else { return nil }
            for (type, word) in zip(parameters, parameterFlagsWords) {
                guard let parameter = parameter(of: type, flags: word) else { return nil }
                functionParameters.append(parameter)
            }
        } else {
            guard parameterFlagsWords == nil else { return nil }
            functionParameters = parameters.map { ThunkTypeExpression.FunctionType.Parameter(type: $0) }
        }

        return ThunkTypeExpression.FunctionType(
            parameters: functionParameters,
            result: result,
            representation: representation,
            isSendable: flags.isSendable,
            isAsync: flags.isAsync,
            throwing: throwing,
            isolation: isolation,
            hasSendingResult: extendedFlags.hasSendingResult
        )
    }

    /// One parameter as its flags word describes it, or `nil` for a word
    /// with an undefined bit, an ownership the runtime does not define, or
    /// `@noDerivative`.
    private static func parameter(of type: ThunkTypeExpression, flags word: UInt32) -> ThunkTypeExpression.FunctionType.Parameter? {
        guard word & ~definedParameterFlagBits == 0 else { return nil }
        let flags = FunctionParameterTypeFlags(rawValue: word)
        guard let ownership = flags.ownership, !flags.isNoDerivative else { return nil }
        return ThunkTypeExpression.FunctionType.Parameter(
            type: type,
            ownership: ownership,
            isVariadic: flags.isVariadic,
            isAutoclosure: flags.isAutoClosure,
            isIsolated: flags.isIsolated,
            isSending: flags.isSending
        )
    }
}

/// Turns the words a thunk hands `swift_getTupleTypeMetadata*` — the flags
/// word of the general entry point, the labels string — into what a
/// ``ThunkTypeExpression/tuple(_:)`` needs, and refuses any it does not
/// understand in full, as ``ThunkFunctionTypeDecoding`` does for function
/// types.
enum ThunkTupleTypeDecoding {
    /// `swift::TargetTupleTypeFlags<size_t>` (`swift/ABI/MetadataValues.h`):
    /// the element count in the low 16 bits, and whether the labels string
    /// is built at run time. Every other bit is undefined.
    struct Flags: RawRepresentable, Hashable, Sendable {
        let rawValue: UInt64

        init(rawValue: UInt64) {
            self.rawValue = rawValue
        }

        @BitField(bits: 0..<16)
        var numberOfElements: UInt64

        @BitField(bits: 16)
        var hasNonConstantLabels: Bool

        /// The bits the runtime defines.
        static let definedBits: UInt64 = 0x1_FFFF
    }

    /// How many elements the general entry point's flags word announces;
    /// `nil` for a word with a bit the runtime does not define, for labels
    /// built at run time — a string no constant holds, for a tuple whose
    /// labels come from a parameter pack — and for fewer than two
    /// elements, which the compiler builds without the runtime (`()` is
    /// `$sytN`, a one-element tuple is its element).
    static func elementCount(flags flagsWord: UInt64) -> Int? {
        let flags = Flags(rawValue: flagsWord)
        guard flagsWord & ~Flags.definedBits == 0, !flags.hasNonConstantLabels, flags.numberOfElements >= 2 else { return nil }
        return Int(flags.numberOfElements)
    }

    /// The labels the runtime's labels string spells for `elementCount`
    /// elements, one per element, `nil` for an element without one; `nil`
    /// — no labels anybody can vouch for — unless the string is exactly
    /// `elementCount` labels each followed by a space (IRGen's
    /// `getTupleLabelsString`), and each label is a plain identifier. A raw
    /// identifier (SE-0451) keeps its backticks in the string and spells
    /// a space inside it as U+00A0; that escaping is not modelled.
    static func labels(fromLabelsString labelsString: String, elementCount: Int) -> [String?]? {
        // "first  " → ["first", "", ""]: the last component is what follows
        // the last label's space, and must be empty.
        let components = labelsString.split(separator: " ", omittingEmptySubsequences: false)
        guard components.count == elementCount + 1, components.last?.isEmpty == true else { return nil }
        var labels: [String?] = []
        for component in components.dropLast() {
            if component.isEmpty {
                labels.append(nil)
                continue
            }
            guard isPlainIdentifier(component) else { return nil }
            labels.append(String(component))
        }
        return labels
    }

    /// Letters, digits and underscores, not starting with a digit.
    private static func isPlainIdentifier(_ label: Substring) -> Bool {
        guard let first = label.first, !first.isNumber else { return false }
        return label.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
    }
}
