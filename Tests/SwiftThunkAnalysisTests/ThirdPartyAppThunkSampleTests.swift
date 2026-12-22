import Foundation
import Testing
import MachOKit
import MachOFoundation
import Demangling
@_spi(Internals) import MachOAddressResolution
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

    /// Arc 1.166.0 (87668), the arm64 slice.
    static let arc = ThirdPartyAppSample(
        path: "/Applications/Arc.app/Contents/MacOS/Arc",
        sliceUUID: UUID(uuidString: "35C867FC-F1A9-3B29-BB45-5A8376E262F7")!
    )

    /// Context 1.0.10 (110), the arm64 slice.
    static let context = ThirdPartyAppSample(
        path: "/Applications/Context.app/Contents/MacOS/Context",
        sliceUUID: UUID(uuidString: "C8FBD7FB-8B5D-3E04-8480-A5238020B96C")!
    )

    /// Ducky 0.25.0 (143), the arm64 slice.
    static let ducky = ThirdPartyAppSample(
        path: "/Applications/Ducky.app/Contents/MacOS/Ducky",
        sliceUUID: UUID(uuidString: "D659AA5A-ABCB-3312-A3D7-B373A241841E")!
    )

    /// Eudic 25.12.0 (1182), the arm64 slice.
    static let eudic = ThirdPartyAppSample(
        path: "/Applications/Eudic.app/Contents/MacOS/Eudic",
        sliceUUID: UUID(uuidString: "4982E5F0-483F-3794-B4EA-FF5E7B83C25E")!
    )

    /// Mist 0.40 (0.40), the arm64 slice.
    static let mist = ThirdPartyAppSample(
        path: "/Applications/Mist.app/Contents/MacOS/Mist",
        sliceUUID: UUID(uuidString: "B922E645-CB6C-37C4-BB24-CB94350B79E5")!
    )

    /// Reveal 59 (21890), the arm64 slice.
    static let reveal = ThirdPartyAppSample(
        path: "/Applications/Reveal.app/Contents/MacOS/Reveal",
        sliceUUID: UUID(uuidString: "2C4305C0-94A6-37F9-AE21-C920265E98D2")!
    )

    /// LinearMouse 0.13.0 (0.13.0), the arm64 slice.
    static let linearMouse = ThirdPartyAppSample(
        path: "/Applications/LinearMouse.app/Contents/MacOS/LinearMouse",
        sliceUUID: UUID(uuidString: "5663E5F8-7BA2-337F-99A6-F0C4069E662B")!
    )

    /// CleanShot X 5.0 (5.0), the arm64 slice.
    static let cleanShotX = ThirdPartyAppSample(
        path: "/Applications/CleanShot X.app/Contents/MacOS/CleanShot X",
        sliceUUID: UUID(uuidString: "04A0D137-3625-35CF-A0DD-39B7F6C72618")!
    )

    /// UTM 4.7.5 (118), the arm64 slice.
    static let utm = ThirdPartyAppSample(
        path: "/Applications/UTM.app/Contents/MacOS/UTM",
        sliceUUID: UUID(uuidString: "7FDDEC6C-E819-31AA-9B4D-A5F0D6ECB402")!
    )

    /// Ghostty 1.3.1 (15212), the arm64 slice.
    static let ghostty = ThirdPartyAppSample(
        path: "/Applications/Ghostty.app/Contents/MacOS/ghostty",
        sliceUUID: UUID(uuidString: "C87D5573-6AEB-3A18-A0C7-240645CD8B37")!
    )

    /// Not a third-party app: the Tips widget extension of macOS 27.2.1
    /// (26B131), the arm64e slice — one of the fourteen system widget
    /// extensions that carry the same outlined version-checked thunk. Gated
    /// on its `LC_UUID` like the apps, so a system update skips it.
    static let tipsWidgetExtension = ThirdPartyAppSample(
        path: "/System/Applications/Tips.app/Contents/PlugIns/TipsWidgetExtension.appex/Contents/MacOS/TipsWidgetExtension",
        sliceUUID: UUID(uuidString: "B7776DB3-67E0-3A1B-A219-A9FB651F63F5")!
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
    /// the thunk reads as anything but one unconditional type. `ownerLayout`
    /// names the generic parameters of the type the thunk's field belongs
    /// to, for a thunk that reads its arguments.
    private func unconditionalType(ofThunkAt offset: Int, in sample: ThirdPartyAppSample, ownerLayout: AccessorThunkOwnerLayout = .unknown) async throws -> String {
        let machOFile = try #require(sample.gatedSlice())
        let resolved = try AccessorThunkReader.read(thunkAtOffset: offset, in: machOFile, ownerLayout: ownerLayout)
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

    /// Context's `DefaultNetworkImageLoader.data` (the NetworkImage
    /// package's `(URL) async throws -> (Data, URLResponse)`): a lazy-cache
    /// constructor builds the function type with
    /// `swift_getFunctionTypeMetadata1` from flags `0x25000001` — one
    /// parameter, escaping, `async`, `throws` — `URL`'s accessor for the
    /// parameter, and for the result the stripped Abstract copy of the
    /// mangled-name helper at `0x10049faec`, which begins `mov x8, x0` and
    /// only then loads the cache word.
    @Test(.enabled(if: ThirdPartyAppSample.context.isAvailable, "needs Context 1.0.10 (arm64 LC_UUID C8FBD7FB-8B5D-3E04-8480-A5238020B96C)"))
    func contextAliasingCopyReads() async throws {
        let text = try await unconditionalType(ofThunkAt: 9639648, in: .context)
        #expect(text == "(Foundation.URL) async throws -> (Foundation.Data, __C.NSURLResponse)")
    }

    /// Ducky's `FileSystem.attributesOfItemAtPath`: the thunk sets the
    /// request and falls into a lazy-cache accessor that builds the function
    /// type with `swift_getFunctionTypeMetadata1` from flags `0x45000001` —
    /// one parameter, escaping, `throws`, `@Sendable` — `String`'s bound
    /// metadata for the parameter, and for the result the stripped
    /// version-1 copy of the mangled-name helper at `0x1000030b0`, whose
    /// slow path sits after its `ret` and ends with a `b` back to the
    /// epilogue.
    @Test(.enabled(if: ThirdPartyAppSample.ducky.isAvailable, "needs Ducky 0.25.0 (arm64 LC_UUID D659AA5A-ABCB-3312-A3D7-B373A241841E)"))
    func duckyVersionOneCopyReads() async throws {
        let text = try await unconditionalType(ofThunkAt: 1093172, in: .ducky)
        #expect(text == "@Sendable (Swift.String) throws -> Swift.Dictionary<__C.NSFileAttributeKey, Any>")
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

    /// Paste's `offerResolver`: a lazy-cache constructor builds a
    /// `nonisolated(nonsending)` async function type through the compiler's
    /// `__swift_getExtendedFunctionTypeMetadata_backDeploy` — a function
    /// with no name that tests the weak GOT slot of
    /// `swift_getExtendedFunctionTypeMetadata` (`cbz x8`), calls it when
    /// set and otherwise hands the general entry point the arguments
    /// without the isolation. Flags `0xa4000001` (one parameter, escaping,
    /// `async`, extended), extended flags `4` in `w6`, no thrown error
    /// type in `x7`.
    @Test(.enabled(if: ThirdPartyAppSample.paste.isAvailable, "needs Paste 6.6.10 (arm64 LC_UUID 6690B019-12EC-3BED-987B-C8AE0862263C)"))
    func pasteExtendedBackDeployReads() async throws {
        let text = try await unconditionalType(ofThunkAt: 2421684, in: .paste)
        #expect(text == "nonisolated(nonsending) (PasteLicensingAppStore.Offer.Request) async -> PasteLicensingAppStore.Offer.Resolution")
    }

    /// `IntrospectionSelector<Target>`: one generic parameter, which the
    /// thunk reads from its buffer as the first word.
    private static let oneParameterOwner = AccessorThunkOwnerLayout(genericParameterKeyFlagsByDepth: [[true]])

    /// Arc's `IntrospectionSelector.receiverSelector` (and
    /// `ancestorSelector`, which shares the thunk) — swiftui-introspect's
    /// `@MainActor (IntrospectionPlatformViewController) -> Target?`,
    /// `@Sendable` as Swift 6 makes a global-actor-isolated function type:
    /// flags `0x54000001` —
    /// one parameter, escaping, a global actor, `@Sendable` — with
    /// `MainActor`'s metadata in `x5`, handed to the back-deployment shim
    /// `libswiftCompatibilityConcurrency.a` links in for
    /// `swift_getFunctionTypeMetadataGlobalActor`: no name, the inlined
    /// `dispatch_once` fast path, then `br x6` through the slot the once
    /// block fills from `dlsym`.
    @Test(.enabled(if: ThirdPartyAppSample.arc.isAvailable, "needs Arc 1.166.0 (arm64 LC_UUID 35C867FC-F1A9-3B29-BB45-5A8376E262F7)"))
    func arcGlobalActorShimReads() async throws {
        let text = try await unconditionalType(ofThunkAt: 11670572, in: .arc, ownerLayout: Self.oneParameterOwner)
        #expect(text == "@Swift.MainActor @Sendable (SwiftUIIntrospect.IntrospectionPlatformViewController) -> Swift.Optional<A>")
    }

    /// Pasteboard Viewer's `IntrospectionSelector` thunk, the same code as
    /// Arc's — the same library, built into another app: the second sample
    /// of the shim.
    @Test(.enabled(if: ThirdPartyAppSample.pasteboardViewer.isAvailable, "needs Pasteboard Viewer 2.12.0 (arm64 LC_UUID 163344D3-7696-354E-B262-BC31F0E9F155)"))
    func pasteboardViewerGlobalActorShimReads() async throws {
        let text = try await unconditionalType(ofThunkAt: 1723260, in: .pasteboardViewer, ownerLayout: Self.oneParameterOwner)
        #expect(text == "@Swift.MainActor @Sendable (SwiftUIIntrospect.IntrospectionPlatformViewController) -> Swift.Optional<A>")
    }

    // MARK: - ASSOC

    /// Reveal's copy of swift-async-algorithms'
    /// `AsyncThrowingInclusiveReductionsSequence<Base: AsyncSequence>.transform`
    /// (the thunk `0x10028cccc`, shared by its `Iterator`): `ldp x2, x1,
    /// [x0]` hands the owner's `Base` and its witness table to
    /// `swift_getAssociatedTypeWitness` with `$sSciTL` and
    /// `$s7ElementSciTl` from the GOT, and the `Base.Element` it yields is
    /// both parameters and the result of the function type
    /// `swift_getFunctionTypeMetadata2` builds from flags `0x65000002` (two
    /// parameters, escaping, `throws`, `async`, `@Sendable`) — the
    /// library's `@Sendable (Base.Element, Base.Element) async throws ->
    /// Base.Element`.
    @Test(.enabled(if: ThirdPartyAppSample.reveal.isAvailable, "needs Reveal 59 (arm64 LC_UUID 2C4305C0-94A6-37F9-AE21-C920265E98D2)"))
    func revealAssociatedFunctionTypeReads() async throws {
        let text = try await unconditionalType(ofThunkAt: 2673868, in: .reveal, ownerLayout: Self.oneParameterOwner)
        #expect(text == "@Sendable (A.Element, A.Element) async throws -> A.Element")
    }

    /// Ducky's copy of swift-sharing's `_SharedKeyDefault<Base:
    /// SharedReaderKey>.defaultValue` (the thunk `0x100103a9c`): `x3` and
    /// `x4` are `adrp` / `add` addresses in the app's `__constg_swiftt` —
    /// `SharedReaderKey`'s requirements base and its `Value` requirement —
    /// which no symbol names, swift-sharing being linked in statically and
    /// stripped with the app; `swift_getFunctionTypeMetadata0` builds the
    /// library's `@Sendable () -> Base.Value` from the member.
    @Test(.enabled(if: ThirdPartyAppSample.ducky.isAvailable, "needs Ducky 0.25.0 (arm64 LC_UUID D659AA5A-ABCB-3312-A3D7-B373A241841E)"))
    func duckySharedReaderKeyValueReads() async throws {
        let text = try await unconditionalType(ofThunkAt: 1063580, in: .ducky, ownerLayout: Self.oneParameterOwner)
        #expect(text == "@Sendable () -> A.Value")
    }

    /// Context's copy of swift-sharing's `_ReadClosureReference<Base:
    /// Reference, Value>.body` (the thunk `0x100838128`): the stripped
    /// `Reference` protocol's requirements base and `Value` requirement by
    /// address, as in Ducky, and the library's `@Sendable (Base.Value) ->
    /// Value` built by `swift_getFunctionTypeMetadata1` with the owner's
    /// second argument as the result.
    @Test(.enabled(if: ThirdPartyAppSample.context.isAvailable, "needs Context 1.0.10 (arm64 LC_UUID C8FBD7FB-8B5D-3E04-8480-A5238020B96C)"))
    func contextReferenceValueReads() async throws {
        let text = try await unconditionalType(ofThunkAt: 8618280, in: .context, ownerLayout: Self.twoParameterOwner)
        #expect(text == "@Sendable (A.Value) -> B")
    }

    // MARK: - Both arms of a version check

    /// Eudic's `if #available(macOS 13.0, *)` around `ignoresSafeArea`, in
    /// an opaque result whose owner has one generic parameter (`Self` of a
    /// `View` extension): the satisfied arm builds `ModifiedContent<A,
    /// _SafeAreaRegionsIgnoringLayout>` through the GOT slot of
    /// `$s7SwiftUI30_SafeAreaRegionsIgnoringLayoutVN`, the fallback arm
    /// returns `A` itself. `DictDownloadView.Body` reads through it. Before
    /// the satisfied arm became readable, the fallback arm alone printed as
    /// the unconditional type; a thunk with a version check now answers
    /// both arms or nothing.
    @Test(.enabled(if: ThirdPartyAppSample.eudic.isAvailable, "needs Eudic 25.12.0 (arm64 LC_UUID 4982E5F0-483F-3794-B4EA-FF5E7B83C25E)"))
    func eudicVersionCheckedThunkReadsBothArms() async throws {
        let machOFile = try #require(ThirdPartyAppSample.eudic.gatedSlice())
        let resolved = try AccessorThunkReader.read(thunkAtOffset: 0x3A6A88, in: machOFile, ownerLayout: Self.oneParameterOwner)
        #expect(resolved.limitations.isEmpty, "\(resolved.limitations)")
        let check = try #require(resolved.availabilityCheck)
        #expect((check.platform, check.major, check.minor, check.patch) == (1, 13, 0, 0))
        #expect(resolved.underlyingTypes.map(\.condition) == [.availabilitySatisfied, .availabilityNotSatisfied])
        var printed: [String] = []
        for underlyingType in resolved.underlyingTypes {
            printed.append(await underlyingType.typeNode.print(using: DemangleOptions.default))
        }
        #expect(printed == ["SwiftUI.ModifiedContent<A, SwiftUI._SafeAreaRegionsIgnoringLayout>", "A"])
    }

    /// Both arms of the thunk at `offset`, printed, after checking the
    /// version check is `macOS major.0` and nothing was left unread; and
    /// the arguments the satisfied arm's opaque type is bound to, which the
    /// default print of an opaque type leaves out.
    private func bothArms(ofThunkAt offset: Int, in sample: ThirdPartyAppSample, checkingMacOS major: UInt32) async throws -> (printed: [String], satisfiedOpaqueTypeArguments: [String]) {
        let machOFile = try #require(sample.gatedSlice())
        let resolved = try AccessorThunkReader.read(thunkAtOffset: offset, in: machOFile, ownerLayout: Self.oneParameterOwner)
        #expect(resolved.limitations.isEmpty, "\(resolved.limitations)")
        let check = try #require(resolved.availabilityCheck)
        #expect((check.platform, check.major, check.minor, check.patch) == (1, major, 0, 0))
        #expect(resolved.underlyingTypes.map(\.condition) == [.availabilitySatisfied, .availabilityNotSatisfied])
        var printed: [String] = []
        for underlyingType in resolved.underlyingTypes {
            printed.append(await underlyingType.typeNode.print(using: DemangleOptions.default))
        }
        // `opaqueType(<descriptor>, index(<ordinal>), typeList(<one typeList per level>))`.
        let satisfiedTypeNode = try #require(resolved.underlyingTypes.first?.typeNode)
        let opaqueTypeNode = try #require(satisfiedTypeNode.first(of: .opaqueType), "the satisfied arm is no opaque type")
        let argumentListsNode = try #require(opaqueTypeNode.children.last)
        var satisfiedOpaqueTypeArguments: [String] = []
        for argumentList in argumentListsNode.children {
            for argument in argumentList.children {
                satisfiedOpaqueTypeArguments.append(await argument.print(using: DemangleOptions.default))
            }
        }
        return (printed, satisfiedOpaqueTypeArguments)
    }

    /// Mist's `if #available(macOS 13.0, *)` around `windowResizability`
    /// (SwiftUI's `Scene.windowResizability(_:) -> some Scene`, macOS 13.0),
    /// in a `Scene` extension's opaque result: the satisfied arm hands
    /// `swift_getOpaqueTypeMetadata` SwiftUI's `windowResizability`
    /// descriptor and the owner's argument pair, the fallback arm returns
    /// the owner's `A` itself —
    /// `ldr q0, [sp]; fmov x0, d0`. Until `fmov` was modelled the fallback
    /// read as nothing and the whole thunk stayed a placeholder.
    @Test(.enabled(if: ThirdPartyAppSample.mist.isAvailable, "needs Mist 0.40 (arm64 LC_UUID B922E645-CB6C-37C4-BB24-CB94350B79E5)"))
    func mistWindowResizabilityThunkReads() async throws {
        let arms = try await bothArms(ofThunkAt: 0x9858C, in: .mist, checkingMacOS: 13)
        #expect(arms.printed == [
            "<<opaque return type of (extension in SwiftUI):SwiftUI.Scene.windowResizability(SwiftUI.WindowResizability) -> some>>.0",
            "A",
        ])
        #expect(arms.satisfiedOpaqueTypeArguments == ["A"])
    }

    /// The same shape in a system widget extension: WidgetKit's
    /// `@_alwaysEmitIntoClient` `contentMarginsDisabled()`, inlined —
    /// `if #available(macOS 14.0, *) { _contentMarginsDisabled() } else
    /// { self }`, as the SDK's interface spells it — the satisfied arm through
    /// `swift_getOpaqueTypeMetadata2` with the descriptor from a signed GOT
    /// slot, the fallback arm `ldr q0, [sp]; fmov x0, d0`.
    @Test(.enabled(if: ThirdPartyAppSample.tipsWidgetExtension.isAvailable, "needs macOS 27.2.1 (26B131)'s TipsWidgetExtension (arm64e LC_UUID B7776DB3-67E0-3A1B-A219-A9FB651F63F5)"))
    func widgetContentMarginsThunkReads() async throws {
        let arms = try await bothArms(ofThunkAt: 0x18D4, in: .tipsWidgetExtension, checkingMacOS: 14)
        #expect(arms.printed == [
            "<<opaque return type of (extension in WidgetKit):SwiftUI.WidgetConfiguration._contentMarginsDisabled() -> some>>.0",
            "A",
        ])
        #expect(arms.satisfiedOpaqueTypeArguments == ["A"])
    }

    // MARK: - TUPLE

    private static let twoParameterOwner = AccessorThunkOwnerLayout(genericParameterKeyFlagsByDepth: [[true, true]])

    /// Both arms of the version-checked thunk at `offset`, printed, after
    /// checking the version check is `macOS 13.0` and nothing was left
    /// unread.
    private func bothArms(ofTwoParameterThunkAt offset: Int, in sample: ThirdPartyAppSample) async throws -> [String] {
        let machOFile = try #require(sample.gatedSlice())
        let resolved = try AccessorThunkReader.read(thunkAtOffset: offset, in: machOFile, ownerLayout: Self.twoParameterOwner)
        #expect(resolved.limitations.isEmpty, "\(resolved.limitations)")
        let check = try #require(resolved.availabilityCheck, "no version check read; limitations: \(resolved.limitations)")
        #expect((check.platform, check.major, check.minor, check.patch) == (1, 13, 0, 0))
        #expect(resolved.underlyingTypes.map(\.condition) == [.availabilitySatisfied, .availabilityNotSatisfied])
        var printed: [String] = []
        for underlyingType in resolved.underlyingTypes {
            printed.append(await underlyingType.typeNode.print(using: DemangleOptions.default))
        }
        return printed
    }

    /// LinearMouse's `if #available(macOS 13.0, *) { Group { … } } else
    /// { VStack { … } }` around a two-element view builder, the label of a
    /// `Toggle` in 52 places of LinearMouse's interface: the satisfied arm
    /// hands `swift_getTupleTypeMetadata2` the owner's `A` and `B` with no
    /// labels and wraps the tuple in `TupleView` and `Group`; the fallback
    /// arm modifies `B` twice — each modifier's type through the image's
    /// stripped copy of the mangled-name helper — and wraps the tuple in
    /// `TupleView` and `VStack`.
    @Test(.enabled(if: ThirdPartyAppSample.linearMouse.isAvailable, "needs LinearMouse 0.13.0 (arm64 LC_UUID 5663E5F8-7BA2-337F-99A6-F0C4069E662B)"))
    func linearMouseTupleViewReads() async throws {
        let printed = try await bothArms(ofTwoParameterThunkAt: 2423332, in: .linearMouse)
        #expect(printed == [
            "SwiftUI.Group<SwiftUI.TupleView<(A, B)>>",
            "SwiftUI.VStack<SwiftUI.TupleView<(A, SwiftUI.ModifiedContent<SwiftUI.ModifiedContent<B, SwiftUI._EnvironmentKeyWritingModifier<SwiftUI.ControlSize>>, SwiftUI._EnvironmentKeyWritingModifier<Swift.Optional<SwiftUI.Color>>>)>>",
        ])
    }

    /// LinearMouse's other `Group` / `VStack` thunk, the label of a
    /// `Toggle` in 38 places: the version check inlined and its answer kept
    /// in `w21`, the elements — the owner's `A` and
    /// `ModifiedContent<B, SettingsDescriptionViewModifier>` — handed to
    /// `swift_getTupleTypeMetadata2`, the tuple into `TupleView`'s
    /// accessor, and `cbz w21` picking the tail call to `Group`'s or
    /// `VStack`'s. Both arms evaluate. The modifier is a constant metadata
    /// record in the image whose descriptor pointer only an `LC_DYLD_INFO`
    /// rebase opcode resolves, which MachOKitExtensions answers from 3.7.2
    /// on (before it, this read was the gap Ducky and UTM hit at checkpoint
    /// C1).
    @Test(.enabled(if: ThirdPartyAppSample.linearMouse.isAvailable, "needs LinearMouse 0.13.0 (arm64 LC_UUID 5663E5F8-7BA2-337F-99A6-F0C4069E662B)"))
    func linearMouseTupleViewWithAConstantElementEvaluates() async throws {
        let machOFile = try #require(ThirdPartyAppSample.linearMouse.gatedSlice())
        let thunkOffset = 2422908
        let environment = MachOThunkEnvironment(machO: machOFile, searchPaths: nil)
        let thunkAddress = try #require(environment.addressSpace.address(forOffset: thunkOffset))
        let machineCode = Data(try machOFile.readElements(offset: thunkOffset, numberOfElements: 4096) as [UInt8])
        let instructions = try CapstoneThunkDecoder.decodeFunction(
            machineCode: machineCode,
            startAddress: thunkAddress,
            maximumInstructionCount: CapstoneThunkDecoder.constructionMaximumInstructionCount,
            isKnownFunction: { target in
                if case .unknown = environment.callee(at: target) { return false }
                return true
            }
        )
        let program = AccessorThunkAnalyzer.analyze(instructions: instructions, environment: environment)
        #expect(program.limitations.isEmpty, "\(program.limitations)")
        // The stubs of SwiftUI's accessors, and the modifier's metadata.
        let groupAccessor: UInt64 = 0x1_002D_47EC
        let vStackAccessor: UInt64 = 0x1_002D_496C
        let tupleViewAccessor: UInt64 = 0x1_002D_4AA4
        let modifiedContentAccessor: UInt64 = 0x1_002D_3F70
        let settingsDescriptionViewModifierMetadata: UInt64 = 0x1_0037_2278
        let tupleView = ThunkTypeExpression.bound(accessorAddress: tupleViewAccessor, typeArguments: [
            .tuple([
                .init(type: .argument(index: 0)),
                .init(type: .bound(accessorAddress: modifiedContentAccessor, typeArguments: [
                    .argument(index: 1),
                    .constantMetadata(address: settingsDescriptionViewModifierMetadata),
                ])),
            ]),
        ])
        #expect(program.candidates == [
            ThunkCandidate(reference: .constructed(.bound(accessorAddress: groupAccessor, typeArguments: [tupleView])), condition: .availabilitySatisfied),
            ThunkCandidate(reference: .constructed(.bound(accessorAddress: vStackAccessor, typeArguments: [tupleView])), condition: .availabilityNotSatisfied),
        ])

        // What the reader names, the modifier through its rebased
        // descriptor pointer.
        let resolved = try AccessorThunkReader.read(thunkAtOffset: thunkOffset, in: machOFile, ownerLayout: Self.twoParameterOwner)
        var printed: [String] = []
        for underlyingType in resolved.underlyingTypes {
            printed.append(await underlyingType.typeNode.print(using: DemangleOptions.default))
        }
        #expect(printed == [
            "SwiftUI.Group<SwiftUI.TupleView<(A, SwiftUI.ModifiedContent<B, LinearMouse.SettingsDescriptionViewModifier>)>>",
            "SwiftUI.VStack<SwiftUI.TupleView<(A, SwiftUI.ModifiedContent<B, LinearMouse.SettingsDescriptionViewModifier>)>>",
        ])
    }

    // MARK: - OBJC

    /// CleanShot X's `DataRequest.DataMutableState.httpResponseHandler`
    /// (Alamofire, linked in statically): each class — `DispatchQueue`,
    /// bound as `_OBJC_CLASS_$_OS_dispatch_queue`, and `HTTPURLResponse`,
    /// bound as `_OBJC_CLASS_$_NSHTTPURLResponse` — comes from one shared,
    /// stripped lazy-cache helper the thunk's helpers hand a cache and a
    /// class reference: `ldr x0, [x2]`, `objc_opt_self`,
    /// `swift_getObjCClassMetadata`. Around them the function types
    /// (`swift_getFunctionTypeMetadata1` / `2`, the result `$sytN` plus 8),
    /// the labelled pair (`swift_getTupleTypeMetadata2`, `"queue handler "`)
    /// and `Optional`.
    @Test(.enabled(if: ThirdPartyAppSample.cleanShotX.isAvailable, "needs CleanShot X 5.0 (arm64 LC_UUID 04A0D137-3625-35CF-A0DD-39B7F6C72618)"))
    func cleanShotObjCClassReads() async throws {
        let text = try await unconditionalType(ofThunkAt: 5328432, in: .cleanShotX)
        #expect(text == "Swift.Optional<(queue: __C.OS_dispatch_queue, handler: @Sendable (__C.NSHTTPURLResponse, @Sendable (Alamofire.Request.ResponseDisposition) -> ()) -> ())>")
    }

    // MARK: - VERSION

    /// Rex's thunk `0x100007934`, a `ToolbarContentBuilder`
    /// `buildLimitedAvailability` the machine outliner split: `mov w0, #1;
    /// mov w1, #0xe; mov w2, #5; bl H` with `H` being `mov w3, #0; b
    /// <check>` — three of the check's immediates in the thunk, the fourth
    /// in the helper. The satisfied arm loads
    /// `$s7SwiftUI33LimitedAvailabilityToolbarContentVN` from the GOT, the
    /// other hands a cache and a mangled name to the image's stripped copy
    /// of the mangled-name helper. Before the split was recognized the
    /// evaluator ran into the check itself, and the satisfied arm alone
    /// printed as the thunk's one, unconditional type.
    @Test(.enabled(if: ThirdPartyAppSample.rex.isAvailable, "needs Rex 1.0.0 (arm64 LC_UUID BE01D3D2-B8D9-3D30-8713-368E33B25AEC)"))
    func rexSplitCheckReads() async throws {
        let machOFile = try #require(ThirdPartyAppSample.rex.gatedSlice())
        let resolved = try AccessorThunkReader.read(thunkAtOffset: 31028, in: machOFile)
        #expect(resolved.limitations.isEmpty, "\(resolved.limitations)")
        let check = try #require(resolved.availabilityCheck, "no version check read; limitations: \(resolved.limitations)")
        #expect((check.platform, check.major, check.minor, check.patch) == (1, 14, 5, 0))
        #expect(resolved.underlyingTypes.map(\.condition) == [.availabilitySatisfied, .availabilityNotSatisfied])
        var printed: [String] = []
        for underlyingType in resolved.underlyingTypes {
            printed.append(await underlyingType.typeNode.print(using: DemangleOptions.default))
        }
        #expect(printed == ["SwiftUI.LimitedAvailabilityToolbarContent", "SwiftUI.TupleToolbarContent<()>"])
    }

    /// LinearMouse's thunk `0x1001fa340` is a lone `b 0x1001f9c9c`, and the
    /// function it reaches holds the `if #available(macOS 11.0, *)` around
    /// `keyboardShortcut`: the satisfied arm hands
    /// `swift_getOpaqueTypeMetadata` SwiftUI's `keyboardShortcut`
    /// descriptor and the owner's argument pair, the fallback arm returns
    /// the owner's `A` itself (`ldr q0, [sp]; fmov x0, d0`).
    @Test(.enabled(if: ThirdPartyAppSample.linearMouse.isAvailable, "needs LinearMouse 0.13.0 (arm64 LC_UUID 5663E5F8-7BA2-337F-99A6-F0C4069E662B)"))
    func linearMouseBranchOnlyThunkReads() async throws {
        let arms = try await bothArms(ofThunkAt: 0x1FA340, in: .linearMouse, checkingMacOS: 11)
        #expect(arms.printed == [
            "<<opaque return type of (extension in SwiftUI):SwiftUI.View.keyboardShortcut(SwiftUI.KeyboardShortcut) -> some>>.0",
            "A",
        ])
        #expect(arms.satisfiedOpaqueTypeArguments == ["A"])
    }

    /// Ghostty's thunks `0x1001458c4` (`pointerStyle`, macOS 15.0) and
    /// `0x1001460d8` (`onKeyPress`, macOS 14.0) of its `Backport` views:
    /// each loads its opaque type descriptor into `x2` and the checked major
    /// version into `w1`, then `b`s into one shared body, which loads `w0`,
    /// `w2` and `w3`, calls `___isPlatformVersionAtLeast` and decides on its
    /// answer — `swift_getOpaqueTypeMetadata` with the owner's argument
    /// pair, or the owner's `A` itself (`ldr q0, [sp]; fmov x0, d0`). No
    /// shape holds the four immediates; the check is read from the
    /// registers at the call.
    @Test(.enabled(if: ThirdPartyAppSample.ghostty.isAvailable, "needs Ghostty 1.3.1 (arm64 LC_UUID C87D5573-6AEB-3A18-A0C7-240645CD8B37)"))
    func ghosttySplitCheckReads() async throws {
        for (offset, major, functionName) in [(0x1458C4, UInt32(15), "pointerStyle("), (0x1460D8, UInt32(14), "onKeyPress(")] {
            let arms = try await bothArms(ofThunkAt: offset, in: .ghostty, checkingMacOS: major)
            #expect(arms.printed.count == 2, "\(arms.printed)")
            #expect(arms.printed.first?.hasPrefix("<<opaque return type of (extension in SwiftUI):SwiftUI.View.\(functionName)") == true, "\(arms.printed)")
            #expect(arms.printed.first?.hasSuffix(" -> some>>.0") == true, "\(arms.printed)")
            #expect(arms.printed.last == "A", "\(arms.printed)")
            #expect(arms.satisfiedOpaqueTypeArguments == ["A"])
        }
    }

    /// UTM's thunk `592884` builds `@MainActor @Sendable () async -> ()`
    /// once and caches it: `mov w0, #0x74000000; mov x1, #0; mov x2, #0;
    /// mov x3, #0; bl <global actor shim>` — the function type's flags, no
    /// differentiability, no parameters, no parameter flags. Four
    /// immediates into `w0`–`w3` before a call, which was read as a version
    /// check of platform `0x74000000` until the check required a Mach-O
    /// platform and a callee that is no recognized runtime entry.
    @Test(.enabled(if: ThirdPartyAppSample.utm.isAvailable, "needs UTM 4.7.5 (arm64 LC_UUID 7FDDEC6C-E819-31AA-9B4D-A5F0D6ECB402)"))
    func utmFunctionTypeCallIsNotAVersionCheck() async throws {
        let text = try await unconditionalType(ofThunkAt: 592884, in: .utm)
        #expect(text == "@Swift.MainActor @Sendable () async -> ()")
    }
}
