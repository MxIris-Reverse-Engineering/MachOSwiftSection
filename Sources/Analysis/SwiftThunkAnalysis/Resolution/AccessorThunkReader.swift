import Foundation
import FoundationToolbox
import MachOKit
@_spi(Internals) import MachOAddressResolution
import MachOFoundation
import MachOSwiftSection
import Demangling
@_spi(Internals) import SwiftInspection

@Loggable(.fileprivate, subsystem: "com.machoswiftsection.swift-thunk-analysis", category: "AccessorThunkReader")
fileprivate protocol AccessorThunkReadingLogging {}

/// One underlying type a thunk yields, with the condition under which it does.
public struct ResolvedUnderlyingType: Sendable {
    public let condition: ThunkCandidate.Condition
    public let typeNode: Node

    public init(condition: ThunkCandidate.Condition, typeNode: Node) {
        self.condition = condition
        self.typeNode = typeNode
    }
}

/// Everything readable about one accessor thunk.
public struct ResolvedAccessorThunk: Sendable {
    public let availabilityCheck: PlatformAvailabilityCheck?
    public let underlyingTypes: [ResolvedUnderlyingType]
    public let limitations: [ThunkAnalysisLimitation]

    public init(
        availabilityCheck: PlatformAvailabilityCheck?,
        underlyingTypes: [ResolvedUnderlyingType],
        limitations: [ThunkAnalysisLimitation]
    ) {
        self.availabilityCheck = availabilityCheck
        self.underlyingTypes = underlyingTypes
        self.limitations = limitations
    }
}

/// Reads a metadata accessor thunk without executing it.
public enum AccessorThunkReader: AccessorThunkReadingLogging {
    /// How many bytes to read before disassembling.
    ///
    /// Generous relative to the ~14-instruction lookup thunks measured,
    /// because a type-construction thunk runs to some ninety instructions
    /// and the function-boundary rule needs to see past a forward branch to
    /// decide where the function ends; the decoder's own instruction cap is
    /// the real bound.
    private static let machineCodeWindowSize = 1024

    /// Resolves the underlying types the thunk at `thunkOffset` yields.
    ///
    /// `thunkOffset` is the offset a kind-9 `accessorFunctionReference` node
    /// carries — which for a shared-cache image is *not* a file offset; see
    /// ``ImageAddressSpace``. `ownerLayout` describes the generic parameters
    /// of the declaration the thunk belongs to, so an argument the thunk reads
    /// out of its buffer can be named as that parameter. `searchPaths` says
    /// where the images a standalone file's thunk calls into by GOT bind may
    /// be found (see ``MachOThunkEnvironment``); `nil` infers them from where
    /// `machO` sits on disk and adds the host's shared cache.
    public static func read(
        thunkAtOffset thunkOffset: Int,
        in machO: MachOFile,
        ownerLayout: AccessorThunkOwnerLayout = .unknown,
        searchPaths: [DependencySearchPath]? = nil
    ) throws -> ResolvedAccessorThunk {
        let environment = MachOThunkEnvironment(machO: machO, searchPaths: searchPaths)
        let addressSpace = environment.addressSpace
        guard let thunkAddress = addressSpace.address(forOffset: thunkOffset) else {
            return ResolvedAccessorThunk(availabilityCheck: nil, underlyingTypes: [], limitations: [.noRecognizedShape])
        }

        let machineCode = Data(try machO.readElements(offset: thunkOffset, numberOfElements: machineCodeWindowSize) as [UInt8])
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
        let nodeBuilder = ThunkTypeNodeBuilder(machO: machO, environment: environment, ownerLayout: ownerLayout)

        let resolved = resolve(program) { reference in
            typeNode(for: reference, nodeBuilder: nodeBuilder, addressSpace: addressSpace, in: machO)
        }
        var limitations = resolved.limitations
        // A bind no search path could place is worth naming: it is the one
        // fact that tells a maintainer which image was missing.
        for bindName in environment.unlocatedBindNames {
            let limitation = ThunkAnalysisLimitation.calleeInUnlocatedImage(bindName: bindName)
            if !limitations.contains(limitation) { limitations.append(limitation) }
        }
        return ResolvedAccessorThunk(
            availabilityCheck: resolved.availabilityCheck,
            underlyingTypes: resolved.underlyingTypes,
            limitations: limitations
        )
    }

