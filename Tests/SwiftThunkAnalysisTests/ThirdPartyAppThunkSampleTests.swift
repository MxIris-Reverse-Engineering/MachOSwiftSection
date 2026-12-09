import Foundation
import Testing
import MachOKit
import MachOFoundation
import Demangling
@testable import SwiftThunkAnalysis

/// A third-party app build the runtime-built-thunk-types proposal measured,
/// identified by the `LC_UUID` of the slice its offsets belong to.
struct ThirdPartyAppSample: Sendable {
    let path: String
    let sliceUUID: UUID

    /// The slice whose `LC_UUID` is the one the offsets were measured in;
    /// `nil` when the app is missing or is another build.
    func gatedSlice() -> MachOFile? {
        guard FileManager.default.fileExists(atPath: path),
              let file = try? MachOKit.loadFromFile(url: URL(fileURLWithPath: path))
        else { return nil }
        let slices: [MachOFile]
        switch file {
        case .machO(let machOFile):
            slices = [machOFile]
        case .fat(let fatFile):
            guard let fatSlices = try? fatFile.machOFiles() else { return nil }
            slices = fatSlices
        }
        return slices.first { slice in
            slice.loadCommands.info(of: LoadCommand.uuid)?.uuid == sliceUUID
        }
    }

    var isAvailable: Bool { gatedSlice() != nil }

    /// RuntimeViewer 3.0.0, the arm64 slice.
    static let runtimeViewer = ThirdPartyAppSample(
        path: "/Applications/RuntimeViewer.app/Contents/MacOS/RuntimeViewer",
        sliceUUID: UUID(uuidString: "0051396E-6233-330C-B5CC-8B0D41CA2F34")!
    )

    /// Rex 1.0.0, the arm64 slice.
    static let rex = ThirdPartyAppSample(
        path: "/Applications/Rex.app/Contents/MacOS/Rex",
        sliceUUID: UUID(uuidString: "BE01D3D2-B8D9-3D30-8713-368E33B25AEC")!
    )

    /// Paste 6.6.10 (29807024), the arm64 slice.
    static let paste = ThirdPartyAppSample(
        path: "/Applications/Paste.app/Contents/MacOS/Paste",
        sliceUUID: UUID(uuidString: "6690B019-12EC-3BED-987B-C8AE0862263C")!
    )

    /// Pasteboard Viewer 2.12.0 (35), the arm64 slice.
    static let pasteboardViewer = ThirdPartyAppSample(
        path: "/Applications/Pasteboard Viewer.app/Contents/MacOS/Pasteboard Viewer",
        sliceUUID: UUID(uuidString: "163344D3-7696-354E-B262-BC31F0E9F155")!
    )
}

/// Accessor thunks of shipped third-party apps, one or two per shape of the
/// runtime-built-thunk-types proposal that only real binaries have.
///
/// Gated on each app's slice `LC_UUID`: the offsets belong to that build
/// alone, and any other is skipped rather than read at the wrong addresses.
@Suite
struct ThirdPartyAppThunkSampleTests {
    /// The one type the thunk at `offset` reads as, printed with the default
    /// options (no sugar: `Swift.Array<…>`, `Swift.Optional<…>`); fails when
    /// the thunk reads as anything but one unconditional type.
    private func unconditionalType(ofThunkAt offset: Int, in sample: ThirdPartyAppSample) async throws -> String {
        let machOFile = try #require(sample.gatedSlice())
        let resolved = try AccessorThunkReader.read(thunkAtOffset: offset, in: machOFile)
        #expect(resolved.limitations.isEmpty, "\(resolved.limitations)")
        #expect(resolved.availabilityCheck == nil)
        let underlyingType = try #require(resolved.underlyingTypes.first, "no type read; limitations: \(resolved.limitations)")
        #expect(resolved.underlyingTypes.count == 1 && underlyingType.condition == .unconditional, "\(resolved.underlyingTypes.map(\.condition))")
        return await underlyingType.typeNode.print(using: DemangleOptions.default)
    }

    // MARK: - MANGLED

