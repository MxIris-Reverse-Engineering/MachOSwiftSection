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

/// End to end over a thunk the machine outliner split up: one source compiled
/// twice against the host's SDK, `-Osize` and `-O`.
///
/// `-Osize` runs the machine outliner, which moves the four arguments of
/// `__isPlatformVersionAtLeast` into a frameless helper that tail-calls the
/// check, and moves argument set-up of the branches into helpers too; `-O`
/// keeps the check inline. The reading must not depend on which build it is
/// given: the same version, the same two branches in the same order, the
/// satisfied one first.
///
/// Two thunk shapes: `TaskArmsView`'s `.task {}` chooses between
/// `_TaskModifier2` (macOS 26.4) and `_TaskModifier`, both built by
/// `ModifiedContent`'s accessor; `probeGlass()` chooses between the opaque
/// result of SwiftUI's `glassEffect()` — a `swift_getOpaqueTypeMetadata2`
/// call — and `background(.ultraThinMaterial)`. The views and the extension
/// live in two files, compiled file by file: inside the file declaring
/// `probeGlass()`, the compiler would write its underlying type into
/// `OpaqueArmsView.body`'s descriptor instead of a reference to it, and the
/// thunk would be `body`'s, not `probeGlass()`'s.
///
/// Measured before the outlined-accessor-thunks proposal (release CLI on
/// `next` at bd1bf034, macOS 27.2): every `Body` of both builds printed as
/// `accessor function at N`, with no branch comment.
@Suite(.serialized, .enabled(if: FullDyldCache.cachedHost != nil, "needs the host's dyld shared cache, where SwiftUI and SwiftUICore live"))
struct OutlinedAccessorThunkFixtureTests {
    static let declarationSource = """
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
    """

    static let viewSource = """
    import SwiftUI

    public struct OpaqueArmsView: View {
        public init() {}
        public var body: some View {
            Text("opaque arms").probeGlass()
        }
    }

    public struct TaskArmsView: View {
        public init() {}
        public var body: some View {
            Text("task arms").task {}
        }
    }
    """

    enum Build: String, CaseIterable, Sendable {
        /// The machine outliner runs: the version check goes through a helper.
        case outlined = "-Osize"
        /// The version check stays in the thunk.
        case inline = "-O"
    }

    private static let outlinedCompilationResult: Result<URL, any Error> = compile(.outlined)
    private static let inlineCompilationResult: Result<URL, any Error> = compile(.inline)

    private static func compile(_ build: Build) -> Result<URL, any Error> {
        Result {
            try FixtureCompiler.shared.dynamicLibrary(
                named: "OutlinedProbe",
                language: .swift,
                sourceFiles: [
                    FixtureSourceFile(name: "Declarations.swift", contents: declarationSource),
                    FixtureSourceFile(name: "Views.swift", contents: viewSource),
                ],
                arguments: [build.rawValue, "-target", "arm64-apple-macosx15.0"]
            )
        }
    }

    private func load(_ build: Build) throws -> MachOFile {
        let compilationResult = switch build {
        case .outlined: Self.outlinedCompilationResult
        case .inline: Self.inlineCompilationResult
        }
        return try HostSlice.machOFile(at: try compilationResult.get())
    }

    private static let macOSPlatform: UInt32 = 1

    /// The one accessor thunk `viewName`'s `Body` witness leads to.
    private func soleBodyThunk(of viewName: String, in machOFile: MachOFile) async throws -> ReachableAccessorThunk {
        let thunks = try await ReachableAccessorThunks.thunks(reachableFromWitness: "Body", ofConformerNamed: "OutlinedProbe.\(viewName)", in: machOFile)
        try #require(thunks.count == 1, "\(viewName).Body leads to \(thunks.count) accessor thunks: \(thunks)")
        return thunks[0]
    }

    /// Whether the thunk calls `checkFunctionAddress` itself, rather than
    /// through an outlined helper: the premise that tells the two builds
    /// apart.
    private func callsTheCheckDirectly(_ thunk: ReachableAccessorThunk, checkFunctionAddress: UInt64, in machOFile: MachOFile) throws -> Bool {
        let environment = MachOThunkEnvironment(machO: machOFile)
        let thunkAddress = try #require(environment.addressSpace.address(forOffset: thunk.offset))
        let machineCode = Data(try machOFile.readElements(offset: thunk.offset, numberOfElements: 1024) as [UInt8])
        let instructions = try CapstoneThunkDecoder.decodeFunction(
            machineCode: machineCode,
            startAddress: thunkAddress,
            maximumInstructionCount: CapstoneThunkDecoder.constructionMaximumInstructionCount,
            isKnownFunction: { target in
                if case .unknown = environment.callee(at: target) { return false }
                return true
            }
        )
        return instructions.contains { instruction in
            if case .call(let target) = instruction.operation { return target == checkFunctionAddress }
            return false
        }
    }

