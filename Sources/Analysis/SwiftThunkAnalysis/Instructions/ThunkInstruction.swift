import Foundation

/// One ARM64 register, with the spellings of the same register at different
/// widths folded together: a general-purpose register, the stack pointer, or
/// a SIMD&FP register.
///
/// A thunk sets up the availability check's arguments as `w0`–`w3` and reads
/// the result back as `w0`, while the candidate addresses it selects between
/// live in `x8` / `x9`. Those are the same four registers seen at two widths,
/// so an analysis that kept `w0` and `x0` apart would lose the connection
/// between "the call returned into `w0`" and "the `cmp` reads `x0`".
public struct ThunkRegister: Sendable, Hashable, CustomStringConvertible {
    /// `0`–`30` for `x0`–`x30`; ``zeroRegister``'s `31` for `xzr` / `wzr`;
    /// ``stackPointer``'s `32`; `64`–`95` for the SIMD&FP registers
    /// (``simd(_:)``).
    public let number: Int

    public init(number: Int) {
        self.number = number
    }

    /// `xzr` / `wzr`, which reads as zero and discards what is written to it.
    public static let zeroRegister = ThunkRegister(number: 31)

    /// `sp` / `wsp`. Numbered past the general-purpose file because it is
    /// not one of them: encoding 31 means the zero register in most
    /// instructions and the stack pointer only in the few that take it as a
    /// base, and the two must never be confused — a load "from `xzr`" is
    /// meaningless while a load from `sp` is how a type-construction thunk
    /// reads back an argument buffer it just built.
    public static let stackPointer = ThunkRegister(number: 32)

    /// The first number of the SIMD&FP registers, past the general-purpose
    /// file and the stack pointer.
    private static let firstSIMDNumber = 64

    /// The number of SIMD&FP registers, `v0`–`v31`.
    private static let simdRegisterCount = 32

    /// `v<number>` — a SIMD&FP register, every width (`b`, `h`, `s`, `d`,
    /// `q`, `v`) folded onto one, numbered past the general-purpose file and
    /// the stack pointer.
    ///
    /// Folded because the widths name the same storage: an outlined thunk
    /// loads two generic arguments into `q0` and stores the low one back with
    /// `str d0`, and an analysis that kept `q0` and `d0` apart would not see
    /// the second instruction read what the first wrote.
    public static func simd(_ number: Int) -> ThunkRegister {
        ThunkRegister(number: firstSIMDNumber + number)
    }

    public var isZeroRegister: Bool { number == ThunkRegister.zeroRegister.number }

    public var isStackPointer: Bool { number == ThunkRegister.stackPointer.number }

    /// Whether this is one of the SIMD&FP registers ``simd(_:)`` names.
    public var isSIMD: Bool {
        number >= Self.firstSIMDNumber && number < Self.firstSIMDNumber + Self.simdRegisterCount
    }

    public var description: String {
        if isZeroRegister { return "zr" }
        if isStackPointer { return "sp" }
        if isSIMD { return "v\(number - Self.firstSIMDNumber)" }
        return "x\(number)"
    }
}

/// The condition an ARM64 conditional instruction tests.
///
/// Only the two a thunk actually uses are modelled. Everything else decodes as
/// ``unsupported`` rather than to a nearest neighbour: picking the wrong branch
/// of a version check would report a type that the target OS never produces,
/// and an honest "cannot read this shape" degrades to the placeholder instead.
public enum ThunkCondition: Sendable, Hashable {
    case equal
    case notEqual
    case unsupported
}

/// The ARM64 subset a Swift metadata accessor thunk is built from.
///
/// A deliberately small vocabulary rather than a general instruction model:
/// what the analysis needs is the flow of *known addresses* through registers
/// and the one branch that selects between candidates. Instructions outside
/// that vocabulary decode as ``unmodelled`` and are stepped over, which is
/// correct for the prologue (`pacibsp`, `stp`, `nop`) and is why the analysis
/// does not have to be taught every instruction a compiler might emit.
///
/// Keeping this independent of Capstone is the point of the file split: the
/// register tracker and the shape recognizer above it are testable from
/// synthesized instruction sequences, with no bytes and no disassembler, and a
/// second decoder (a different engine, or x86_64) would replace exactly one
/// file.
public enum ThunkOperation: Sendable, Hashable {
    /// `adrp <destination>, #<pageBaseAddress>` — the 4 KiB-aligned page base.
    /// Capstone resolves this against the instruction's own address, so the
    /// value is already absolute and the caller does not redo the PC-relative
    /// arithmetic (getting that wrong by using a *file offset* as the program
    /// counter is what produced fabricated addresses during the proposal's
    /// research).
    case materializePageAddress(destination: ThunkRegister, pageBaseAddress: UInt64)

