import Foundation
import Testing
import MachOKit
import MachOFoundation
@testable import MachOSwiftSection
@testable import SwiftDeclarationRendering
import Demangling
@_spi(Internals) import SwiftInspection
import SwiftSectionFixtureSupport
import SwiftThunkAnalysis

/// The in-process reading of a witness an accessor thunk decides: the
/// runtime's answer where it has one (evolution proposal
/// `offline-opaque-accessor-thunk-resolution`), the reading of the file the
/// image was loaded from for the rest and for the branches
/// (`in-process-accessor-thunks-from-file`).
///
/// Driven against SwiftUI loaded into the test process and compared with the
/// offline reading of the same cache image, not with type names, which drift
/// with every OS release.
@Suite(.serialized)
struct InProcessAccessorFunctionResolutionTests {
    /// One witness an accessor thunk decides, as this process has it and as
    /// the cache's file has it.
    private struct ThunkWitness {
        let loadedName: MangledName
        let loadedConformingTypeName: MangledName
        let loadedNode: Node
        let fileNode: Node
        let runtimeAnswer: Node?
    }

    private struct LoadedSwiftUI {
        let machOImage: MachOImage
        let machOFile: MachOFile
        let witnesses: [ThunkWitness]
    }

    private static let swiftUIPath = "/System/Library/Frameworks/SwiftUI.framework/Versions/A/SwiftUI"

    private func loadedSwiftUI() throws -> LoadedSwiftUI {
        try #require(dlopen(Self.swiftUIPath, RTLD_LAZY) != nil)
        let (machOFile, machOImage) = try ProcessImages.cacheFileAndLoadedImage(path: Self.swiftUIPath)
        // The image and the file are the same binary, so the records pair up
        // by position.
        let fileAssociatedTypes = try machOFile.swift.associatedTypes
        let imageAssociatedTypes = try machOImage.swift.associatedTypes
        try #require(fileAssociatedTypes.count == imageAssociatedTypes.count)
        var witnesses: [ThunkWitness] = []
        for (fileAssociatedType, imageAssociatedType) in zip(fileAssociatedTypes, imageAssociatedTypes) {
            for (fileRecord, imageRecord) in zip(fileAssociatedType.records, imageAssociatedType.records) {
                let loadedName = try imageRecord.substitutedTypeName(in: machOImage.context)
                guard let loadedNode = try? SymbolicDemangler.demangleType(for: loadedName, in: machOImage.context),
                      loadedNode.contains(Node.Kind.opaqueType)
                else { continue }
                let ledger = Node.AccessorThunkCandidateLedger()
                _ = loadedNode.resolveOpaqueType(in: machOImage, spelling: .textualInterface, rewriteState: Node.OpaqueTypeRewriteState(candidateLedger: ledger))
                guard ledger.hasMetThunk else { continue }
                witnesses.append(ThunkWitness(
                    loadedName: loadedName,
                    loadedConformingTypeName: imageAssociatedType.conformingTypeName,
                    loadedNode: loadedNode,
                    fileNode: try SymbolicDemangler.demangleType(for: fileRecord.substitutedTypeName(in: machOFile.context), in: machOFile.context),
                    runtimeAnswer: InProcessAccessorFunctionResolution.witnessNode(witnessMangledName: loadedName, conformingTypeName: imageAssociatedType.conformingTypeName, in: machOImage)
                ))
            }
        }
        return LoadedSwiftUI(machOImage: machOImage, machOFile: machOFile, witnesses: witnesses)
    }

