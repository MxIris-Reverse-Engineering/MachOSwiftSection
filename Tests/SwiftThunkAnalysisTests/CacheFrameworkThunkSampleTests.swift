import Foundation
import Testing
import MachOKit
import MachOFoundation
import Demangling
@testable import SwiftThunkAnalysis

/// The host dyld shared cache the runtime-built-thunk-types proposal
/// measured its cache samples in: macOS 27.2.1 (26B131). The offsets below
/// are offsets in that cache, so the samples run only on it.
enum CacheFrameworkSample {
    static let cacheUUID = UUID(uuidString: "C208F2EB-29B0-3D9E-BA56-45FD90E37B16")!

    /// The image named `imageName` in the host's cache, when the host's
    /// cache is the measured one.
    static func gatedImage(named imageName: String) -> MachOFile? {
        guard let cache = FullDyldCache.cachedHost?.mainCache, cache.header.uuid == cacheUUID else { return nil }
        return cache.machOFile(by: .name(imageName))
    }

    static let cacheIsAvailable = FullDyldCache.cachedHost?.mainCache.header.uuid == cacheUUID
}

/// Accessor thunks of system frameworks that live in the dyld shared cache
/// and reach into another of its images: what only a real cache has.
@Suite(.serialized, .enabled(if: CacheFrameworkSample.cacheIsAvailable, "needs the dyld shared cache of macOS 27.2.1 (26B131), UUID C208F2EB-29B0-3D9E-BA56-45FD90E37B16"))
struct CacheFrameworkThunkSampleTests {
    /// Both arms of the version-checked thunk at `offset` in `imageName`,
    /// printed, after checking the version it checks on macOS and that
    /// nothing was left unread.
    private func bothArms(ofThunkAt offset: Int, inImageNamed imageName: String, checkingMacOS version: (major: UInt32, minor: UInt32)) async throws -> [String] {
        let machOFile = try #require(CacheFrameworkSample.gatedImage(named: imageName), "the cache has no \(imageName)")
        let thunksByOffset = try ReachableAccessorThunks.thunksByOffset(in: machOFile)
        let ownerLayout = try #require(thunksByOffset[offset], "no associated-type witness leads to the thunk at \(offset)")
        let resolved = try AccessorThunkReader.read(thunkAtOffset: offset, in: machOFile, ownerLayout: ownerLayout)
        #expect(resolved.limitations.isEmpty, "\(resolved.limitations)")
        let check = try #require(resolved.availabilityCheck, "no version check read; limitations: \(resolved.limitations)")
        #expect((check.platform, check.major, check.minor, check.patch) == (1, version.major, version.minor, 0), "\(check)")
        #expect(resolved.underlyingTypes.map(\.condition) == [.availabilitySatisfied, .availabilityNotSatisfied])
        var printed: [String] = []
        for underlyingType in resolved.underlyingTypes {
            printed.append(await underlyingType.typeNode.print(using: DemangleOptions.default))
        }
        return printed
    }

    // MARK: - C1: an opaque type descriptor in another image

    /// GameControllerSettingsUI's `popover`: `if #available(macOS 15.1, *)`
    /// around SwiftUI's `popoverCore(isPresented:…)`, else `popover(isPresented:…)`
    /// — both arms through `swift_getOpaqueTypeMetadata2`, the descriptor
    /// loaded from a signed GOT slot that dyld bound to SwiftUI's address of
    /// it. The slot holds no name; SwiftUI exports the descriptor under one.
    @Test func gameControllerSettingsPopoverThunkReads() async throws {
        let arms = try await bothArms(ofThunkAt: 4_520_419_152, inImageNamed: "GameControllerSettingsUI", checkingMacOS: (15, 1))
        try #require(arms.count == 2, "\(arms)")
        #expect(arms[0].contains("SwiftUI.View.popoverCore<"), "\(arms[0])")
        #expect(arms[1].contains("SwiftUI.View.popover<"), "\(arms[1])")
        for arm in arms {
            #expect(!arm.contains("accessor function at"), "\(arm)")
        }
    }

    // MARK: - C2 / C3: constant metadata in another image

    /// `_RealityKit_SwiftUI`'s gesture-responder modifier: `if #available(macOS 26.0, *)`
    /// around SwiftUI's `rootEntityGestureResponder()`, else the view it was
    /// given. The satisfied arm asks `swift_getOpaqueTypeMetadata2` for the
    /// descriptor through a GOT slot bound to SwiftUI's address of it, which
    /// SwiftUI exports (`…rootEntityGestureResponder…QOMQ` in the SDK's
    /// `SwiftUI.tbd`); the interface expands it to
    /// `ModifiedContent<ViewAdaptor<ARView>, RootEntityGestureResponderModifier>`.
    /// The other arm hands back the thunk's first generic argument — moved
    /// from `d0` to `x0` by `fmov`.
    @Test func realityKitSwiftUIThunkReads() async throws {
        let arms = try await bothArms(ofThunkAt: 3_720_132_280, inImageNamed: "_RealityKit_SwiftUI", checkingMacOS: (26, 0))
        try #require(arms.count == 2, "\(arms)")
        #expect(arms[0].contains("opaque return type of (extension in SwiftUI):SwiftUI.View.rootEntityGestureResponder()"), "\(arms[0])")
        #expect(arms[1] == "A", "\(arms[1])")
    }

    /// AppleMediaServicesUIKitInternal's toolbar: `if #available(macOS 14.5, *)`.
    /// The satisfied arm loads constant metadata SwiftUI holds — the address
    /// a GOT slot of the cache holds, in another image — of
    /// `LimitedAvailabilityToolbarContent`, which the SDK declares
    /// non-generic (`@frozen internal struct LimitedAvailabilityToolbarContent`),
    /// so naming it by its record leaves no argument out. The other arm
    /// instantiates its type from a mangled name through a stripped copy of
    /// the runtime's helper.
    @Test func appleMediaServicesThunkReads() async throws {
        let arms = try await bothArms(ofThunkAt: 3_788_272_724, inImageNamed: "AppleMediaServicesUIKitInternal", checkingMacOS: (14, 5))
        try #require(arms.count == 2, "\(arms)")
        #expect(arms[0] == "SwiftUI.LimitedAvailabilityToolbarContent", "\(arms[0])")
        #expect(arms[1].contains("SwiftUI.TupleToolbarContent<()>"), "\(arms[1])")
        #expect(!arms[1].contains("accessor function at"), "\(arms[1])")
    }
}