    /// Names the candidates of an analyzed thunk, and answers nothing for a
    /// thunk with a version check unless every arm of it was named.
    ///
    /// An arm the analyzer could not read contributes no candidate, and one
    /// whose type cannot be named is dropped here, so a version-checked
    /// thunk can be left with a single candidate. Presented alone, that
    /// candidate prints as the thunk's one, unconditional type — and nothing
    /// says whether it is the type the current platform gets or the one an
    /// older system falls back to (Eudic's `DictDownloadView.Body` printed
    /// the pre-macOS 13 type that way before its satisfied arm became
    /// readable). So the whole thunk answers empty and stays a placeholder;
    /// the limitations still say why. A thunk without a version check has
    /// one answer and keeps it.
    ///
    /// Every path that produces a candidate — the evaluator's result, the
    /// single-lookup fallback — goes through this, so none of them can
    /// bypass the rule. Separate from ``read(thunkAtOffset:in:ownerLayout:searchPaths:)``
    /// so the rule can be driven with a synthesized program and a tabled
    /// naming function.
    static func resolve(
        _ program: AccessorThunkProgram,
        namingCandidateWith nameReference: (ThunkCandidate.Reference) -> Node?
    ) -> ResolvedAccessorThunk {
        var underlyingTypes: [ResolvedUnderlyingType] = []
        var limitations = program.limitations
        for candidate in program.candidates {
            guard let typeNode = nameReference(candidate.reference) else {
                limitations.append(.selectionNotRecognized)
                continue
            }
            underlyingTypes.append(ResolvedUnderlyingType(condition: candidate.condition, typeNode: typeNode))
        }

        // The check's arguments can fail to read (`availabilityCheck` is
        // `nil` for a negative one) while the arms are still told apart, so
        // a conditional candidate counts as a version check too.
        let hasVersionCheck = program.availabilityCheck != nil
            || program.candidates.contains { $0.condition != .unconditional }
        let namedConditions = Set(underlyingTypes.map(\.condition))
        let readsEveryArm = namedConditions.contains(.availabilitySatisfied) && namedConditions.contains(.availabilityNotSatisfied)
        if hasVersionCheck, !underlyingTypes.isEmpty, !readsEveryArm {
            #log(.info, "a version-checked thunk had only some of its arms read; it is left unnamed")
            underlyingTypes = []
            if limitations.isEmpty { limitations.append(.selectionNotRecognized) }
        }
        return ResolvedAccessorThunk(
            availabilityCheck: program.availabilityCheck,
            underlyingTypes: underlyingTypes,
            limitations: limitations
        )
    }

    // MARK: - Naming a candidate

    private static func typeNode(
        for reference: ThunkCandidate.Reference,
        nodeBuilder: ThunkTypeNodeBuilder,
        addressSpace: ImageAddressSpace,
        in machO: MachOFile
    ) -> Node? {
        switch reference {
        case .metadata(let address):
            return MetadataNaming.typeNode(forMetadataAt: address, addressSpace: addressSpace, in: machO, owningImage: nodeBuilder.environment.foreignCacheImage(holding:))
        case .metadataAccessor(let address):
            // An accessor carries no symbol in a stripped image, so the way
            // back to a name is the descriptor that points *at* it.
            guard let offset = addressSpace.offset(forAddress: address),
                  let descriptorOffset = MetadataAccessorIndex.index(for: machO).descriptorOffset(forAccessorOffset: offset)
            else { return nil }
            do {
                let descriptor: ContextDescriptorWrapper = try ContextDescriptorWrapper.resolve(at: descriptorOffset, in: machO.context)
                // This reading names the accessor alone, without the
                // arguments it was called with, so it is only right for a
                // type that takes none. A generic descriptor's unbound tree
                // would print as `_TaskValueModifier2A` once the owner's
                // parameters are substituted into it — a real-looking, wrong
                // type (measured on iOS 26.5 simulator SwiftUI).
                if let genericContext = try descriptor.genericContext(in: machO.context), !genericContext.parameters.isEmpty {
                    #log(.info, "the accessor at offset \(offset, privacy: .public) belongs to a generic type; its arguments were not read, so it is not named")
                    return nil
                }
                return try SymbolicDemangler.demangleContext(for: descriptor, in: machO.context)
            } catch {
                #log(.info, "could not name the accessor at offset \(offset, privacy: .public): \(String(describing: error), privacy: .public)")
                return nil
            }
        case .constructed(let expression):
            return nodeBuilder.typeNode(for: expression)
        }
    }
}
