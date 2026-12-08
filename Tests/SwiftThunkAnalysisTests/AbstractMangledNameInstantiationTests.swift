import Foundation
import Testing
import MachOKit
import MachOFoundation
import MachOSwiftSection
@_spi(Internals) import MachOAddressResolution
import Demangling
@_spi(Internals) import SwiftInspection
import SwiftDeclarationRendering
import SwiftSectionFixtureSupport
@testable import SwiftThunkAnalysis

/// `__swift_instantiateConcreteTypeFromMangledNameAbstractV2` is the copy of
/// the mangled-name instantiation helper IRGen emits for a request of
/// abstract metadata — what a generic argument of another metadata accessor
/// needs. It takes the same two arguments as the V2 helper (the cache
/// variable, then the mangled name reference; both come out of
/// `emitInstantiateConcreteTypeFromMangledName` in `MetadataRequest.cpp`) and
/// differs only in the metadata state it asks the runtime for.
///
/// The probe is the outlined-accessor-thunks proposal's: a `-Osize` build
/// whose `probeGlass()` picks `glassEffect()` on macOS 26 and
/// `background(.ultraThinMaterial)` before it. The older branch names
/// `_BackgroundStyleModifier<Material>` through the abstract helper, and an
/// environment that did not know the helper left that branch unread — the
/// body printed one branch and no availability comment.
@Suite(.serialized, .enabled(if: FullDyldCache.cachedHost != nil, "needs the host's dyld shared cache, where SwiftUI and SwiftUICore live"))
struct AbstractMangledNameInstantiationTests {
    private static let fixtureSource = """
    import SwiftUI

    extension View {
        public func probeGlass() -> some View {
            if #available(macOS 26.0, *) {
                return self.glassEffect()
            } else {
                return self.background(.ultraThinMaterial)
            }
        }
    }

    public struct OpaqueArmsView: View {
        public init() {}
        public var body: some View {
            Text("opaque arms").probeGlass()
        }
    }
    """

    private static let fixtureCompilationResult: Result<URL, any Error> = {
        Result {
            try FixtureCompiler.shared.dynamicLibrary(
                named: "AbstractInstantiationProbe",
                language: .swift,
                source: fixtureSource,
                arguments: ["-Osize", "-target", "arm64-apple-macosx15.0"]
            )
        }
    }()

    private static let abstractHelperName = "___swift_instantiateConcreteTypeFromMangledNameAbstractV2"

    private func loadFixture() throws -> MachOFile {
        try HostSlice.machOFile(at: try Self.fixtureCompilationResult.get())
    }

    /// The image's own copy of the helper, by its local symbol, is a
    /// mangled-name instantiation like the V2 one.
    @Test func abstractStateHelperIsAMangledNameInstantiation() throws {
        let machOFile = try loadFixture()
        let environment = MachOThunkEnvironment(machO: machOFile)
        let helperSymbol = try #require(machOFile.symbols.first { symbol in
            symbol.name == Self.abstractHelperName && symbol.nlist.sectionNumber != nil
        }, "the probe carries no \(Self.abstractHelperName)")
        let helperAddress = try #require(environment.addressSpace.address(forSymbolValue: helperSymbol.offset))

        #expect(environment.callee(at: helperAddress) == .mangledNameInstantiation)
    }

    /// Both branches of `OpaqueArmsView.Body` are read: `glassEffect`'s
    /// opaque type, expanded in SwiftUICore, and the modified content the
    /// abstract helper's mangled name completes.
    @Test func opaqueBranchThunkReadsBothBranches() async throws {
        let machOFile = try loadFixture()

        var resolution: Node.OpaqueTypeResolution?
        for associatedType in try machOFile.swift.associatedTypes {
            let conformer = await (try SymbolicDemangler.demangleType(for: associatedType.conformingTypeName, in: machOFile.context)).print(using: DemangleOptions.default)
            guard conformer == "AbstractInstantiationProbe.OpaqueArmsView" else { continue }
            for record in associatedType.records where try record.name(in: machOFile.context) == "Body" {
                let node = try SymbolicDemangler.demangleType(for: record.substitutedTypeName(in: machOFile.context), in: machOFile.context)
                resolution = node.resolveOpaqueTypeCollectingConditionalCandidates(in: machOFile)
            }
        }
        let bodyResolution = try #require(resolution, "no Body witness for OpaqueArmsView")

        var candidateTexts: [String] = []
        for candidate in bodyResolution.conditionalCandidates {
            candidateTexts.append(await candidate.substitutedNode.print(using: DemangleOptions.default))
        }
        #expect(candidateTexts.count == 2, "\(candidateTexts)")
        #expect(candidateTexts.contains { $0.contains("SwiftUI._BackgroundStyleModifier<SwiftUI.Material>") }, "\(candidateTexts)")
        #expect(candidateTexts.contains { $0.contains("Glass") }, "\(candidateTexts)")
        for text in candidateTexts {
            #expect(!text.contains("accessor function at"), "\(text)")
            #expect(!text.contains("@_opaqueReturnTypeOf"), "\(text)")
        }
    }
}
