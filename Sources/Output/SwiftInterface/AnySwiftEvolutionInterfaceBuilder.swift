import Foundation
import SwiftDeclaration
@_spi(Support) import SwiftIndexing
import SwiftDeclarationRendering
import SwiftDiffing
import MachOSwiftSection
import Semantic
import SwiftStdlibToolbox
import SwiftSymbols
import SwiftSectionUtilities

/// Renders one module's ABI across N ≥ 2 ordered binary versions as a single
/// **union interface with lifecycle annotations** — the N-way, human-readable
/// counterpart of `swift-section evolution`'s lineage report, and the
/// evolution analogue of the `SwiftDiffableInterfaceBuilder` +
/// `SwiftDiffableInterfaceRenderer` pair.
///
/// Every declaration that ever existed on the axis renders exactly once, from
/// the last version that has it; declarations that changed carry a trailing
/// `// [●●○] removed in 26.0`-style annotation (presence bitmap + event
/// phrases, legend in the file header), and declarations present throughout
/// with no changes carry none. Annotation facts come from `ABIEvolutionBuilder`
/// over the same frozen snapshots the lineage report uses, so the two views
/// cannot disagree.
///
/// Usage: construct with N binaries (oldest first) and their axis labels,
/// `try await prepare()`, then `printAnnotatedInterface()`. All inputs must be
/// live binaries — a persisted snapshot carries no renderable interface.
///
/// This is the **type-erased** builder: each version's reader type is erased
/// at construction, so the version count is a runtime value — the form the
/// CLI and any host letting the user pick an arbitrary set of versions need
/// (a parameter pack's arity is fixed at compile time and cannot express
/// runtime-N). When the version list IS known at compile time, prefer the
/// pack-generic ``SwiftEvolutionInterfaceBuilder``, which carries the reader
/// types in its signature and delegates here.
public final class AnySwiftEvolutionInterfaceBuilder: Sendable {
    /// Oldest → newest, index-aligned with `labels`.
    private let versionUnits: [any InterfaceVersionRendering]

    /// Whether every version is a group of images (evolution proposal
    /// `image-group-evolution`), built by
    /// ``init(configuration:eventHandlers:eventHandlersPerVersion:imageGroups:labels:availabilityAnnotationPlatform:)``.
    private let comparesImageGroups: Bool

    /// The version-axis labels, oldest first (e.g. `["17.0", "18.0", "26.0"]`).
    public let labels: [String]

    /// The `@available` platform spelling (`"iOS"`, `"macOS"`, …) for genuine
    /// availability attributes above declarations whose lifecycle is fully
    /// expressible as one attribute (evolution proposal
    /// draft-evolution-interface-available-annotations); `nil` — the default —
    /// disables them and keeps output byte-identical to the pre-attribute
    /// builder. Inexpressible lifecycles (disappeared-and-returned shapes,
    /// non-version labels, modified-only histories) never emit an attribute;
    /// the bitmap comment stays the carrier of the full truth either way.
    public let availabilityAnnotationPlatform: String?

    @Mutex
    private var preparedEvolution: ABIEvolution? = nil

    /// How the containers of `preparedEvolution` were matched where a version
    /// does not record its `where` clauses, for the renderer to match them
    /// alike.
    @Mutex
    private var preparedKeyAlignment: ContainerKeyAlignment? = nil

    /// Homogeneous construction: N versions of the same reader type, count
    /// decided at runtime.
    ///
    /// `eventHandlers` are shared by every version; `eventHandlersPerVersion`
    /// adds handlers built for one version (index and label), so a host can
    /// attribute the diagnostics of concurrently prepared versions — the CLI
    /// attaches a `ConsoleEventHandler(label:)` per version through it.
    /// Handler invocation is serialized process-wide by the dispatcher, so a
    /// shared handler is never called concurrently.
    ///
    /// - Throws: `ABIEvolutionError.fewerThanTwoVersions` /
    ///   `.labelCountMismatch` on invalid input shapes.
    public init<MachO: MachOFieldLayoutRenderable>(
        configuration: SwiftDeclarationIndexConfiguration = .init(),
        eventHandlers: [any SwiftIndexEvents.Handler] = [],
        eventHandlersPerVersion: ((_ versionIndex: Int, _ label: String) -> [any SwiftIndexEvents.Handler])? = nil,
        versions: [MachO],
        labels: [String],
        availabilityAnnotationPlatform: String? = nil
    ) throws {
        try Self.validate(versionCount: versions.count, labelCount: labels.count)
        self.versionUnits = versions.enumerated().map { versionIndex, machO in
            InterfaceVersionUnit(
                configuration: configuration,
                eventHandlers: eventHandlers + (eventHandlersPerVersion?(versionIndex, labels[versionIndex]) ?? []),
                machO: machO
            )
        }
        self.labels = labels
        self.availabilityAnnotationPlatform = availabilityAnnotationPlatform
        self.comparesImageGroups = false
    }