    /// What a reading says, with the check function's address left out —
    /// it differs between builds and says nothing about the answer.
    private struct ReadingSummary: Equatable, CustomStringConvertible {
        let version: [UInt32]?
        let branches: [String]
        let limitations: [ThunkAnalysisLimitation]

        var description: String {
            "version \(version.map { $0.map(String.init).joined(separator: ".") } ?? "none"), branches \(branches), limitations \(limitations)"
        }
    }

    private func summary(of resolved: ResolvedAccessorThunk) async -> ReadingSummary {
        var branches: [String] = []
        for underlyingType in resolved.underlyingTypes {
            branches.append("\(underlyingType.condition): \(await underlyingType.typeNode.print(using: DemangleOptions.default))")
        }
        let version = resolved.availabilityCheck.map { [$0.platform, $0.major, $0.minor, $0.patch] }
        return ReadingSummary(version: version, branches: branches, limitations: resolved.limitations)
    }

    /// `viewName.Body` as the dump and interface paths resolve it: the
    /// printed tree, then every branch with its availability.
    private func resolvedBodyTexts(of viewName: String, in machOFile: MachOFile) async throws -> [String] {
        for associatedType in try machOFile.swift.associatedTypes {
            let conformer = await (try SymbolicDemangler.demangleType(for: associatedType.conformingTypeName, in: machOFile.context)).print(using: DemangleOptions.default)
            guard conformer == "OutlinedProbe.\(viewName)" else { continue }
            for record in associatedType.records where try record.name(in: machOFile.context) == "Body" {
                let node = try SymbolicDemangler.demangleType(for: record.substitutedTypeName(in: machOFile.context), in: machOFile.context)
                let resolution = node.resolveOpaqueTypeCollectingConditionalCandidates(in: machOFile)
                var texts = [await resolution.node.print(using: DemangleOptions.default)]
                for candidate in resolution.conditionalCandidates {
                    let availability = candidate.availability.map { "\($0.platform) \($0.major).\($0.minor).\($0.patch) \($0.isSatisfiedBranch ? "satisfied" : "not satisfied")" } ?? "unconditional"
                    texts.append("\(availability): \(await candidate.substitutedNode.print(using: DemangleOptions.default))")
                }
                return texts
            }
        }
        Issue.record("no Body witness for \(viewName)")
        return []
    }