    /// RuntimeViewer's `_typeExtensionDefinitions`: the thunk calls a
    /// lazy-cache helper that calls the stripped AbstractV2 copy of the
    /// mangled-name helper — the cache word first, then
    /// `swift_getTypeByMangledNameInContextInMetadataState2` — and `Mutex`'s
    /// accessor with its result.
    @Test(.enabled(if: ThirdPartyAppSample.runtimeViewer.isAvailable, "needs RuntimeViewer 3.0.0 (arm64 LC_UUID 0051396E-6233-330C-B5CC-8B0D41CA2F34)"))
    func runtimeViewerMangledCopyReads() async throws {
        let text = try await unconditionalType(ofThunkAt: 14604200, in: .runtimeViewer)
        #expect(text == "OSToolbox.Mutex<OrderedCollections.OrderedDictionary<SwiftDeclaration.ExtensionName, Swift.Array<SwiftDeclaration.ExtensionDefinition>>>")
    }

    /// Rex's `executableConfiguration`: a `Mutex` of an optional
    /// `@MainActor @Sendable` closure, whose type the stripped copy
    /// instantiates from its mangled name.
    @Test(.enabled(if: ThirdPartyAppSample.rex.isAvailable, "needs Rex 1.0.0 (arm64 LC_UUID BE01D3D2-B8D9-3D30-8713-368E33B25AEC)"))
    func rexMangledCopyReads() async throws {
        let text = try await unconditionalType(ofThunkAt: 10943352, in: .rex)
        #expect(text == "Synchronization.Mutex<Swift.Optional<@Swift.MainActor @Sendable () -> Swift.Optional<RexMacOS.RexBinary.LaunchConfiguration>>>")
    }

    // MARK: - BINDMETA

    /// Paste's `mutex`: the thunk calls a lazy-cache helper that hands
    /// `Mutex`'s accessor the metadata of `()` — the GOT slot bound to the
    /// runtime's full metadata record `$sytN`, plus 8 to its address point.
    @Test(.enabled(if: ThirdPartyAppSample.paste.isAvailable, "needs Paste 6.6.10 (arm64 LC_UUID 6690B019-12EC-3BED-987B-C8AE0862263C)"))
    func pasteMutexOfVoidReads() async throws {
        let text = try await unconditionalType(ofThunkAt: 8067104, in: .paste)
        #expect(text == "Synchronization.Mutex<()>")
    }

    // MARK: - FUNC

    /// Pasteboard Viewer's `queueContinuation`: the thunk calls a lazy-cache
    /// helper with `Optional`'s accessor and a constructor that enters the
    /// same helper again with `AsyncStream.Continuation`'s, whose
    /// constructor builds the innermost type —
    /// `ldr x8, [GOT $sytN]; add x1, x8, #8; mov w0, #0x64000000;
    /// bl swift_getFunctionTypeMetadata0`: no parameters, `()` returned,
    /// escaping, `async` and `@Sendable`.
    @Test(.enabled(if: ThirdPartyAppSample.pasteboardViewer.isAvailable, "needs Pasteboard Viewer 2.12.0 (arm64 LC_UUID 163344D3-7696-354E-B262-BC31F0E9F155)"))
    func pasteboardViewerLazyCacheChainReads() async throws {
        let text = try await unconditionalType(ofThunkAt: 1420724, in: .pasteboardViewer)
        #expect(text == "Swift.Optional<Swift.AsyncStream<@Sendable () async -> ()>.Continuation>")
    }

    /// Paste's `onTermination`: `Optional` of the function type a
    /// lazy-cache constructor builds with
    /// `swift_getFunctionTypeMetadata0` from flags `0x44000000` —
    /// escaping and `@Sendable` — and `()`, the bound `$sytN` plus 8.
    @Test(.enabled(if: ThirdPartyAppSample.paste.isAvailable, "needs Paste 6.6.10 (arm64 LC_UUID 6690B019-12EC-3BED-987B-C8AE0862263C)"))
    func pasteFunctionTypeReads() async throws {
        let text = try await unconditionalType(ofThunkAt: 11025612, in: .paste)
        #expect(text == "Swift.Optional<@Sendable () -> ()>")
    }
}