    /// Construction over versions made up of groups of images (evolution
    /// proposal `image-group-evolution`) — a module Apple split across
    /// images, such as SwiftUI and SwiftUICore. Each inner array is one
    /// version's images in the group's order, the primary image first.
    ///
    /// The images of a version render as one interface: every declaration
    /// through the image that indexed it, a plain extension one image
    /// declares on a type another image defines inside that type's body. The
    /// annotations come from `ABIEvolutionBuilder.evolution(ofImageGroups:versions:)`:
    /// a declaration that moved between images reads `moved in 15.0:
    /// SwiftUI → SwiftUICore`, and the legend names each image with the
    /// versions holding it.
    ///
    /// - Throws: `ABIEvolutionError.fewerThanTwoVersions` /
    ///   `.labelCountMismatch` on invalid input shapes.
    public init<MachO: MachOFieldLayoutRenderable>(
        configuration: SwiftDeclarationIndexConfiguration = .init(),
        eventHandlers: [any SwiftIndexEvents.Handler] = [],
        eventHandlersPerVersion: ((_ versionIndex: Int, _ label: String) -> [any SwiftIndexEvents.Handler])? = nil,
        imageGroups: [[SwiftEvolutionInterfaceImage<MachO>]],
        labels: [String],
        availabilityAnnotationPlatform: String? = nil
    ) throws {
        try Self.validate(versionCount: imageGroups.count, labelCount: labels.count)
        self.versionUnits = imageGroups.enumerated().map { versionIndex, images in
            InterfaceVersionGroupUnit(
                configuration: configuration,
                eventHandlers: eventHandlers + (eventHandlersPerVersion?(versionIndex, labels[versionIndex]) ?? []),
                images: images.map { (imageName: $0.imageName, machO: $0.machO) }
            )
        }
        self.labels = labels
        self.availabilityAnnotationPlatform = availabilityAnnotationPlatform
        self.comparesImageGroups = true
    }

    /// Heterogeneous construction: each version brings its own reader type.
    /// Packs in *function* position need no runtime-availability gate (unlike
    /// packs in a type's generic parameter list), so this initializer is
    /// available everywhere the package deploys.
    public init<each Reader: MachOFieldLayoutRenderable>(
        configuration: SwiftDeclarationIndexConfiguration = .init(),
        eventHandlers: [any SwiftIndexEvents.Handler] = [],
        versions: repeat each Reader,
        labels: [String],
        availabilityAnnotationPlatform: String? = nil
    ) throws {
        var units: [any InterfaceVersionRendering] = []
        for machO in repeat each versions {
            units.append(InterfaceVersionUnit(configuration: configuration, eventHandlers: eventHandlers, machO: machO))
        }
        try Self.validate(versionCount: units.count, labelCount: labels.count)
        self.versionUnits = units
        self.labels = labels
        self.availabilityAnnotationPlatform = availabilityAnnotationPlatform
        self.comparesImageGroups = false
    }

    private static func validate(versionCount: Int, labelCount: Int) throws {
        guard versionCount >= 2 else {
            throw ABIEvolutionError.fewerThanTwoVersions(versionCount: versionCount)
        }
        guard labelCount == versionCount else {
            throw ABIEvolutionError.labelCountMismatch(labelCount: labelCount, versionCount: versionCount)
        }
    }

    // MARK: - Preparation