    /// `TaskArmsView.Body` in the `-Osize` build: the check sits behind an
    /// outlined helper, and both branches tail-call `ModifiedContent`'s
    /// accessor through a bind SwiftUICore answers.
    ///
    /// The thunk is not `body`'s: SwiftUI's `task(priority:_:)` is emitted
    /// into the client, opaque type descriptor and thunk included, so the
    /// modified view is the thunk's own parameter — `A`, which the `Body`
    /// substitutes with `Text`.
    @Test func outlinedTaskModifierThunkReadsBothBranches() async throws {
        let machOFile = try load(.outlined)
        let thunk = try await soleBodyThunk(of: "TaskArmsView", in: machOFile)

        let resolved = try AccessorThunkReader.read(thunkAtOffset: thunk.offset, in: machOFile, ownerLayout: thunk.ownerLayout)

        let availabilityCheck = try #require(resolved.availabilityCheck, "no version check read; limitations: \(resolved.limitations)")
        #expect(!(try callsTheCheckDirectly(thunk, checkFunctionAddress: availabilityCheck.checkFunctionAddress, in: machOFile)), "the -Osize build calls the check from the thunk itself, so it proves nothing about outlined helpers")
        let readingSummary = await summary(of: resolved)
        #expect(readingSummary == ReadingSummary(
            version: [Self.macOSPlatform, 26, 4, 0],
            branches: [
                "availabilitySatisfied: SwiftUI.ModifiedContent<A, SwiftUI._TaskModifier2>",
                "availabilityNotSatisfied: SwiftUI.ModifiedContent<A, SwiftUI._TaskModifier>",
            ],
            limitations: []
        ), "\(readingSummary)")
    }

    /// `probeGlass()`'s thunk in the `-Osize` build: the satisfied branch is
    /// `glassEffect()`'s opaque type, with the thunk's own parameter — the
    /// extended `View` — as its argument; the other is the background
    /// modifier on that same parameter.
    @Test func outlinedOpaqueBranchThunkReadsBothBranches() async throws {
        let machOFile = try load(.outlined)
        let thunk = try await soleBodyThunk(of: "OpaqueArmsView", in: machOFile)

        let resolved = try AccessorThunkReader.read(thunkAtOffset: thunk.offset, in: machOFile, ownerLayout: thunk.ownerLayout)

        let availabilityCheck = try #require(resolved.availabilityCheck, "no version check read; limitations: \(resolved.limitations)")
        #expect(!(try callsTheCheckDirectly(thunk, checkFunctionAddress: availabilityCheck.checkFunctionAddress, in: machOFile)), "the -Osize build calls the check from the thunk itself, so it proves nothing about outlined helpers")
        let readingSummary = await summary(of: resolved)
        #expect(readingSummary.version == [Self.macOSPlatform, 26, 0, 0], "\(readingSummary)")
        #expect(readingSummary.limitations.isEmpty, "\(readingSummary)")
        try #require(readingSummary.branches.count == 2, "\(readingSummary)")
        #expect(readingSummary.branches[0].hasPrefix("availabilitySatisfied: <<opaque return type of (extension in SwiftUI):SwiftUI.View.glassEffect"), "\(readingSummary)")
        // The default print leaves an opaque type's arguments out: the
        // extended view is read from the node.
        let satisfiedOpaqueTypeNode = try #require(resolved.underlyingTypes[0].typeNode.first(of: Node.Kind.opaqueType), "\(readingSummary)")
        let argumentLists = try #require(satisfiedOpaqueTypeNode[safeChild: 2], "glassEffect's opaque type carries no arguments")
        #expect(!argumentLists.all(of: Node.Kind.dependentGenericParamType).isEmpty, "the extended view is not the thunk's own parameter")
        #expect(readingSummary.branches[1] == "availabilityNotSatisfied: SwiftUI.ModifiedContent<A, SwiftUI._BackgroundStyleModifier<SwiftUI.Material>>", "\(readingSummary)")
    }

    /// The `-O` build keeps the check in the thunk; read, it must say what
    /// the `-Osize` build says — thunk by thunk, and once more as the whole
    /// `Body` the interface prints.
    @Test(arguments: ["TaskArmsView", "OpaqueArmsView"])
    func inlineCheckBuildReadsTheSameAsTheOutlinedBuild(viewName: String) async throws {
        var summaries: [Build: ReadingSummary] = [:]
        var bodyTexts: [Build: [String]] = [:]
        for build in Build.allCases {
            let machOFile = try load(build)
            let thunk = try await soleBodyThunk(of: viewName, in: machOFile)
            let resolved = try AccessorThunkReader.read(thunkAtOffset: thunk.offset, in: machOFile, ownerLayout: thunk.ownerLayout)
            let availabilityCheck = try #require(resolved.availabilityCheck, "\(build.rawValue): no version check read; limitations: \(resolved.limitations)")
            // The premise: the two builds really differ in shape.
            #expect(try callsTheCheckDirectly(thunk, checkFunctionAddress: availabilityCheck.checkFunctionAddress, in: machOFile) == (build == .inline), "\(build.rawValue)")
            summaries[build] = await summary(of: resolved)
            bodyTexts[build] = try await resolvedBodyTexts(of: viewName, in: machOFile)
        }

        let outlinedSummary = try #require(summaries[.outlined])
        #expect(outlinedSummary.branches.count == 2, "\(outlinedSummary)")
        #expect(outlinedSummary.limitations.isEmpty, "\(outlinedSummary)")
        #expect(summaries[.inline] == outlinedSummary, "-O: \(summaries[.inline].map(String.init(describing:)) ?? "none")\n-Osize: \(outlinedSummary)")

        let outlinedBodyTexts = try #require(bodyTexts[.outlined])
        // The printed tree, then the two branches.
        #expect(outlinedBodyTexts.count == 3, "\(outlinedBodyTexts)")
        for text in outlinedBodyTexts {
            #expect(!text.contains("accessor function at"), "\(text)")
            #expect(!text.contains("@_opaqueReturnTypeOf"), "\(text)")
        }
        #expect(bodyTexts[.inline] == outlinedBodyTexts, "-O: \(bodyTexts[.inline] ?? [])\n-Osize: \(outlinedBodyTexts)")
    }
}

/// An accessor thunk an associated-type witness leads to, with the layout of
/// the generic arguments of the opaque type descriptor whose underlying type
/// names it — the owner layout ``AccessorThunkReader`` reads its arguments
/// with, computed as the interface path computes it.
struct ReachableAccessorThunk: Hashable {
    let offset: Int
    let ownerLayout: AccessorThunkOwnerLayout
}