    /// `add <destination>, <source>, #<addend>` — the second half of the
    /// `adrp` / `add` pair that materializes a full address.
    case addImmediate(destination: ThunkRegister, source: ThunkRegister, addend: Int64)

    /// `mov <destination>, #<value>`.
    case moveImmediate(destination: ThunkRegister, value: Int64)

    /// `mov <destination>, <source>`.
    case moveRegister(destination: ThunkRegister, source: ThunkRegister)

    /// `movk <destination>, #<value>, lsl #<shift>`: replaces the 16 bits
    /// at `shift` of a register and keeps the rest — how a function type's
    /// flags word is built (`mov w0, #2; movk w0, #0x6500, lsl #16`).
    /// `value` is the unshifted 16-bit immediate.
    case moveImmediateKeepingOtherBits(destination: ThunkRegister, value: Int64, shift: Int)

    /// `ldr <destination>, [<base>, #<displacement>]` — the value is in the
    /// binary, not in the instruction, so the tracker marks the destination
    /// unknown and leaves the read to a caller that has the Mach-O.
    case loadFromMemory(destination: ThunkRegister, base: ThunkRegister, displacement: Int64)

    /// `ldr <destination>, <label>` — a 64-bit load straight from a slot
    /// within a megabyte, what ld64 makes of an `adrp` / `ldr` pair whose slot
    /// lies that close. Capstone resolves the label against the instruction's
    /// own address, so `slotAddress` is absolute, like `adrp`'s page base.
    case loadFromSlot(destination: ThunkRegister, slotAddress: UInt64)

    /// `ldp <first>, <second>, [<base>, #<displacement>]` — two consecutive
    /// words. `adjustsBase` is the write-back form (`[sp], #32`,
    /// `[sp, #-32]!`), which also moves the base register: a stack model
    /// keyed on that register's old value has nothing valid left after it.
    case loadPairFromMemory(first: ThunkRegister, second: ThunkRegister, base: ThunkRegister, displacement: Int64, adjustsBase: Bool)

    /// `str <source>, [<base>, #<displacement>]`.
    case storeToMemory(source: ThunkRegister, base: ThunkRegister, displacement: Int64)

    /// `stp <first>, <second>, [<base>, #<displacement>]`; `adjustsBase` as
    /// for ``loadPairFromMemory(first:second:base:displacement:adjustsBase:)``.
    case storePairToMemory(first: ThunkRegister, second: ThunkRegister, base: ThunkRegister, displacement: Int64, adjustsBase: Bool)

    /// `ldr q0, [x0]`, `ldr d0, [sp, #8]`, `ldp q0, q1, [sp]` — SIMD&FP
    /// registers loaded from consecutive memory, each one (`d`) or two (`q`)
    /// 64-bit words wide: the `i`th register's `k`th word comes from
    /// `displacement + (i * wordsPerRegister + k) * 8`. Narrower widths and
    /// the write-back forms stay ``unmodelled(writtenRegisters:)``.
    case loadSIMDRegistersFromMemory(destinations: [ThunkRegister], base: ThunkRegister, displacement: Int64, wordsPerRegister: Int)

    /// `str q0, [sp]`, `str d0, [sp, #0x10]`, `stp q0, q1, [sp]` — the
    /// reverse of
    /// ``loadSIMDRegistersFromMemory(destinations:base:displacement:wordsPerRegister:)``.
    case storeSIMDRegistersToMemory(sources: [ThunkRegister], base: ThunkRegister, displacement: Int64, wordsPerRegister: Int)

