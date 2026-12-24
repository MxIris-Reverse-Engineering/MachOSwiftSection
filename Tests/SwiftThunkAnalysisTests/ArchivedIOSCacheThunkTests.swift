import Foundation
import Testing
import MachOKit
import MachOFoundation
import MachOSwiftSection
import Demangling
@_spi(Internals) import MachOAddressResolution
@_spi(Internals) import SwiftInspection
import SwiftDeclarationRendering
@testable import SwiftThunkAnalysis
import SwiftDump

/// Where the archived-device-cache-gated suite below finds its cache. A
/// separate type on purpose: a `@Suite(.enabled(if:))` condition that reads
/// a static of the suite it decorates is a circular macro reference.
enum ArchivedIOSCacheFixtures {
    /// iOS 26.3, arm64e: a device cache, whose cross-image calls go
    /// through stub islands rather than GOT-loading stubs.
    static let cachePath = "/Volumes/DyldSharedCaches/iOS/26.3/dyld_shared_cache_arm64e"
    static var hasCache: Bool { FileManager.default.fileExists(atPath: cachePath) }

    /// iOS 26.0, arm64e, archived with the `.symbols` file that keeps its
    /// images' local symbol names. The address the suite reads is this
    /// version's.
    static let cacheWithSymbolsPath = "/Volumes/DyldSharedCaches/iOS/26.0/dyld_shared_cache_arm64e"
    static var hasCacheWithSymbols: Bool { FileManager.default.fileExists(atPath: cacheWithSymbolsPath + ".symbols") }

    /// iOS 27.0, arm64e: a device cache of more than the 4 GB an `adrp`
    /// reaches either way, whose calls between images farther apart go
    /// through far jumps (`adr` / `mov` / `add` or `sub` / `br`).
    static let cacheWithFarJumpsPath = "/Volumes/DyldSharedCaches/iOS/27.0/dyld_shared_cache_arm64e"
    static var hasCacheWithFarJumps: Bool { FileManager.default.fileExists(atPath: cacheWithFarJumpsPath) }
}

@Suite(.enabled(if: ArchivedIOSCacheFixtures.hasCacheWithSymbols))
struct ArchivedIOSCacheRuntimeHelperNameTests {
    /// The compiler's per-image copies are local symbols, whose names a device
    /// cache keeps in its `.symbols` file.
    @Test func theImagesOwnRuntimeHelpersAreNamed() throws {
        let cache = try FullDyldCache(url: URL(fileURLWithPath: ArchivedIOSCacheFixtures.cacheWithSymbolsPath))
        let widgetKit = try #require(cache.machOFile(by: .path("/System/Library/Frameworks/WidgetKit.framework/WidgetKit")))
        let names = MachOThunkEnvironment.ownRuntimeSymbolNamesByAddress(in: widgetKit)
        #expect(names[0x1_91CF_87E0] == "___swift_instantiateConcreteTypeFromMangledName")
    }
}

/// SwiftUI and SwiftUICore as an iOS device cache ships them. Measured
/// 2026-09-13 before islands were recognized: 7 and 2 unread references,
/// no branch comment at all — every cross-image call was a `bl` to an
/// `adrp` / `add` / `br` trampoline between the images, which the
/// environment took for nothing it knew.
@Suite(.serialized, .enabled(if: ArchivedIOSCacheFixtures.hasCache))
struct ArchivedIOSCacheThunkTests {
    private func image(named name: String) throws -> MachOFile {
        let cache = try DyldCache(url: URL(fileURLWithPath: ArchivedIOSCacheFixtures.cachePath))
        return try #require(cache.machOFile(by: .name(name)), "the archived cache has no \(name)")
    }

    private func resolvedFieldTexts(ofTypeNamed typeName: String, in machOFile: MachOFile) throws -> [String: String] {
        var texts: [String: String] = [:]
        for wrapper in try machOFile.swift.typeContextDescriptors {
            let descriptor = wrapper.typeContextDescriptor
            guard let name = try? SymbolicDemangler.demangleContext(for: wrapper.asContextDescriptorWrapper, in: machOFile.context).print(using: .default),
                  name == typeName,
                  let fieldDescriptor = try? descriptor.fieldDescriptor(in: machOFile.context)
            else { continue }
            let ownerLayout = AccessorThunkOwnerLayout(genericContext: try descriptor.genericContext(in: machOFile.context))
            for record in try fieldDescriptor.records(in: machOFile.context) {
                guard let mangledTypeName = try? record.mangledTypeName(in: machOFile.context),
                      let typeNode = try? SymbolicDemangler.demangleType(for: mangledTypeName, in: machOFile.context),
                      typeNode.contains(Node.Kind.accessorFunctionReference)
                else { continue }
                texts[try record.fieldName(in: machOFile.context)] = typeNode.resolvingAccessorFunctionReferences(in: machOFile, ownerLayout: ownerLayout).print(using: .default)
            }
        }
        return texts
    }