/// The accessor thunks an image's associated-type witnesses lead to.
///
/// A witness often names a thunk only through a chain of opaque types:
/// `OpaqueArmsView.Body` is `body`'s opaque result, whose underlying type is
/// `probeGlass()`'s opaque result, whose underlying type is the thunk. The
/// walk follows every opaque type descriptor a demangled name points at
/// symbolically, once each.
enum ReachableAccessorThunks {
    /// The thunks the `witnessName` witness of the conformer printed as
    /// `conformerName` leads to, in the order they are met.
    static func thunks(reachableFromWitness witnessName: String, ofConformerNamed conformerName: String, in machOFile: MachOFile) async throws -> [ReachableAccessorThunk] {
        var visitedDescriptorOffsets: Set<Int> = []
        var thunks: [ReachableAccessorThunk] = []
        for associatedType in try machOFile.swift.associatedTypes {
            let conformer = await (try SymbolicDemangler.demangleType(for: associatedType.conformingTypeName, in: machOFile.context)).print(using: DemangleOptions.default)
            guard conformer == conformerName else { continue }
            for record in associatedType.records where try record.name(in: machOFile.context) == witnessName {
                let node = try SymbolicDemangler.demangleType(for: record.substitutedTypeName(in: machOFile.context), in: machOFile.context)
                collect(from: node, in: machOFile, visitedDescriptorOffsets: &visitedDescriptorOffsets, into: &thunks)
            }
        }
        return thunks
    }

    /// Every thunk any associated-type witness of the image leads to, keyed
    /// by its offset.
    static func thunksByOffset(in machOFile: MachOFile) throws -> [Int: AccessorThunkOwnerLayout] {
        var visitedDescriptorOffsets: Set<Int> = []
        var thunks: [ReachableAccessorThunk] = []
        for associatedType in try machOFile.swift.associatedTypes {
            for record in associatedType.records {
                guard let node = try? SymbolicDemangler.demangleType(for: record.substitutedTypeName(in: machOFile.context), in: machOFile.context) else { continue }
                collect(from: node, in: machOFile, visitedDescriptorOffsets: &visitedDescriptorOffsets, into: &thunks)
            }
        }
        return Dictionary(thunks.map { ($0.offset, $0.ownerLayout) }, uniquingKeysWith: { first, _ in first })
    }

    private static func collect(from node: Node, in machOFile: MachOFile, visitedDescriptorOffsets: inout Set<Int>, into thunks: inout [ReachableAccessorThunk]) {
        // A whole-tree search on purpose: an opaque type may sit anywhere in
        // a witness, as a generic argument as well as at the top.
        for opaqueTypeNode in node.all(of: Node.Kind.opaqueType) {
            guard let descriptorReference = opaqueTypeNode.firstChild,
                  descriptorReference.isKind(of: .opaqueTypeDescriptorSymbolicReference),
                  let descriptorOffset: Int = descriptorReference.index?.cast(),
                  visitedDescriptorOffsets.insert(descriptorOffset).inserted,
                  let descriptor = try? OpaqueTypeDescriptor.resolve(at: descriptorOffset, in: machOFile.context),
                  let opaqueType = try? OpaqueType(descriptor: descriptor, in: machOFile.context)
            else { continue }
            // Only the underlying type the reference names by its ordinal:
            // the descriptor's later entries are the witness tables of the
            // opaque type's conformances, and a conditional one is read by a
            // thunk of its own, which names no type.
            let ordinal: Int = opaqueTypeNode[safeChild: 1]?.index?.cast() ?? 0
            guard ordinal < opaqueType.underlyingTypeArgumentMangledNames.count,
                  let underlyingNode = try? SymbolicDemangler.demangleType(for: opaqueType.underlyingTypeArgumentMangledNames[ordinal], in: machOFile.context)
            else { continue }
            let ownerLayout = ownerLayout(of: opaqueType, in: machOFile)
            for accessorReference in underlyingNode.all(of: Node.Kind.accessorFunctionReference) {
                guard let thunkOffset: Int = accessorReference.index?.cast() else { continue }
                let thunk = ReachableAccessorThunk(offset: thunkOffset, ownerLayout: ownerLayout)
                if !thunks.contains(thunk) { thunks.append(thunk) }
            }
            collect(from: underlyingNode, in: machOFile, visitedDescriptorOffsets: &visitedDescriptorOffsets, into: &thunks)
        }
    }

    /// The layout the interface path gives a thunk of `opaqueType`
    /// (`ReadOpaqueType` in SwiftDeclarationRendering).
    private static func ownerLayout(of opaqueType: OpaqueType, in machOFile: MachOFile) -> AccessorThunkOwnerLayout {
        guard let genericContext = opaqueType.genericContext else { return .unknown }
        guard let depthLayout = GenericParameterDepthLayout.make(forOpaqueType: opaqueType.descriptor, genericContext: genericContext, in: machOFile.context) else {
            return AccessorThunkOwnerLayout(genericContext: genericContext)
        }
        return AccessorThunkOwnerLayout(genericContext: genericContext, depthLayout: depthLayout)
    }
}