    /// The two readers spell a private type's context differently, the
    /// runtime a third way; every spelling names the same type.
    private static func normalizingPrivateContexts(_ text: String) -> String {
        text
            .replacingOccurrences(of: #"\((\w+) in _[0-9A-F]+\)"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"\(unknown context at \$[0-9a-fA-F]+\)\."#, with: "", options: .regularExpression)
    }

    private func resolved(_ witness: ThunkWitness, in machOImage: MachOImage) throws -> Node {
        try witness.loadedNode.resolveOpaqueType(witnessMangledName: witness.loadedName, conformingTypeName: witness.loadedConformingTypeName, in: machOImage)
    }

    @Test func theRuntimesAnswerIsTaken() throws {
        let swiftUI = try loadedSwiftUI()
        var answeredCount = 0
        for witness in swiftUI.witnesses {
            guard let runtimeAnswer = witness.runtimeAnswer else { continue }
            #expect(try resolved(witness, in: swiftUI.machOImage).print(using: .default) == runtimeAnswer.print(using: .default))
            answeredCount += 1
        }
        #expect(answeredCount > 0, "SwiftUI is expected to carry a kind-9 witness on a non-generic value type the runtime can instantiate")
    }

    /// A generic conformer has no metadata without arguments, so the runtime
    /// has no answer: its witness printed `accessor function at N` in this
    /// process while the same binary's file gave the type.
    @Test func aGenericConformersWitnessReadsAsItDoesOffline() throws {
        let swiftUI = try loadedSwiftUI()
        var comparedCount = 0
        for witness in swiftUI.witnesses where witness.runtimeAnswer == nil {
            let loadedText = try resolved(witness, in: swiftUI.machOImage).print(using: .default)
            let fileText = try witness.fileNode.resolveOpaqueType(in: swiftUI.machOFile).print(using: .default)
            #expect(!loadedText.contains("accessor function at"))
            #expect(Self.normalizingPrivateContexts(loadedText) == Self.normalizingPrivateContexts(fileText))
            comparedCount += 1
        }
        #expect(comparedCount > 0, "SwiftUI is expected to carry kind-9 witnesses on generic conformers (Slider, Toggle, …)")
    }

    /// The runtime runs one branch; the other is the file's to tell, for a
    /// witness it answers as for one it does not.
    @Test func everyBranchIsReportedAsItIsOffline() throws {
        let swiftUI = try loadedSwiftUI()
        var branchCounts: [Bool: Int] = [:]
        for witness in swiftUI.witnesses {
            let loaded = witness.loadedNode.resolveOpaqueTypeCollectingConditionalCandidates(witnessMangledName: witness.loadedName, conformingTypeName: witness.loadedConformingTypeName, in: swiftUI.machOImage)
            let file = witness.fileNode.resolveOpaqueTypeCollectingConditionalCandidates(in: swiftUI.machOFile)
            #expect(loaded.node.print(using: .default) == (try resolved(witness, in: swiftUI.machOImage).print(using: .default)))
            #expect(loaded.conditionalCandidates.map(\.availability) == file.conditionalCandidates.map(\.availability))
            #expect(
                loaded.conditionalCandidates.map { Self.normalizingPrivateContexts($0.substitutedNode.print(using: .default)) }
                    == file.conditionalCandidates.map { Self.normalizingPrivateContexts($0.substitutedNode.print(using: .default)) }
            )
            branchCounts[witness.runtimeAnswer != nil, default: 0] += loaded.conditionalCandidates.count
        }
        #expect(branchCounts[true, default: 0] > 0 && branchCounts[false, default: 0] > 0, "\(branchCounts)")
    }

    /// An image without a readable file: the runtime's answers stay and the
    /// rest keep their placeholder, as before there was a file to read.
    @Test func withoutAFileOnlyTheRuntimeAnswers() throws {
        let swiftUI = try loadedSwiftUI()
        for witness in swiftUI.witnesses {
            let text = try AccessorThunkResolution.$taskResolver.withValue(UnansweringAccessorThunkResolver()) {
                try resolved(witness, in: swiftUI.machOImage).print(using: .default)
            }
            if let runtimeAnswer = witness.runtimeAnswer {
                #expect(text == runtimeAnswer.print(using: .default))
            } else {
                #expect(text.contains("accessor function at"))
            }
        }
    }
}

/// Reads no thunk, which is all an image without a file amounts to.
private struct UnansweringAccessorThunkResolver: AccessorThunkResolving {
    func underlyingTypes(forAccessorThunkAt offset: Int, in machO: MachOFile, ownerLayout: AccessorThunkOwnerLayout) -> [ConditionalUnderlyingType] { [] }
}