    /// Indexes every version (full member indexing included), freezes each
    /// into a snapshot, and builds the `ABIEvolution` annotation matrix. Must
    /// complete before any rendering entry point.
    ///
    /// Versions index **concurrently**, at most `maximumConcurrentPreparations`
    /// at a time (evolution proposal
    /// `large-stack-executor-and-cross-version-parallelism`): each version is
    /// a different file whose caches key on its own UUID and whose descriptor
    /// reads go through a memory mapping, so versions never share mutable
    /// state — three archived SwiftUI caches prepared in parallel measured
    /// about 2× over serial. The window defaults to the processor count and
    /// never exceeds it usefully: a preparation occupies its thread, and the
    /// executor's per-class worker count is the processor count. Pass 1 for
    /// the serial order (oldest first). Values below 1 count as 1. The
    /// result is independent of the window; only event delivery interleaves
    /// across concurrently indexed versions.
    ///
    /// Runs on the demangler's large-stack task executor
    /// (`LargeStackTaskExecution.run`); the per-version child tasks inherit
    /// it.
    public func prepare(maximumConcurrentPreparations: Int = ProcessInfo.processInfo.activeProcessorCount) async throws {
        try await LargeStackTaskExecution.run {
            _ = try await versionUnits.concurrentMap(maximumConcurrency: maximumConcurrentPreparations) { versionUnit in
                try await versionUnit.prepare()
            }
            let versionDescriptors = labels.map { ABIVersionDescriptor(label: $0) }
            let imageSnapshots = versionUnits.map { $0.imageSnapshots() }
            preparedKeyAlignment = ContainerKeyAlignment(of: imageSnapshots.map { $0.map(\.snapshot) })
            if comparesImageGroups {
                preparedEvolution = try ABIEvolutionBuilder().evolution(ofImageGroups: imageSnapshots, versions: versionDescriptors)
            } else {
                // A version of one image freezes into exactly one snapshot.
                preparedEvolution = try ABIEvolutionBuilder().evolution(of: imageSnapshots.flatMap { $0.map(\.snapshot) }, versions: versionDescriptors)
            }
        }
    }

    /// The evolution built by `prepare()` — the same value the lineage report
    /// and JSON paths consume, exposed so a host can reuse it directly (CI
    /// verdicts via `hasBreakingChange`, warnings display). `nil` until
    /// `prepare()` completes.
    public var evolution: ABIEvolution? { preparedEvolution }

    // MARK: - Rendering

    /// The full annotated union interface: legend header, every declaration
    /// block, and a warnings tail when the evolution carries diagnostics.
    ///
    /// - Throws: ``SwiftEvolutionInterfaceBuilderError/notPrepared`` when
    ///   called before `prepare()`.
    public func printAnnotatedInterface() async throws -> SemanticString {
        let evolution = try requirePrepared()
        return await LargeStackTaskExecution.run {
            let blocks = await makeRenderer(for: evolution).annotatedBlocks()
            return EvolutionMarking.renderInterface(
                blocks: blocks,
                evolution: evolution,
                availabilityAnnotationPlatform: availabilityAnnotationPlatform
            )
        }
    }

    /// The structured line stream behind ``printAnnotatedInterface()``: the
    /// outer array is the top-level declaration blocks in render order, each
    /// inner array one block's lines with their lifecycle annotations still
    /// data (not text). For hosts that render the evolution themselves
    /// (custom coloring, folding) — the evolution analogue of the two-sided
    /// renderer's `annotatedDiffBlocks()`.
    @_spi(Support)
    public func annotatedBlocks() async throws -> [[EvolutionLine]] {
        let evolution = try requirePrepared()
        return await LargeStackTaskExecution.run {
            await makeRenderer(for: evolution).annotatedBlocks()
        }
    }

    private func makeRenderer(for evolution: ABIEvolution) -> SwiftEvolutionInterfaceRenderer {
        SwiftEvolutionInterfaceRenderer(
            versions: versionUnits,
            annotations: EvolutionAnnotationIndex(evolution: evolution),
            versionDescriptors: evolution.versions,
            availabilityAnnotationPlatform: availabilityAnnotationPlatform,
            keyAlignment: preparedKeyAlignment
        )
    }

    private func requirePrepared() throws -> ABIEvolution {
        guard let evolution = preparedEvolution else {
            throw SwiftEvolutionInterfaceBuilderError.notPrepared
        }
        return evolution
    }
}

/// Usage-contract failures of the evolution interface builders. (Input-shape
/// failures throw `ABIEvolutionError` from the initializers instead, shared
/// with `ABIEvolutionBuilder`.)
public enum SwiftEvolutionInterfaceBuilderError: Swift.Error, Equatable, CustomStringConvertible {
    /// A rendering entry point ran before `prepare()` completed.
    case notPrepared

    public var description: String {
        switch self {
        case .notPrepared:
            return "SwiftEvolutionInterfaceBuilder needs prepare() to complete before rendering."
        }
    }
}

/// One image of a version made up of a group of images (evolution proposal
/// `image-group-evolution`), for
/// ``AnySwiftEvolutionInterfaceBuilder/init(configuration:eventHandlers:eventHandlersPerVersion:imageGroups:labels:availabilityAnnotationPlatform:)``:
/// the name the image goes by on the axis (`SwiftUICore`) and its reader.
public struct SwiftEvolutionInterfaceImage<MachO: MachOFieldLayoutRenderable> {
    public let imageName: String
    public let machO: MachO

    public init(imageName: String, machO: MachO) {
        self.imageName = imageName
        self.machO = machO
    }
}

extension SwiftEvolutionInterfaceImage: Sendable where MachO: Sendable {}