    /// `fmov xN, dM` / `fmov dM, xN`: the low 64-bit word of a SIMD&FP
    /// register to or from a general-purpose register. Writing `dM` zeroes
    /// its high word. Exactly one of `destination` and `source` is a SIMD&FP
    /// register (``ThunkRegister/simd(_:)``) — how an outlined thunk returns
    /// a generic argument it carried on the stack in a `q` register
    /// (`ldr q0, [sp]; fmov x0, d0`). The other widths (`s`, `h`), the upper
    /// half (`v0.d[1]`), a register-to-register `fmov d0, d1` and the
    /// immediate form stay ``unmodelled(writtenRegisters:)``.
    case moveLowSIMDWord(destination: ThunkRegister, source: ThunkRegister)

    /// `bl #<target>`.
    case call(target: UInt64)

    /// `b #<target>`.
    case branch(target: UInt64)

    /// `br <register>` / `braa <register>, <modifier>` — an indirect jump.
    /// Control does not come back, so it ends a function the way a tail
    /// call does; where it goes is not tracked.
    case indirectBranch(register: ThunkRegister)

    /// `blr <register>` / `blraa <register>, <modifier>` — a call through a
    /// register. Control comes back, so it does not end a function; where it
    /// goes is whatever the register holds, which the evaluator tracks — a
    /// function pointer loaded from a GOT slot is what a compiler-merged
    /// accessor's `blr x3` calls.
    case indirectCall(register: ThunkRegister)

    /// `cbz <register>, #<target>`.
    case branchIfZero(register: ThunkRegister, target: UInt64)

    /// `cbnz <register>, #<target>`.
    case branchIfNotZero(register: ThunkRegister, target: UInt64)

    /// `cmp <register>, #<value>`.
    case compareImmediate(register: ThunkRegister, value: Int64)

    /// `csel <destination>, <whenConditionHolds>, <otherwise>, <condition>` —
    /// the destination takes `whenConditionHolds` when the condition is true.
    case conditionalSelect(
        destination: ThunkRegister,
        whenConditionHolds: ThunkRegister,
        otherwise: ThunkRegister,
        condition: ThunkCondition
    )

    /// `ret`.
    case returnFromFunction

    /// A conditional branch the analysis does not model — `b.<cond>`,
    /// `tbz` / `tbnz` — with the target it would jump to. Not stepped over:
    /// treating it as never taken would read one arm as if it were the
    /// whole function, so the evaluator abandons the run instead — unless
    /// falling through lands on a ``trap``, in which case the branch is the
    /// only way on and is taken (the arm64e epilogue's `tbz x16, #62` over
    /// a `brk` after `autibsp`). The decoder's function-boundary rule
    /// honours the target either way.
    case conditionalBranchNotModelled(target: UInt64)

    /// `pacia x16, x17` / `autda x16, x17` / `xpaci x16` and the rest of
    /// the pointer-authentication family that signs, authenticates or strips
    /// a pointer *in a register*: the value the analysis tracks is the same
    /// pointer before and after (a signed accessor pointer still names the
    /// accessor), so the register keeps what it held. Without this an
    /// arm64e thunk's `ldr x16, [got]; pacia x16, x17; mov x3, x16` lost
    /// the accessor at the `pacia`.
    case signOrAuthenticatePointer(register: ThunkRegister)

    /// `brk` — a trap. A run that reaches one has crashed; a conditional
    /// branch whose fall-through is one is always taken on any path that
    /// keeps running.
    case trap

    /// Anything else. Stepped over, but not ignored: the registers it
    /// writes (from the disassembler's register-access list, SIMD&FP
    /// registers included) are forgotten, so a value computed by an
    /// instruction the analysis cannot read is never mistaken for the one
    /// that was there before.
    case unmodelled(writtenRegisters: [ThunkRegister])
}

/// One decoded instruction: its address, its modelled operation, and the
/// mnemonic it decoded from.
///
/// The mnemonic is carried even for ``ThunkOperation/unmodelled`` operations
/// so a diagnostic can name what stopped the analysis, rather than reporting
/// only that something did.
public struct ThunkInstruction: Sendable, Hashable {
    public let address: UInt64
    public let operation: ThunkOperation
    public let mnemonic: String

    public init(address: UInt64, operation: ThunkOperation, mnemonic: String) {
        self.address = address
        self.operation = operation
        self.mnemonic = mnemonic
    }
}
