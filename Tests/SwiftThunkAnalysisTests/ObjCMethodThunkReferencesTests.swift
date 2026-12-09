import Foundation
import Testing
import MachOKit
import MachOFoundation
import SwiftObjCInterop
@testable import SwiftThunkAnalysis

/// What an anonymous ObjC method thunk references — the second tier of the
/// ObjC member ties — read only out of the thunk's own code.
@Suite
struct ObjCMethodThunkReferencesTests {
    /// The IMP ends at its `b` back to the retry: the following function's
    /// `adrp` page base — the entry of the very member the IMP inlined — is
    /// not the IMP's reference, and neither is the continuation that
    /// function builds. Read on past the `b`, both were, and the page base
    /// tied the IMP to `shared()` by coincidence (ReviewAdjudications A112).
    @Test func referencesEndAtTheBranchBackIntoTheThunk() throws {
        let instructions = try CapstoneThunkDecoder.decodeFunction(
            machineCode: PaperSearchIndexerSharedMachineCode.machineCode,
            startAddress: PaperSearchIndexerSharedMachineCode.thunkAddress
        )
        #expect(instructions.last?.address == PaperSearchIndexerSharedMachineCode.branchBackAddress)

        let addresses = ObjCMethodThunkReferences.referencedAddresses(
            machineCode: PaperSearchIndexerSharedMachineCode.machineCode,
            startAddress: PaperSearchIndexerSharedMachineCode.thunkAddress
        )
        #expect(addresses.contains(PaperSearchIndexerSharedMachineCode.onceInitializerAddress))
        #expect(!addresses.contains(PaperSearchIndexerSharedMachineCode.followingFunctionPageBase))
        #expect(!addresses.contains(PaperSearchIndexerSharedMachineCode.followingFunctionContinuationAddress))
    }

    /// An IMP that is nothing but `b X`, `X` a little ahead: the decoder
    /// reads the `b` as a jump inside the function and decodes on through
    /// the function in between, whose `bl` is no reference of the IMP's.
    /// The IMP references `X` alone.
    @Test func aLeadingBranchAheadReferencesItsTargetAlone() throws {
        var machineCode = Data()
        for word: UInt32 in [
            0x1400_0003, // b #12
            0x9400_0040, // bl #0x100 — the function in between
            0xD503_201F, // nop
            0xD65F_03C0, // ret — the target
        ] {
            withUnsafeBytes(of: word.littleEndian) { machineCode.append(contentsOf: $0) }
        }
        let startAddress: UInt64 = 0x4000
        let addresses = ObjCMethodThunkReferences.referencedAddresses(machineCode: machineCode, startAddress: startAddress)
        #expect(addresses == [startAddress + 12])
    }
}

/// ObjC member ties of system frameworks in the dyld shared cache the
/// runtime-built-thunk-types proposal measured in.
@Suite(.enabled(if: CacheFrameworkSample.cacheIsAvailable, "needs the dyld shared cache of macOS 27.2.1 (26B131), UUID C208F2EB-29B0-3D9E-BA56-45FD90E37B16"))
struct CacheFrameworkObjCMemberSampleTests {
    /// `+[ICPaperSearchIndexer shared]` is the ObjC entry point of the
    /// `@objc @implementation` class's `static func shared()`, so the member
    /// is `@objc`. Nothing ties it: the IMP inlines `shared()` whole, and
    /// the only thing it shares with `shared()`'s own code is the lazy
    /// global's one-time initializer, a function with no symbol — no
    /// `To` thunk symbol, no reference to the implementation, and the
    /// name-only tier is for overrides alone (ReviewAdjudications A112).
    @Test func notesUIPaperSearchIndexerSharedIsObjC() throws {
        let machOFile = try #require(CacheFrameworkSample.gatedImage(named: "NotesUI"), "the cache has no NotesUI")
        let table = try #require(ObjCMembers.table(forObjCClassNamed: "ICPaperSearchIndexer", in: machOFile))
        #expect(table.hierarchy.methods.contains { $0.selector == "shared" && $0.isClassMethod })
        withKnownIssue("the IMP inlines static shared() whole; the one thing both share is an unnamed one-time initializer, which no tie evidence recognizes") {
            #expect(table.membersByImplementationSymbolName.contains { $0.value.selector == "shared" && $0.value.isClassMethod })
        }
    }
}
