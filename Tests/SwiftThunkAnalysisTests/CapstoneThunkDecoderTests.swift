import Foundation
import Testing
@testable import SwiftThunkAnalysis

/// What the decoder makes of instructions outside the modelled vocabulary,
/// from real encodings (`clang -c` of the mnemonics in the comments).
///
/// Two things must hold for every future compiler: a conditional branch
/// the analysis cannot read keeps its target and is not stepped over, and
/// an instruction it cannot read still says which registers it wrote.
@Suite
struct CapstoneThunkDecoderTests {
    private func decoded(_ words: [UInt32], at startAddress: UInt64 = 0x1000) throws -> [ThunkOperation] {
        var data = Data()
        for word in words {
            withUnsafeBytes(of: word.littleEndian) { data.append(contentsOf: $0) }
        }
        return try CapstoneThunkDecoder.decode(machineCode: data, startAddress: startAddress).map(\.operation)
    }

    @Test func aConditionalBranchKeepsItsTarget() throws {
        let operations = try decoded([
            0x5400_0041, // b.ne #8
            0x3600_0040, // tbz w0, #0, #8
            0xB7FF_FFC1, // tbnz x1, #63, #-8
        ])
        #expect(operations == [
            .conditionalBranchNotModelled(target: 0x1008),
            .conditionalBranchNotModelled(target: 0x100C),
            .conditionalBranchNotModelled(target: 0x1000),
        ])
    }

    @Test("move aliases preserve registers and complete constants", arguments: [
        (UInt32(0xAA01_03E0), ThunkOperation.moveRegister(destination: .init(number: 0), source: .init(number: 1))), // mov x0, x1
        (UInt32(0x9100_03E0), .moveRegister(destination: .init(number: 0), source: .stackPointer)), // mov x0, sp
        (UInt32(0xD2A2_4680), .moveImmediate(destination: .init(number: 0), value: 0x1234_0000)), // mov x0, #0x12340000
        (UInt32(0x9280_0000), .moveImmediate(destination: .init(number: 0), value: -1)), // mov x0, #-1
    ])
    func moveAliasesPreserveTheirValues(encoding: UInt32, expectedOperation: ThunkOperation) throws {
        #expect(try decoded([encoding]) == [expectedOperation])
    }

    /// `movk` keeps its 16-bit immediate and the shift saying which bits it
    /// replaces apart, at both widths — how a function type's flags word is
    /// built (`mov w0, #2; movk w0, #0x6500, lsl #16`).
    @Test("movk keeps its immediate and its shift apart", arguments: [
        (UInt32(0x72AC_A000), ThunkOperation.moveImmediateKeepingOtherBits(destination: .init(number: 0), value: 0x6500, shift: 16)), // movk w0, #0x6500, lsl #16
        (UInt32(0xF2C2_4681), .moveImmediateKeepingOtherBits(destination: .init(number: 1), value: 0x1234, shift: 32)), // movk x1, #0x1234, lsl #32
        (UInt32(0xF297_DDE2), .moveImmediateKeepingOtherBits(destination: .init(number: 2), value: 0xBEEF, shift: 0)), // movk x2, #0xbeef
        (UInt32(0xF2F0_0003), .moveImmediateKeepingOtherBits(destination: .init(number: 3), value: 0x8000, shift: 48)), // movk x3, #0x8000, lsl #48
    ])
    func movkKeepsItsImmediateAndShiftApart(encoding: UInt32, expectedOperation: ThunkOperation) throws {
        #expect(try decoded([encoding]) == [expectedOperation])
    }

    @Test("immediate arithmetic preserves comparisons and shifts", arguments: [
        (UInt32(0xF100_001F), ThunkOperation.compareImmediate(register: .init(number: 0), value: 0)), // cmp x0, #0
        (UInt32(0xF140_041F), .compareImmediate(register: .init(number: 0), value: 4096)), // cmp x0, #1, lsl #12
        (UInt32(0x9144_0020), .addImmediate(destination: .init(number: 0), source: .init(number: 1), addend: 0x10_0000)), // add x0, x1, #0x100, lsl #12
        (UInt32(0xD140_0420), .addImmediate(destination: .init(number: 0), source: .init(number: 1), addend: -4096)), // sub x0, x1, #1, lsl #12
    ])
    func immediateArithmeticPreservesItsValues(encoding: UInt32, expectedOperation: ThunkOperation) throws {
        #expect(try decoded([encoding]) == [expectedOperation])
    }

    @Test("memory access offsets remain distinct from write-back", arguments: [
        (UInt32(0xF940_0000), ThunkOperation.loadFromMemory(destination: .init(number: 0), base: .init(number: 0), displacement: 0)), // ldr x0, [x0]
        (UInt32(0xA941_7BFD), .loadPairFromMemory(first: .init(number: 29), second: .init(number: 30), base: .stackPointer, displacement: 16, adjustsBase: false)), // ldp x29, x30, [sp, #16]
        (UInt32(0xA9BF_7BFD), .storePairToMemory(first: .init(number: 29), second: .init(number: 30), base: .stackPointer, displacement: -16, adjustsBase: true)), // stp x29, x30, [sp, #-16]!
        (UInt32(0xA8C1_7BFD), .loadPairFromMemory(first: .init(number: 29), second: .init(number: 30), base: .stackPointer, displacement: 0, adjustsBase: true)), // ldp x29, x30, [sp], #16
    ])
    func memoryAccessesPreserveTheirOffsets(encoding: UInt32, expectedOperation: ThunkOperation) throws {
        #expect(try decoded([encoding]) == [expectedOperation])
    }

    /// Signing, authenticating or stripping a pointer in a register leaves
    /// the register holding the same pointer for the analysis.
    @Test func pointerAuthenticationKeepsTheRegister() throws {
        let operations = try decoded([
            0xDAC1_0230, // pacia x16, x17
            0xDAC1_1A30, // autda x16, x17
            0xDAC1_43F0, // xpaci x16
            0xDAC1_23F0, // paciza x16
        ])
        #expect(operations == Array(repeating: .signOrAuthenticatePointer(register: ThunkRegister(number: 16)), count: 4))
    }

    /// ld64 rewrites an `adrp` / `ldr` pair whose slot lies within a megabyte
    /// into `nop` / `ldr x8, <slot>` (`LinkerOptimizationHintTests` in
    /// `CrossReferenceAnalysisTests`); the load still says which slot it
    /// read, as the pair did.
    @Test func aLiteralLoadNamesItsSlot() throws {
        let operations = try decoded([0x5800_0048]) // ldr x8, #8
        #expect(operations != [.unmodelled(writtenRegisters: [ThunkRegister(number: 8)])])
        #expect(operations == [.loadFromSlot(destination: ThunkRegister(number: 8), slotAddress: 0x1008)])
        // A 32-bit literal load is no pointer; it only forgets its register.
        #expect(try decoded([0x1800_0048]) == [.unmodelled(writtenRegisters: [ThunkRegister(number: 8)])]) // ldr w8, #8
    }

    @Test func aTrapIsATrap() throws {
        #expect(try decoded([0xD43E_8E20]) == [.trap]) // brk #0xf471
    }

    @Test func anUnmodelledInstructionNamesTheRegistersItWrites() throws {
        let operations = try decoded([
            0xF869_6900, // ldr x0, [x8, x9]
            0x8B09_0D00, // add x0, x8, x9, lsl #3
            0xAA09_0100, // orr x0, x8, x9 -- not a move alias
        ])
        #expect(operations == [
            .unmodelled(writtenRegisters: [ThunkRegister(number: 0)]),
            .unmodelled(writtenRegisters: [ThunkRegister(number: 0)]),
            .unmodelled(writtenRegisters: [ThunkRegister(number: 0)]),
        ])
    }

    @Test("single-register write-back accesses remain unmodelled", arguments: [
        (UInt32(0xF81F_0FE0), Set([ThunkRegister.stackPointer])), // str x0, [sp, #-16]!
        (UInt32(0xF841_07E0), Set([ThunkRegister.stackPointer, .init(number: 0)])), // ldr x0, [sp], #16
    ])
    func singleRegisterWriteBackRemainsUnmodelled(encoding: UInt32, expectedRegisters: Set<ThunkRegister>) throws {
        let operations = try decoded([encoding])
        guard case .unmodelled(let writtenRegisters) = try #require(operations.first) else {
            Issue.record("A write-back access must not be treated as an ordinary load or store")
            return
        }
        #expect(Set(writtenRegisters) == expectedRegisters)
    }

    // MARK: - SIMD&FP registers

    /// Every width of a SIMD&FP register is one register to the analysis,
    /// numbered past the general-purpose file and the stack pointer.
    @Test func simdRegistersAreNumberedPastTheGeneralPurposeFile() {
        #expect(ThunkRegister.simd(5).number == 69)
        #expect(ThunkRegister.simd(5).isSIMD)
        #expect(ThunkRegister.simd(5).description == "v5")
        #expect(!ThunkRegister(number: 5).isSIMD)
        #expect(!ThunkRegister.stackPointer.isSIMD)
        #expect(!ThunkRegister.zeroRegister.isSIMD)
    }

    /// A `q` register carries two words — how an outlined thunk moves a pair
    /// of generic arguments. Encodings from the macOS 27.2 ControlCenter
    /// arm64e slice where noted; the `ldur` from `clang -c -arch arm64`.
    @Test func loadOfAQRegisterReadsTwoWords() throws {
        let operations = try decoded([
            0x3DC0_0000, // ldr q0, [x0]  — ControlCenter 0x10000a484
            0x3DC0_03E0, // ldr q0, [sp]  — ControlCenter 0x10000d694
            0x3CDF_0000, // ldur q0, [x0, #-16]
        ])
        #expect(operations == [
            .loadSIMDRegistersFromMemory(destinations: [.simd(0)], base: ThunkRegister(number: 0), displacement: 0, wordsPerRegister: 2),
            .loadSIMDRegistersFromMemory(destinations: [.simd(0)], base: .stackPointer, displacement: 0, wordsPerRegister: 2),
            .loadSIMDRegistersFromMemory(destinations: [.simd(0)], base: ThunkRegister(number: 0), displacement: -16, wordsPerRegister: 2),
        ])
    }

    /// A `d` register carries one word; a `q` store, two.
    @Test func storeOfADRegisterWritesOneWord() throws {
        let operations = try decoded([
            0xFD00_0BE0, // str d0, [sp, #0x10]  — ControlCenter 0x10000d698
            0x3D80_03E0, // str q0, [sp]         — ControlCenter 0x10000a488
        ])
        #expect(operations == [
            .storeSIMDRegistersToMemory(sources: [.simd(0)], base: .stackPointer, displacement: 16, wordsPerRegister: 1),
            .storeSIMDRegistersToMemory(sources: [.simd(0)], base: .stackPointer, displacement: 0, wordsPerRegister: 2),
        ])
    }

    /// A pair of `q` registers is four consecutive words, a pair of `d`
    /// registers two. Encodings from `clang -c -arch arm64`.
    @Test func pairOfQRegistersDecodesFourWords() throws {
        let operations = try decoded([
            0xAD40_07E0, // ldp q0, q1, [sp]
            0xAD01_07E0, // stp q0, q1, [sp, #32]
            0x6D41_07E0, // ldp d0, d1, [sp, #16]
        ])
        #expect(operations == [
            .loadSIMDRegistersFromMemory(destinations: [.simd(0), .simd(1)], base: .stackPointer, displacement: 0, wordsPerRegister: 2),
            .storeSIMDRegistersToMemory(sources: [.simd(0), .simd(1)], base: .stackPointer, displacement: 32, wordsPerRegister: 2),
            .loadSIMDRegistersFromMemory(destinations: [.simd(0), .simd(1)], base: .stackPointer, displacement: 16, wordsPerRegister: 1),
        ])
    }

    /// A write-back SIMD access moves its base, which no stack model keyed on
    /// the base's old value survives; it stays unmodelled and names both the
    /// base and the SIMD registers it loaded. Encodings from
    /// `clang -c -arch arm64`.
    @Test("write-back SIMD accesses remain unmodelled", arguments: [
        (UInt32(0x3CDF_0FE0), Set([ThunkRegister.stackPointer, .simd(0)])), // ldr q0, [sp, #-16]!
        (UInt32(0x3CC1_07E0), Set([ThunkRegister.stackPointer, .simd(0)])), // ldr q0, [sp], #16
        (UInt32(0xACC1_07E0), Set([ThunkRegister.stackPointer, .simd(0), .simd(1)])), // ldp q0, q1, [sp], #32
    ])
    func writeBackSIMDLoadStaysUnmodelled(encoding: UInt32, expectedRegisters: Set<ThunkRegister>) throws {
        let operations = try decoded([encoding])
        guard case .unmodelled(let writtenRegisters) = try #require(operations.first) else {
            Issue.record("A write-back SIMD access must not be treated as an ordinary load")
            return
        }
        #expect(Set(writtenRegisters) == expectedRegisters)
    }

    /// `movi.2d v0, #0` (ControlCenter 0x10000d7bc) zeroes a register the
    /// analysis may be tracking words of; it must say so.
    @Test func moviReportsTheSIMDRegisterItWrites() throws {
        #expect(try decoded([0x6F00_E400]) == [.unmodelled(writtenRegisters: [.simd(0)])]) // movi.2d v0, #0
    }

    /// Only `d` and `q` loads and stores are modelled: an `s`-wide load, or
    /// a vector move, stays unmodelled and names the SIMD register it wrote.
    /// Encodings from `clang -c -arch arm64`.
    @Test("SIMD instructions outside the model only report their writes", arguments: [
        UInt32(0xBD40_0000), // ldr s0, [x0]
        UInt32(0x4EA1_1C20), // mov.16b v0, v1
    ])
    func simdInstructionOutsideTheModelReportsItsWrite(encoding: UInt32) throws {
        #expect(try decoded([encoding]) == [.unmodelled(writtenRegisters: [.simd(0)])])
    }

    /// `fmov` between a 64-bit general-purpose register and a `d` register
    /// moves the SIMD register's low word: how an outlined thunk returns the
    /// generic argument it carried on the stack in `q0`
    /// (`ldr q0, [sp]; fmov x0, d0` — Mist 0.40 `0x1000985e0` and macOS
    /// 27.2's TipsWidgetExtension `0x100001938` both encode it
    /// `0x9e660000`). The zero register is a source like any other.
    @Test func fmovBetweenAGeneralAndADRegisterMovesTheLowWord() throws {
        let operations = try decoded([
            0x9E66_0000, // fmov x0, d0
            0x9E66_0041, // fmov x1, d2
            0x9E67_0083, // fmov d3, x4
            0x9E67_03E0, // fmov d0, xzr
        ])
        #expect(operations == [
            .moveLowSIMDWord(destination: ThunkRegister(number: 0), source: .simd(0)),
            .moveLowSIMDWord(destination: ThunkRegister(number: 1), source: .simd(2)),
            .moveLowSIMDWord(destination: .simd(3), source: ThunkRegister(number: 4)),
            .moveLowSIMDWord(destination: .simd(0), source: .zeroRegister),
        ])
    }

    /// Every other `fmov` stays unmodelled and names the register it wrote:
    /// a 32-bit move, the upper half of a `q` register, a move between two
    /// SIMD&FP registers, and the immediate form. None of them carries a
    /// pointer the analysis could follow.
    @Test("fmov forms outside the model only report their writes", arguments: [
        (UInt32(0x1E26_0000), ThunkRegister(number: 0)), // fmov w0, s0
        (UInt32(0x1E27_0000), ThunkRegister.simd(0)), // fmov s0, w0
        (UInt32(0x9EAE_0000), ThunkRegister(number: 0)), // fmov x0, v0.d[1]
        (UInt32(0x9EAF_0000), ThunkRegister.simd(0)), // fmov v0.d[1], x0
        (UInt32(0x1E60_4020), ThunkRegister.simd(0)), // fmov d0, d1
        (UInt32(0x1E6E_1000), ThunkRegister.simd(0)), // fmov d0, #1.0
    ])
    func fmovOutsideTheModelReportsItsWrite(encoding: UInt32, writtenRegister: ThunkRegister) throws {
        #expect(try decoded([encoding]) == [.unmodelled(writtenRegisters: [writtenRegister])])
    }

    /// A `b.<cond>` over a `ret` extends the function past that `ret`, as a
    /// `cbz` does: the arm after it is still this function.
    @Test func aConditionalBranchExtendsTheFunctionBoundary() throws {
        var data = Data()
        for word: UInt32 in [
            0x5400_0061, // b.ne #12
            0xD65F_03C0, // ret
            0xD503_201F, // nop
            0xD65F_03C0, // ret
            0xD503_201F, // nop  — past the function
        ] {
            withUnsafeBytes(of: word.littleEndian) { data.append(contentsOf: $0) }
        }
        let instructions = try CapstoneThunkDecoder.decodeFunction(machineCode: data, startAddress: 0x2000)
        #expect(instructions.count == 4)
        #expect(instructions.last?.operation == .returnFromFunction)
    }

    /// A `b` back into the function never falls through, so it ends the
    /// function when no branch seen so far lands past it. Ducky's stripped
    /// version-1 mangled-name copy ends its slow path with `b` back to the
    /// epilogue; read on past it, the copy took in the next function — a
    /// lazy witness table accessor — and that function's call.
    @Test func aBackwardBranchEndsTheFunction() throws {
        let instructions = try CapstoneThunkDecoder.decodeFunction(
            machineCode: StrippedVersionOneCopyMachineCode.machineCode,
            startAddress: StrippedVersionOneCopyMachineCode.copyAddress,
            maximumInstructionCount: CapstoneThunkDecoder.constructionMaximumInstructionCount
        )
        #expect(instructions.count == StrippedVersionOneCopyMachineCode.copyWords.count)
        #expect(instructions.last?.operation == .branch(target: StrippedVersionOneCopyMachineCode.epilogueAddress))
        #expect(!instructions.contains { $0.operation == .call(target: StrippedVersionOneCopyMachineCode.witnessTableStub) })
    }

    /// A `b` back into the function does not end it while a branch already
    /// seen lands past it: the code after the `b` is still reached.
    @Test func aBackwardBranchKeepsTheFunctionOpenWhileABranchLandsPastIt() throws {
        var data = Data()
        for word: UInt32 in [
            0xB400_0080, // cbz x0, #16
            0xD503_201F, // nop
            0x17FF_FFFF, // b #-4
            0xD503_201F, // nop
            0xD65F_03C0, // ret
            0xD503_201F, // nop  — past the function
        ] {
            withUnsafeBytes(of: word.littleEndian) { data.append(contentsOf: $0) }
        }
        let instructions = try CapstoneThunkDecoder.decodeFunction(machineCode: data, startAddress: 0x2000)
        #expect(instructions.count == 5)
        #expect(instructions.last?.operation == .returnFromFunction)
    }
}
