import Foundation
import Testing
import MachOKit
import MachOFoundation
import MachOSwiftSection
import Demangling
@_spi(Internals) import SwiftInspection
import SwiftDeclarationRendering
import SwiftSectionFixtureSupport
@testable import SwiftThunkAnalysis

/// A standalone binary that links SwiftUI alone binds to symbols SwiftUI does
/// not export itself: since macOS 15 `ModifiedContent`'s metadata accessor
/// and the opaque type descriptors of `onChange` live in SwiftUICore, which
/// SwiftUI re-exports (`LC_REEXPORT_DYLIB`). dyld resolves such a bind by
/// searching the named library and every library it re-exports, so the
/// offline lookup has to search the same images.
///
/// The fixture is compiled on the fly against the host's SDK, as a shipping
/// app would be: `-O` keeps the availability check inside the thunk, so the
/// re-export is the only thing between the reader and the two views' bodies.
///
/// Measured before the lookup followed re-exports: `TaskArmsView.Body` was
/// `accessor function at N` (the log read `no search path located an image
/// exporting _$s7SwiftUI15ModifiedContentVMa`) and `ChangeObservingView.Body`
/// stayed `@_opaqueReturnTypeOf("$s7SwiftUI4ViewPAAE8onChange…", 0) __<…>`.
@Suite(.serialized, .enabled(if: FullDyldCache.cachedHost != nil, "needs the host's dyld shared cache, where SwiftUI and SwiftUICore live"))
struct ReexportedDependencyResolutionTests {
    private static let fixtureSource = """
    import SwiftUI

    public struct TaskArmsView: View {
        public init() {}
        public var body: some View {
            Text("task arms").task {}
        }
    }

    public struct ChangeObservingView: View {
        public let value: Int
        public init(value: Int) { self.value = value }
        public var body: some View {
            Text("change").onChange(of: value) { _, _ in }
        }
    }
    """

    private static let fixtureCompilationResult: Result<URL, any Error> = {
        Result {
            try FixtureCompiler.shared.dynamicLibrary(
                named: "ReexportProbe",
                language: .swift,
                source: fixtureSource,
                arguments: ["-O", "-target", "arm64-apple-macosx15.0"]
            )
        }
    }()

    private static let modifiedContentAccessorName = "$s7SwiftUI15ModifiedContentVMa"

    private func loadFixture() throws -> MachOFile {
        let machOFile = try HostSlice.machOFile(at: try Self.fixtureCompilationResult.get())
        // The premise: the probe links SwiftUI and not SwiftUICore, so
        // anything found in SwiftUICore was reached through the re-export.
        let loadNames = machOFile.dependencies.map { DependencyLoadName.bareImageName(of: $0.dylib.name) }
        try #require(loadNames.contains("SwiftUI"), "\(loadNames)")
        try #require(!loadNames.contains("SwiftUICore"), "the probe links SwiftUICore itself, so it proves nothing about re-exports")
        return machOFile
    }

    /// The `Body` witness of `conformerName`, resolved as the dump and
    /// interface paths resolve it.
    private func resolvedBody(of conformerName: String, in machOFile: MachOFile) async throws -> Node.OpaqueTypeResolution {
        for associatedType in try machOFile.swift.associatedTypes {
            let conformer = await (try SymbolicDemangler.demangleType(for: associatedType.conformingTypeName, in: machOFile.context)).print(using: DemangleOptions.default)
            guard conformer == conformerName else { continue }
            for record in associatedType.records where try record.name(in: machOFile.context) == "Body" {
                let node = try SymbolicDemangler.demangleType(for: record.substitutedTypeName(in: machOFile.context), in: machOFile.context)
                return node.resolveOpaqueTypeCollectingConditionalCandidates(in: machOFile)
            }
        }
        throw MissingBodyWitness(conformerName: conformerName)
    }

    private struct MissingBodyWitness: Error, CustomStringConvertible {
        let conformerName: String
        var description: String { "no Body witness for \(conformerName)" }
    }

    /// `.task {}` makes the thunk choose between `_TaskModifier2` (macOS
    /// 26.4) and `_TaskModifier`, and both branches tail-call
    /// `ModifiedContent`'s accessor through a bind to SwiftUI — which
    /// SwiftUICore exports.
    @Test func boundAccessorInAReexportedLibraryIsLocated() async throws {
        let machOFile = try loadFixture()

        let location = try #require(DependencyImageResolver.resolver(for: machOFile).location(
            ofExportedSymbol: Self.modifiedContentAccessorName,
            searchPaths: MachOThunkEnvironment.defaultSearchPaths(for: machOFile)
        ))
        #expect(DependencyLoadName.bareImageName(of: location.image.imagePath) == "SwiftUICore", "\(location.image.imagePath)")

        let resolution = try await resolvedBody(of: "ReexportProbe.TaskArmsView", in: machOFile)
        let text = await resolution.node.print(using: DemangleOptions.default)
        #expect(!text.contains("accessor function at"), "\(text)")
        var candidateTexts: Set<String> = []
        for candidate in resolution.conditionalCandidates {
            candidateTexts.insert(await candidate.substitutedNode.print(using: DemangleOptions.default))
        }
        #expect(candidateTexts == [
            "SwiftUI.ModifiedContent<SwiftUI.Text, SwiftUI._TaskModifier2>",
            "SwiftUI.ModifiedContent<SwiftUI.Text, SwiftUI._TaskModifier>",
        ], "\(candidateTexts)")
        #expect(candidateTexts.contains(text), "\(text)")
    }

    /// `onChange(of:initial:_:)` is SwiftUICore's, so the witness names its
    /// opaque type by its descriptor's mangling, and expanding it means
    /// finding that descriptor — exported by SwiftUICore, bound to SwiftUI.
    ///
    /// What it expands to is the host SwiftUICore's implementation of
    /// `onChange`; on macOS 27.2 that is
    /// `SwiftUI.ModifiedContent<SwiftUI.ModifiedContent<SwiftUI.Text, SwiftUI._ValueActionModifier2<Swift.Int>>, SwiftUI._AppearanceActionModifier>`.
    /// The assertions hold the parts the probe decides — the modified view
    /// and the observed value's type substituted in — not that shape.
    @Test func byNameOpaqueReferenceInAReexportedLibraryExpands() async throws {
        let machOFile = try loadFixture()

        let resolution = try await resolvedBody(of: "ReexportProbe.ChangeObservingView", in: machOFile)
        let text = await resolution.node.print(using: DemangleOptions.default)
        #expect(!text.contains("@_opaqueReturnTypeOf"), "\(text)")
        #expect(!text.contains("accessor function at"), "\(text)")
        #expect(text.hasPrefix("SwiftUI.ModifiedContent<"), "\(text)")
        #expect(text.contains("SwiftUI.Text"), "\(text)")
        #expect(text.contains("<Swift.Int>"), "\(text)")
    }
}
