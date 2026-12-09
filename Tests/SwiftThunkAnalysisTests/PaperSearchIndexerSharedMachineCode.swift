import Foundation

/// NotesUI's `+[ICPaperSearchIndexer shared]` (macOS 27.2.1, 26B131, the
/// host dyld shared cache at `0x1cd8ff05c`) as its machine code, with the
/// start of the function the linker placed right after it —
/// `ICPaperSearchIndexer.needsToUpdateIndex(with:)` at `0x1cd8ff0b8` — in
/// the same window, as `ObjCMethodThunkReferences` reads an IMP.
///
/// The IMP is the ObjC entry point of an `@objc @implementation` class's
/// `static func shared()` with the whole body inlined: it loads the lazy
/// global's once-token, and while the token says the global is set, tail
/// calls `objc_retainAutoreleaseReturnValue` on it. The slow path sits after
/// that tail call, runs `swift_once` with the global's one-time initializer
/// (`0x1cd8feed8`, which has no symbol) and ends with a `b` *back* to the
/// load — the IMP's last instruction.
///
/// The following function's `adrp x16, 0x1cd8ff000` prepares the address
/// of its async continuation (`0x1cd8ff160`); the page base it computes
/// happens to be the entry of `static ICPaperSearchIndexer.shared()`
/// (`$sSo20ICPaperSearchIndexerC7NotesUIE6sharedAByFZ`, page-aligned).
/// Read on past the `b` back, that page base passed for a reference to the
/// implementation and tied the IMP to `shared()` — the right member, by
/// coincidence (`Documentations/Internal/ReviewAdjudications.md`, A112).
enum PaperSearchIndexerSharedMachineCode {
    static let thunkAddress: UInt64 = 0x1_CD8F_F05C

    /// The lazy global's one-time initializer, whose address the slow path
    /// hands `swift_once` — a reference of the IMP's own code.
    static let onceInitializerAddress: UInt64 = 0x1_CD8F_EED8

    /// Where the following function's `adrp x16` lands: the entry of
    /// `static ICPaperSearchIndexer.shared()`.
    static let followingFunctionPageBase: UInt64 = 0x1_CD8F_F000

    /// The continuation the following function's `adrp` / `add` builds.
    static let followingFunctionContinuationAddress: UInt64 = 0x1_CD8F_F160

    /// The IMP's last instruction: the `b` back to the load.
    static let branchBackAddress: UInt64 = 0x1_CD8F_F0B4

    static let thunkWords: [UInt32] = [
        0xF010_72A8, // adrp    x8, 0x1ee756000
        0xF945_D908, // ldr     x8, [x8, #0xbb0]
        0xB100_051F, // cmn     x8, #1
        0x5400_00E1, // b.ne    0x1cd8ff084
        0xF010_72A8, // adrp    x8, 0x1ee756000
        0xF945_DD00, // ldr     x0, [x8, #0xbb8]
        0xCA1E_07D0, // eor     x16, x30, x30, lsl #1
        0xB6F0_0050, // tbz     x16, #0x3e, 0x1cd8ff080
        0xD438_8E20, // brk     #0xc471
        0x149F_DB20, // b       objc_retainAutoreleaseReturnValue
        0xD503_237F, // pacibsp
        0xA9BF_7BFD, // stp     x29, x30, [sp, #-0x10]!
        0x9100_03FD, // mov     x29, sp
        0xF010_72A0, // adrp    x0, 0x1ee756000
        0x912E_C000, // add     x0, x0, #0xbb0
        0xF0FF_FFF0, // adrp    x16, 0x1cd8fe000
        0x913B_6210, // add     x16, x16, #0xed8
        0xDAC1_23F0, // paciza  x16
        0xAA10_03E1, // mov     x1, x16
        0x949F_DE2E, // bl      swift_once
        0xA8C1_7BFD, // ldp     x29, x30, [sp], #0x10
        0xD503_23FF, // autibsp
        0x17FF_FFEE, // b       0x1cd8ff06c
    ]

    /// `needsToUpdateIndex(with:)` at `0x1cd8ff0b8`, up to the `adrp` /
    /// `add` that builds its continuation's address.
    static let followingFunctionWords: [UInt32] = [
        0xD503_237F, // pacibsp
        0xB244_03BD, // orr     x29, x29, #0x1000000000000000
        0xD100_83FF, // sub     sp, sp, #0x20
        0xA901_7BFD, // stp     x29, x30, [sp, #0x10]
        0x9100_23F0, // add     x16, sp, #8
        0xF2F8_6350, // movk    x16, #0xc31a, lsl #48
        0xAA16_03F1, // mov     x17, x22
        0xDAC1_0E11, // pacdb   x17, x16
        0xF900_07F1, // str     x17, [sp, #8]
        0x9100_43FD, // add     x29, sp, #0x10
        0xAA00_03F4, // mov     x20, x0
        0xD000_0408, // adrp    x8, 0x1cd981000
        0x9102_A108, // add     x8, x8, #0xa8
        0x2940_0109, // ldp     w9, w0, [x8]
        0x9340_7D29, // sxtw    x9, w9
        0x8B08_0121, // add     x1, x9, x8
        0xF900_03E1, // str     x1, [sp]
        0x94A0_02A9, // bl      swift_task_alloc
        0xAA16_03F1, // mov     x17, x22
        0xAA00_03F0, // mov     x16, x0
        0xF2F7_B450, // movk    x16, #0xbda2, lsl #48
        0xF900_0AC0, // str     x0, [x22, #0x10]
        0xDAC1_0A11, // pacda   x17, x16
        0xF900_0011, // str     x17, [x0]
        0x9100_2008, // add     x8, x0, #8
        0x9000_0010, // adrp    x16, 0x1cd8ff000
        0x9105_8210, // add     x16, x16, #0x160
    ]

    /// The IMP and the start of the function after it, little-endian, as
    /// they lie in `__TEXT`.
    static var machineCode: Data {
        var data = Data()
        for word in thunkWords + followingFunctionWords {
            withUnsafeBytes(of: word.littleEndian) { data.append(contentsOf: $0) }
        }
        return data
    }
}