    @Test func theNoncopyableFieldsResolveThroughStubIslands() throws {
        let swiftUI = try image(named: "SwiftUI")
        let schedulerFields = try resolvedFieldTexts(ofTypeNamed: "SwiftUI.BGTaskSchedulerWrapper", in: swiftUI)
        #expect(schedulerFields["observedTasks"] == "Synchronization.Mutex<Swift.Set<Swift.String>>")
        let lazyItemFields = try resolvedFieldTexts(ofTypeNamed: "SwiftUI.Drag.LazyItem", in: swiftUI)
        #expect(lazyItemFields["state"] == "Synchronization.Mutex<SwiftUI.Drag.LazyItem<A>.State>")

        // The iOS build spells the private nested types without a
        // discriminator (`…Definition.Storage`), the macOS build with one
        // (`…Definition.(Storage in _DD01…)`); only the type itself is pinned.
        let swiftUICore = try image(named: "SwiftUICore")
        let settingsFields = try resolvedFieldTexts(ofTypeNamed: "SwiftUI.PlatformAccessibilitySettingsDefinition", in: swiftUICore)
        #expect(settingsFields["cache"]?.hasPrefix("Synchronization.Mutex<SwiftUI.PlatformAccessibilitySettingsDefinition.") == true, "\(String(describing: settingsFields["cache"]))")
        #expect(settingsFields["cache"]?.contains("Storage") == true)
        let imageCacheFields = try resolvedFieldTexts(ofTypeNamed: "SwiftUI.NamedImage.Cache", in: swiftUICore)
        #expect(imageCacheFields["data"]?.hasPrefix("Synchronization.Mutex<SwiftUI.NamedImage.Cache.") == true, "\(String(describing: imageCacheFields["data"]))")
        #expect(imageCacheFields["data"]?.contains("Data") == true)
    }

    @Test func everyConditionalWitnessResolvesThroughStubIslands() async throws {
        let swiftUI = try image(named: "SwiftUI")
        var unread: [String] = []
        var conditionalWitnessCount = 0
        for associatedType in try swiftUI.swift.associatedTypes {
            for record in associatedType.records {
                guard let mangledName = try? record.substitutedTypeName(in: swiftUI.context),
                      let node = try? SymbolicDemangler.demangleType(for: mangledName, in: swiftUI.context),
                      node.contains(Node.Kind.opaqueType)
                else { continue }
                let resolution = node.resolveOpaqueTypeCollectingConditionalCandidates(in: swiftUI)
                let text = await resolution.node.print(using: DemangleOptions.default)
                if text.contains("accessor function at") { unread.append(text) }
                if resolution.conditionalCandidates.count >= 2 { conditionalWitnessCount += 1 }
            }
        }
        #expect(unread.isEmpty, "still unread:\n\(unread.joined(separator: "\n"))")
        #expect(conditionalWitnessCount > 0, "the iOS 26.3 SwiftUI is expected to carry availability-conditional witnesses")
    }
}

/// Welcome lies more than 4 GB from SwiftUI, SwiftUICore and libswiftCore, so
/// every call its availability-conditional thunk makes into another image goes
/// through a far jump.
@Suite(.enabled(if: ArchivedIOSCacheFixtures.hasCacheWithFarJumps))
struct ArchivedIOSCacheFarJumpThunkTests {
    private func image(at path: String) throws -> MachOFile {
        let cache = try DyldCache(url: URL(fileURLWithPath: ArchivedIOSCacheFixtures.cacheWithFarJumpsPath))
        return try #require(cache.machOFile(by: .path(path)), "the archived cache has no \(path)")
    }

    /// `task(priority:_:)` returns one modifier from iOS 26.4 on and another
    /// before it. While a far jump was taken for no trampoline, the accessors
    /// of both were functions nobody knew.
    @Test func bothBranchesOfAWitnessResolveThroughFarJumps() throws {
        let welcome = try image(at: "/System/Library/PrivateFrameworks/Welcome.framework/Welcome")
        let swiftUI = try image(at: "/System/Library/Frameworks/SwiftUI.framework/SwiftUI")
        let welcomeAddress = try #require(ImageAddressSpace(of: welcome).address(forHeaderOffset: 0))
        let swiftUIAddress = try #require(ImageAddressSpace(of: swiftUI).address(forHeaderOffset: 0))
        try #require(welcomeAddress > swiftUIAddress + (4 << 30), "an adrp reaches SwiftUI from Welcome: the thunk needs no far jump")

        // Welcome declares `SymbolAppearanceEffect` privately: the default options
        // print the discriminator of its source file with it.
        let printOptions = DemangleOptions.default.subtracting(.showPrivateDiscriminators)
        var witnessTexts: [String] = []
        var branchTexts: [String] = []
        var branchConditions: [PlatformAvailabilityCondition?] = []
        for associatedType in try welcome.swift.associatedTypes {
            for record in associatedType.records {
                guard let mangledName = try? record.substitutedTypeName(in: welcome.context),
                      let node = try? SymbolicDemangler.demangleType(for: mangledName, in: welcome.context),
                      node.contains(Node.Kind.opaqueType)
                else { continue }
                let resolution = node.resolveOpaqueTypeCollectingConditionalCandidates(in: welcome)
                guard resolution.hasMetAccessorThunk else { continue }
                witnessTexts.append(resolution.node.print(using: printOptions))
                branchTexts += resolution.conditionalCandidates.map { $0.substitutedNode.print(using: printOptions) }
                branchConditions += resolution.conditionalCandidates.map(\.availability)
            }
        }

        let content = "SwiftUI.ModifiedContent<SwiftUI._ViewModifier_Content<Welcome.SymbolAppearanceEffect<A>>, SwiftUI._IndefiniteSymbolEffectModifier>"
        #expect(witnessTexts == ["SwiftUI.ModifiedContent<\(content), SwiftUI._TaskModifier2>"])
        #expect(branchTexts == [
            "SwiftUI.ModifiedContent<\(content), SwiftUI._TaskModifier2>",
            "SwiftUI.ModifiedContent<\(content), SwiftUI._TaskModifier>",
        ])
        // Platform 2 is iOS.
        #expect(branchConditions == [
            PlatformAvailabilityCondition(platform: 2, major: 26, minor: 4, patch: 0, isSatisfiedBranch: true),
            PlatformAvailabilityCondition(platform: 2, major: 26, minor: 4, patch: 0, isSatisfiedBranch: false),
        ])
    }
}
