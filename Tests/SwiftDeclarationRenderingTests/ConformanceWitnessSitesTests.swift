import Foundation
import Testing
import MachOKit
import MachOFoundation
@_spi(Internals) import SwiftDeclarationRendering
import SwiftSectionFixtureSupport

/// A witness's slot or record can hold any eight bytes. Reading the async
/// function pointer or coroutine record they point at turned the address
/// into an `Int` first, which traps for an address at or past 2^63 — what a
/// `__TEXT` segment placed that high makes of every witness (2026-12-04
/// codebase audit, finding 7). In a child process, where it used to trap.
@Suite
struct ConformanceWitnessSitesTests {
    @Test func aRecordAddressPastTheSignedRangeLeadsToNoFunction() async {
        await #expect(processExitsWith: .success) {
            exit(Self.entryCandidatesOfARecordPastTheSignedRange())
        }
    }

    private static func entryCandidatesOfARecordPastTheSignedRange() -> Int32 {
        do {
            // `FixtureAnchor` is ballast: a fixture dylib with no class has
            // no `__DATA` segment, which older MachOKit releases mis-walked.
            let library = try FixtureCompiler.shared.dynamicLibrary(
                named: "ConformanceWitnessSitesFixture",
                language: .swift,
                source: "public final class FixtureAnchor {}",
                arguments: ["-swift-version", "5", "-Onone", "-target", "arm64-apple-macosx15.0"]
            )
            let machOFile = try HostSlice.machOFile(at: library)
            for recordKind in [WitnessRecordKind.asyncFunctionPointer, .coroutineFunctionPointer, .unknown] {
                let candidates = ConformanceWitnessSites.entryCandidates(forWitnessAt: 0x8000_0000_0000_0010, recordKind: recordKind, in: machOFile)
                // `.unknown` asks about the address as code first; no record
                // is read past it.
                guard candidates.allSatisfy({ $0 == 0x8000_0000_0000_0010 }) else { return 2 }
            }
            return EXIT_SUCCESS
        } catch {
            return EXIT_FAILURE
        }
    }
}
