@_spi(Internals) import MachOCodeReferences
@_spi(Internals) import ObjCCodeReferences
import CrossReferenceAnalysis

/// One function's machine code, decoded instruction by instruction, with
/// what each instruction's operands address and what the cross-reference
/// scan recorded at it: ``CrossReferenceAnalyzer/disassembly(of:)``.
public struct FunctionDisassembly: Sendable {
    /// The function decoded.
    public let function: CodeFunction
    /// The path of the image holding the function.
    public let imagePath: String
    /// Every word of the function, in address order: an instruction, or a
    /// word printed as data (`.long`) — a word of a data-in-code range, or
    /// one Capstone cannot decode.
    public let instructions: [DisassembledInstruction]
    /// The functions the instructions name by location alone — a reference
    /// to a function, the function a stub or a pointer slot leads to — keyed
    /// by that location: the function holding it, by which
    /// ``annotatedText(swiftSymbols:style:context:)`` names it. A location in no function
    /// is left out.
    public let referencedFunctions: [CodeLocation: CodeFunction]
    /// The Swift types each ``CodeReferenceTarget/swiftType(descriptor:)``
    /// and ``CodeReferenceTarget/swiftTypeName(_:)`` target of the
    /// instructions names, as nominal manglings (``SwiftTypeIdentity/key``)
    /// in the order the name mentions them. A target whose types are not
    /// known is left out.
    public let referencedSwiftTypeKeys: [CodeReferenceTarget: [String]]
    /// The runs of the function's instructions whose exceptions land at a
    /// landing pad, in the order the call-site table of the function's
    /// language-specific data area (LSDA) lists them — by start, in every
    /// table a compiler writes. Empty for a function without
    /// one, and for one whose data area cannot be read; a run whose
    /// exceptions pass through the function untouched is left out.
    public let exceptionRanges: [ExceptionRange]

    public init(
        function: CodeFunction,
        imagePath: String,
        instructions: [DisassembledInstruction],
        referencedFunctions: [CodeLocation: CodeFunction] = [:],
        referencedSwiftTypeKeys: [CodeReferenceTarget: [String]] = [:],
        exceptionRanges: [ExceptionRange] = []
    ) {
        self.function = function
        self.imagePath = imagePath
        self.instructions = instructions
        self.referencedFunctions = referencedFunctions
        self.referencedSwiftTypeKeys = referencedSwiftTypeKeys
        self.exceptionRanges = exceptionRanges
    }
}

/// One instruction of a ``FunctionDisassembly``, or one word of it that is
/// no instruction.
public struct DisassembledInstruction: Sendable {
    /// The unslid address of the instruction.
    public let address: UInt64
    /// The instruction's 32-bit word.
    public let word: UInt32
    /// Capstone's mnemonic, or `.long` for a word printed as data — one
    /// of a data-in-code range, or one Capstone cannot decode.
    public let mnemonic: String
    /// Capstone's operand text, unchanged; for a `.long`, the word as eight
    /// hexadecimal digits (`0x00201220`).
    public let operandText: String
    /// The address the instruction's operands make — a branch's or a call's
    /// target, an address `adr` or `adrp` and its completing instruction
    /// build, the address a load reads or a store writes — and what lies
    /// there; `nil` for an instruction that makes none. An `adrp` makes
    /// none of its own: the instruction completing it carries the address.
    public let operandAddress: OperandAddress?
    /// What the cross-reference scan recorded at this instruction, in scan
    /// order: a message send, a selector, a class, a Swift type, an
    /// instance variable, a string — what a language layer knows that the
    /// address alone does not say.
    public let references: [CodeReference]

    public init(address: UInt64, word: UInt32, mnemonic: String, operandText: String, operandAddress: OperandAddress?, references: [CodeReference]) {
        self.address = address
        self.word = word
        self.mnemonic = mnemonic
        self.operandText = operandText
        self.operandAddress = operandAddress
        self.references = references
    }
}

/// An address an instruction's operands make, and what it is.
public struct OperandAddress: Sendable {
    /// How the instruction uses the address.
    public enum Role: Sendable, Hashable {
        /// The target of `b`, `b.cond`, `cbz`, `cbnz`, `tbz` or `tbnz`.
        case branchTarget
        /// The target of `bl`.
        case callTarget
        /// An address `adr`, or `adrp` and a completing `add`, builds.
        case materialized
        /// The address a load reads from, built by `adrp`: the slot or the
        /// variable read.
        case load
        /// The address a store writes to, built by `adrp`: the variable
        /// written.
        case store
        /// The address a literal `ldr` reads from.
        case literalLoad
    }

    /// The unslid address.
    public let address: UInt64
    public let role: Role
    /// What the address is, as ``CrossReferenceAnalyzer/symbolication(of:inImageAt:)``
    /// tells it: read in the instruction's own image first. Only when that
    /// image lies in a dyld shared cache, whose images share one address
    /// space, is an address it does not map looked for in the analyzer's
    /// other images; in a standalone file, or an image of the process
    /// outside the cache, it is `.unmapped`.
    public let symbolication: AddressSymbolication
    /// The function a branch, a call or a materialized address lands in,
    /// named the way ``CrossReferenceAnalyzer/functions(inImageAt:)`` names
    /// it; `nil` for any other role, and for an address in no function's
    /// body — a stub, a slot, a string, data. A stub's final target is in
    /// ``symbolication``.
    public let function: CodeFunction?

    public init(address: UInt64, role: Role, symbolication: AddressSymbolication, function: CodeFunction?) {
        self.address = address
        self.role = role
        self.symbolication = symbolication
        self.function = function
    }
}
