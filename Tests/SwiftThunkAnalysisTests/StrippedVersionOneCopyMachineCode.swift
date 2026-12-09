import Foundation

/// Ducky 0.25.0's stripped version-1 copy of the mangled-name helper
/// (`__swift_instantiateConcreteTypeFromMangledName`, arm64 slice,
/// `0x1000030b0`) as its machine code, with the function the linker placed
/// right after it — a lazy witness table accessor — in the same window, as
/// the environment decodes a callee.
///
/// The copy keeps the cache address in `x19`, loads the cache word, and
/// returns it unless its sign bit says it still holds the name's relative
/// offset and negated length (`tbnz x0, #63`). The slow path sits after the
/// `ret`, calls `swift_getTypeByMangledNameInContextInMetadataState`, stores
/// the answer and ends with a `b` *back* to the epilogue it shares with the
/// fast path — the only way out of the function that is neither a `ret` nor
/// a tail call.
enum StrippedVersionOneCopyMachineCode {
    static let copyAddress: UInt64 = 0x1_0000_30B0

    /// Where the slow path's `bl` goes: the stub of
    /// `swift_getTypeByMangledNameInContextInMetadataState`.
    static let typeByMangledNameStub: UInt64 = 0x1_001E_9710

    /// Where the following function's `bl` goes: the stub of
    /// `swift_getWitnessTable`.
    static let witnessTableStub: UInt64 = 0x1_001E_971C

    /// The epilogue the slow path branches back to.
    static let epilogueAddress: UInt64 = 0x1_0000_30C8

    static let copyWords: [UInt32] = [
        0xA9BE_4FF4, // stp   x20, x19, [sp, #-0x20]!
        0xA901_7BFD, // stp   x29, x30, [sp, #0x10]
        0x9100_43FD, // add   x29, sp, #0x10
        0xAA00_03F3, // mov   x19, x0
        0xF940_0000, // ldr   x0, [x0]
        0xB7F8_0080, // tbnz  x0, #0x3f, 0x1000030d4
        0xA941_7BFD, // ldp   x29, x30, [sp, #0x10]
        0xA8C2_4FF4, // ldp   x20, x19, [sp], #0x20
        0xD65F_03C0, // ret
        0xCB80_83E2, // neg   x2, x0, asr #32
        0x8B20_C261, // add   x1, x19, w0, sxtw
        0x5280_1FE0, // mov   w0, #0xff
        0xD280_0003, // mov   x3, #0
        0xD280_0004, // mov   x4, #0
        0x9407_998A, // bl    swift_getTypeByMangledNameInContextInMetadataState
        0xF900_0260, // str   x0, [x19]
        0x17FF_FFF6, // b     0x1000030c8
    ]

    /// The lazy witness table accessor at `0x1000030f4`.
    static let followingFunctionWords: [UInt32] = [
        0xA9BF_7BFD, // stp   x29, x30, [sp, #-0x10]!
        0x9100_03FD, // mov   x29, sp
        0xD000_12C8, // adrp  x8, 0x10025d000
        0xF945_6500, // ldr   x0, [x8, #0xac8]
        0xB400_0060, // cbz   x0, 0x100003110
        0xA8C1_7BFD, // ldp   x29, x30, [sp], #0x10
        0xD65F_03C0, // ret
        0xB000_0FA0, // adrp  x0, 0x1001f8000
        0x912B_5000, // add   x0, x0, #0xad4
        0xD000_1201, // adrp  x1, 0x100245000
        0x9107_2021, // add   x1, x1, #0x1c8
        0x9407_997F, // bl    swift_getWitnessTable
        0xD000_12C8, // adrp  x8, 0x10025d000
        0x912B_2108, // add   x8, x8, #0xac8
        0xC89F_FD00, // stlr  x0, [x8]
        0xA8C1_7BFD, // ldp   x29, x30, [sp], #0x10
        0xD65F_03C0, // ret
    ]

    /// The copy and the function after it, little-endian, as they lie in
    /// `__TEXT`.
    static var machineCode: Data {
        var data = Data()
        for word in copyWords + followingFunctionWords {
            withUnsafeBytes(of: word.littleEndian) { data.append(contentsOf: $0) }
        }
        return data
    }
}
