import Testing
@testable import SwiftThunkAnalysis

/// What a register pair access does to its base register in the tracker
/// `ObjCMethodThunkReferences` reads addresses with.
@Suite
struct ThunkRegisterTrackerTests {
    private let base = ThunkRegister(number: 8)
    private let first = ThunkRegister(number: 0)
    private let second = ThunkRegister(number: 1)

    /// `ldp x0, x1, [x8], #16` and `stp x0, x1, [x8, #-16]!` move `x8`, so
    /// the address it held is no longer known.
    @Test func aWriteBackPairForgetsItsBase() {
        var loading = ThunkRegisterTracker()
        loading.apply(.materializePageAddress(destination: base, pageBaseAddress: 0x4000))
        loading.apply(.loadPairFromMemory(first: first, second: second, base: base, displacement: 0, adjustsBase: true))
        #expect(loading.address(of: base) == nil)

        var storing = ThunkRegisterTracker()
        storing.apply(.materializePageAddress(destination: base, pageBaseAddress: 0x4000))
        storing.apply(.storePairToMemory(first: first, second: second, base: base, displacement: -16, adjustsBase: true))
        #expect(storing.address(of: base) == nil)
    }

    /// Without write-back the base keeps its address.
    @Test func aPairWithoutWriteBackKeepsItsBase() {
        var tracker = ThunkRegisterTracker()
        tracker.apply(.materializePageAddress(destination: base, pageBaseAddress: 0x4000))
        tracker.apply(.loadPairFromMemory(first: first, second: second, base: base, displacement: 16, adjustsBase: false))
        tracker.apply(.storePairToMemory(first: first, second: second, base: base, displacement: 16, adjustsBase: false))
        #expect(tracker.address(of: base) == 0x4000)
    }

    /// A SIMD load or store moves no general-purpose value: the base and the
    /// other registers keep what they held.
    @Test func aSIMDAccessLeavesTheGeneralPurposeRegistersAlone() {
        var tracker = ThunkRegisterTracker()
        tracker.apply(.materializePageAddress(destination: base, pageBaseAddress: 0x4000))
        tracker.apply(.moveImmediate(destination: first, value: 7))
        tracker.apply(.loadSIMDRegistersFromMemory(destinations: [.simd(0), .simd(1)], base: base, displacement: 0, wordsPerRegister: 2))
        tracker.apply(.storeSIMDRegistersToMemory(sources: [.simd(0)], base: base, displacement: 32, wordsPerRegister: 1))
        #expect(tracker.address(of: base) == 0x4000)
        #expect(tracker.immediate(of: first) == 7)
        #expect(tracker.value(of: .simd(0)) == nil)
    }

    /// `fmov xN, dM` moves a SIMD&FP word the tracker does not follow, so
    /// the general-purpose register it lands in no longer holds the
    /// address it held; `fmov dM, xN` leaves the source alone.
    @Test func fmovForgetsItsDestination() {
        var tracker = ThunkRegisterTracker()
        tracker.apply(.materializePageAddress(destination: base, pageBaseAddress: 0x4000))
        tracker.apply(.materializePageAddress(destination: first, pageBaseAddress: 0x5000))
        tracker.apply(.moveLowSIMDWord(destination: base, source: .simd(0)))
        tracker.apply(.moveLowSIMDWord(destination: .simd(1), source: first))
        #expect(tracker.value(of: base) == nil)
        #expect(tracker.address(of: first) == 0x5000)
    }

    /// The tracker does not merge `movk` into what a register held; it
    /// forgets the register instead of leaving the old value there.
    @Test func movkForgetsItsDestination() {
        var tracker = ThunkRegisterTracker()
        tracker.apply(.moveImmediate(destination: first, value: 2))
        tracker.apply(.moveImmediateKeepingOtherBits(destination: first, value: 0x6500, shift: 16))
        #expect(tracker.value(of: first) == nil)
    }
}
