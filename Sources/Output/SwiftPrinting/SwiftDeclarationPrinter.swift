import Foundation
import SwiftDeclaration
import SwiftAttributeInference
import MachOSwiftSection
import MemberwiseInit
import OrderedCollections
import SwiftDeclarationRendering
import Demangling
import Semantic
import SwiftStdlibToolbox
import MachOKit
import Dependencies
import SwiftSectionUtilities
@_spi(Internals) import SwiftSymbols
@_spi(Internals) import MachOCaches
@_spi(Internals) import SwiftInspection
import SwiftObjCInterop

@_spi(Support)
public final class SwiftDeclarationPrinter<MachO: MachOFieldLayoutRenderable>: Sendable {
    public let machO: MachO

    @Mutex
    public private(set) var configuration: SwiftDeclarationPrintConfiguration = .init()

    /// This printer's verdict on the ObjC member recovery's NAME-only
    /// evidence tier, which the index always records and no consumer has to
    /// act on. Every member read of `override` / `class` / `final` / `@objc`
    /// goes through `resolvedObjCMemberFacts(trustingSelectorNameEvidence:)`
    /// with this, so the whole keyword set moves together.
    var trustsSelectorNameEvidence: Bool {
        configuration.infersObjCOverridesFromSelectorNames
    }

    /// Resolvers binned per role at registration time (`addTypeNameResolver`),
    /// so each delegate query walks only the resolvers that can answer it and
    /// the print path never runs a conformance cast.
    private struct TypeNameResolverRegistry: Sendable {
        var moduleNameResolvers: [any ModuleNameResolving] = []
        var cImportedNameResolvers: [any CImportedNameResolving] = []
        var movedTypeModuleResolvers: [any MovedTypeModuleResolving] = []
        var opaqueTypeResolvers: [any OpaqueTypeResolving] = []
    }

    @Mutex
    private var typeNameResolverRegistry: TypeNameResolverRegistry = .init()

    /// The in-image non-exported declaration names the exported-only filter
    /// consults for `extension` targets — installed by
    /// `installExportFilterScope(types:protocols:)`, consulted only while
    /// `configuration.printExportedDeclarationsOnly` or
    /// `configuration.marksOptionalContent` is set.
    @Mutex
    var exportFilterScope: ExportFilterScope = .empty

    /// `package` so in-package renderers that drive this printer — notably
    /// ``SwiftDiffableInterfaceRenderer`` — report their own degradations into
    /// the same sinks rather than inventing a second reporting channel.
    ///
    /// Injectable for the same reason: a renderer that already owns an indexer's
    /// dispatcher passes it straight in, so one set of handlers covers indexing
    /// and printing alike.
    package let eventDispatcher: SwiftIndexEvents.Dispatcher

    @Mutex
    var typeDemangleResolver: DemangleResolver = .using(options: .default)

    /// Memoized static field-layout provider for the offline (`MachOFile`) path,
    /// built once on first use — only when the reader is a `MachOFile` and a
    /// layout-bearing flag is on. `.computed(nil)` records "no provider", so the
    /// (relatively expensive) dependency-closure build is attempted at most once
    /// per set of inputs it was built from.
    @Mutex
    private var memoizedStaticFieldLayoutProvider: StaticFieldLayoutProviderState = .uncomputed

    private enum StaticFieldLayoutProviderState: Sendable {
        case uncomputed
        case computed((any StaticFieldLayoutProvider)?, builtFrom: StaticFieldLayoutProviderInputs)
    }

    /// The part of a configuration the static field-layout provider is built
    /// from, and nothing else: whether any flag needs a provider at all, and
    /// the dependency resolution it lays types out over.
    ///
    /// `updateConfiguration(_:)` keeps the memoized provider while these stay
    /// equal. Hosts hand the printer a configuration before every print —
    /// RuntimeViewer does, mostly an unchanged one — and over the default
    /// resolution every rebuild opens a new dependency closure, whose first
    /// lookup in a dyld cache reads that cache's image directory and whose
    /// image universe indexes every dependency's types again from scratch.
    private struct StaticFieldLayoutProviderInputs: Equatable, Sendable {
        /// The resolution a provider is built over, or `nil` when no flag of
        /// the configuration needs one.
        let requiredDependencyResolution: StaticLayoutDependencyResolution?

        init(_ configuration: SwiftDeclarationPrintConfiguration) {
            let needsProvider = configuration.marksOptionalContent
                || configuration.printFieldOffset
                || configuration.printTypeLayout
                || configuration.printEnumLayout
                || configuration.printExpandedFieldOffsets
            requiredDependencyResolution = needsProvider ? configuration.staticLayoutDependencyResolution : nil
        }
    }

    /// What names the source files of private declarations; see
    /// `setPrivateDeclarationSourceFileProvider(_:)`.
    @Mutex
    private var privateDeclarationSourceFileProvider: (any PrivateDeclarationSourceFileProviding)? = nil

    /// Memoized `__swift5_builtin` lookup behind `rawLayoutBuiltinStorage(of:)`
    /// (`SwiftDeclarationPrinter+RawLayoutBuiltinStorage.swift`), built once
    /// on first use with the same double-checked pattern as the layout
    /// provider above.
    @Mutex
    private var memoizedRawLayoutBuiltinStorage: RawLayoutBuiltinStorageState = .uncomputed

    private enum RawLayoutBuiltinStorageState: Sendable {
        case uncomputed
        case computed([SwiftDeclaration.TypeName: RawLayoutBuiltinStorage])
    }

    /// The Swift names this image's own C-imported type descriptors give
    /// (`CImportedTypeSwiftNameTable`), built once on first use. It depends
    /// on the image alone, so no configuration change rebuilds it.
    @Mutex
    private var memoizedCImportedTypeSwiftNames: CImportedTypeSwiftNameTable? = nil

    func cImportedTypeSwiftNames() -> CImportedTypeSwiftNameTable {
        if let table = memoizedCImportedTypeSwiftNames {
            return table
        }
        return _memoizedCImportedTypeSwiftNames.withLock { memoizedTable in
            if let table = memoizedTable {
                return table
            }
            let typeContextDescriptors = (try? machO.swift.typeContextDescriptors) ?? []
            let table = CImportedTypeSwiftNameTable(typeContextDescriptors: typeContextDescriptors, in: machO.context)
            memoizedTable = table
            return table
        }
    }

    func rawLayoutBuiltinStorageByTypeName() -> [SwiftDeclaration.TypeName: RawLayoutBuiltinStorage] {
        if case .computed(let storage) = memoizedRawLayoutBuiltinStorage {
            return storage
        }
        return _memoizedRawLayoutBuiltinStorage.withLock { state in
            if case .computed(let storage) = state {
                return storage
            }
            let storage = computeRawLayoutBuiltinStorageByTypeName()
            state = .computed(storage)
            return storage
        }
    }

    /// Builds (once) and returns the offline field-layout provider for the
    /// current configuration, or `nil` for the in-process (`MachOImage`) path or
    /// when no layout-bearing flag is set.
    ///
    /// Fast path reads the synthesized `@Mutex` getter (one `withLock`); when the
    /// state is still `.uncomputed`, the slow path takes the underlying `Mutex`
    /// directly via `_memoizedStaticFieldLayoutProvider.withLock` and runs a
    /// double-checked compute-and-install inside one critical section, so the
    /// (relatively expensive) dependency-closure build cannot race or duplicate
    /// even when the printer is shared across concurrent renders.
    ///
    /// The configuration is read inside that critical section, which is also
    /// where `updateConfiguration(_:)` replaces it: a provider is therefore
    /// always recorded with the inputs of the configuration it was built from.
    func staticFieldLayoutProvider() -> (any StaticFieldLayoutProvider)? {
        if case .computed(let provider, _) = memoizedStaticFieldLayoutProvider {
            return provider
        }
        return _memoizedStaticFieldLayoutProvider.withLock { state in
            if case .computed(let provider, _) = state {
                return provider
            }
            let inputs = StaticFieldLayoutProviderInputs(self.configuration)
            // Reader-type-dispatched (no runtime cast): only `MachOFile` builds a
            // provider; `MachOImage` returns nil.
            let provider = inputs.requiredDependencyResolution.flatMap { resolution in
                MachO.makeStaticFieldLayoutProvider(machO: machO, resolution: resolution)
            }
            state = .computed(provider, builtFrom: inputs)
            return provider
        }
    }

    public init(configuration: SwiftDeclarationPrintConfiguration = .init(), eventHandlers: [any SwiftIndexEvents.Handler] = [], in machO: MachO) {
        self.machO = machO
        // Before `configuration`: that property is `@Mutex`-wrapped with a
        // default, so assigning it counts as using `self`, which is only legal
        // once every stored property is initialized.
        self.eventDispatcher = .init()
        self.configuration = configuration
        eventDispatcher.addHandlers(eventHandlers)
        self.typeDemangleResolver = .using { [weak self] node in
            if let self {
                var printer = SemanticTypeNodePrinter(delegate: self)
                try await printer.printRoot(node)
            }
        }
    }

    /// Builds a printer that reports into an existing dispatcher.
    ///
    /// For a caller that already owns one — ``SwiftDiffableInterfaceRenderer``
    /// shares its indexer's — so indexing and printing land in one set of sinks
    /// and the host attaches handlers once. `Handler` is not `Sendable`, so
    /// passing the dispatcher is also the only way to carry sinks across a
    /// `Sendable` boundary.
    package init(configuration: SwiftDeclarationPrintConfiguration = .init(), eventDispatcher: SwiftIndexEvents.Dispatcher, in machO: MachO) {
        self.machO = machO
        self.eventDispatcher = eventDispatcher
        self.configuration = configuration
        self.typeDemangleResolver = .using { [weak self] node in
            if let self {
                var printer = SemanticTypeNodePrinter(delegate: self)
                try await printer.printRoot(node)
            }
        }
    }

    public func updateConfiguration(_ configuration: SwiftDeclarationPrintConfiguration) {
        let inputs = StaticFieldLayoutProviderInputs(configuration)
        _memoizedStaticFieldLayoutProvider.withLock { state in
            self.configuration = configuration
            // A provider built from other inputs — a layout flag turning the
            // need on or off, another dependency resolution — is dropped, so
            // the next `staticFieldLayoutProvider()` call builds one from the
            // new configuration. One built from the same inputs is the
            // provider the new configuration would build, and is kept.
            if case .computed(_, let builtFrom) = state, builtFrom != inputs {
                state = .uncomputed
            }
        }
    }

    public func addTypeNameResolver(_ resolver: any TypeNameResolving) {
        _typeNameResolverRegistry.withLock { registry in
            var matchedAnyRole = false
            if let moduleNameResolver = resolver as? any ModuleNameResolving {
                registry.moduleNameResolvers.append(moduleNameResolver)
                matchedAnyRole = true
            }
            if let cImportedNameResolver = resolver as? any CImportedNameResolving {
                registry.cImportedNameResolvers.append(cImportedNameResolver)
                matchedAnyRole = true
            }
            if let movedTypeModuleResolver = resolver as? any MovedTypeModuleResolving {
                registry.movedTypeModuleResolvers.append(movedTypeModuleResolver)
                matchedAnyRole = true
            }
            if let opaqueTypeResolver = resolver as? any OpaqueTypeResolving {
                registry.opaqueTypeResolvers.append(opaqueTypeResolver)
                matchedAnyRole = true
            }
            assert(matchedAnyRole, "resolver conforms to no role protocol and would never be consulted")
        }
    }

    public func removeAllTypeNameResolvers() {
        typeNameResolverRegistry = .init()
    }

    /// Prints every declaration whose name reads a private discriminator the
    /// declaration it is printed inside does not under a comment naming the
    /// source file `provider` recovers for the discriminator, or saying it
    /// could not be recovered (evolution proposal
    /// `private-declaration-source-files`); `nil` stops it.
    ///
    /// The provider is asked once for every private declaration printed:
    /// search the whole image before the first print.
    public func setPrivateDeclarationSourceFileProvider(_ provider: (any PrivateDeclarationSourceFileProviding)?) {
        privateDeclarationSourceFileProvider = provider
    }

    /// The source-file comments of a declaration named `nodes`, printed
    /// inside the declaration named `enclosingNodes` (evolution proposal
    /// `private-declaration-source-files`), one per line; each call site lays
    /// them out. None without a provider, and the nodes are only worked out
    /// with one.
    package func privateDeclarationSourceFileComments(for nodes: @autoclosure () -> [any DemanglingNode], enclosedBy enclosingNodes: @autoclosure () -> [any DemanglingNode] = []) -> [StructuredComment] {
        guard let privateDeclarationSourceFileProvider else { return [] }
        return PrivateDeclarationSourceFileComments.comments(for: nodes(), enclosedBy: enclosingNodes(), provider: privateDeclarationSourceFileProvider)
    }

    /// The names a definition prints in its header: a conformance
    /// extension's protocol as well as the extended type. What its members'
    /// source-file comments leave out.
    private func headerNameNodes(of definition: some Definition) -> [any DemanglingNode] {
        switch definition {
        case let typeDefinition as TypeDefinition:
            [typeDefinition.typeName.node]
        case let protocolDefinition as ProtocolDefinition:
            [protocolDefinition.protocolName.node]
        case let extensionDefinition as ExtensionDefinition:
            [extensionDefinition.extensionName.node] + (extensionDefinition.conformingProtocolName.map { [$0.node] } ?? [])
        default:
            []
        }
    }

    /// Exported-only gate (evolution proposal `exported-only-interface`):
    /// a type whose descriptor provably is not exported renders as NOTHING —
    /// an empty result every enclosing `BlockList` / `NestedDeclaration`
    /// skips without a stray break. Ruled before the start event, so a
    /// filtered definition leaves no unpaired `definitionPrintStarted`.
    /// When marking, it prints as usual, visible only while the filter is
    /// off (evolution proposal `exported-only-marking-mode`).
    ///
    /// The four per-definition entries (`printTypeDefinition` /
    /// `printProtocolDefinition` / `printExtensionDefinition` /
    /// `printDefinition`) run on the demangler's large-stack task executor
    /// (`LargeStackTaskExecution.run`, evolution proposal
    /// `large-stack-executor-and-cross-version-parallelism`): a host printing
    /// one declaration at a time — RuntimeViewer's per-type export bypasses
    /// `printRoot` — gets inline demangling too. Reached from `printRoot` or
    /// from a parent's nested-children loop the task is already on the
    /// executor and the wrap is a no-op.
    public func printTypeDefinition(_ typeDefinition: TypeDefinition, level: Int = 1, displayParentName: Bool = false) async throws -> SemanticString {
        guard let visibility = exportFilterVisibility(excluded: isExcludedByExportFilter(typeDefinition)) else { return SemanticString() }
        return try await LargeStackTaskExecution.run {
            try await printIncludedTypeDefinition(typeDefinition, level: level, displayParentName: displayParentName)
        }.visible(under: visibility)
    }

    @SemanticStringBuilder
    private func printIncludedTypeDefinition(_ typeDefinition: TypeDefinition, level: Int, displayParentName: Bool) async throws -> SemanticString {
        let printingContext = SwiftIndexEvents.PrintingContext(name: typeDefinition.typeName.name, kind: .type)
        eventDispatcher.dispatch(.definitionPrintStarted(context: printingContext))

        try typeDefinition.index(in: machO)

        // A local type's declaration says which function or closure declares
        // it: the name the declaration prints under is the bare declared one,
        // which two methods' local types can share (evolution proposal
        // `local-type-context-names`).
        if let localTypeComment = localTypeDeclarationComment(for: typeDefinition.typeName) {
            Indent(level: level - 1)
            comment(localTypeComment, as: .note)
            BreakLine()
        }

        // The files its private declarations come from (evolution proposal
        // `private-declaration-source-files`), leaving out its parent's: a
        // type nested in a private type is declared in that type's file. The
        // parent, not the name's own context — a local type's is the function
        // declaring it, which prints nowhere above it. And the parent at any
        // level: a nested definition printed on its own must read as the one
        // taken out of its parent's print (`marksNestedDefinitions`).
        for sourceFileComment in privateDeclarationSourceFileComments(for: [typeDefinition.typeName.node], enclosedBy: typeDefinition.parent.map { [$0.typeName.node] } ?? []) {
            Indent(level: level - 1)
            comment(sourceFileComment, as: .privateDeclarationSource)
            BreakLine()
        }

        // Type-level attributes, inferred for this print and kept local:
        // printing writes nothing to a definition, which is what lets several
        // tasks print one at once (evolution proposal
        // `concurrent-definition-printing`).
        let attributes = TypeAttributeInferrer().infer(for: typeDefinition)

        // Emit type-level attributes, each on its own line before the declaration
        for attribute in attributes {
            Indent(level: level - 1)
            Keyword(attribute.keyword)
            // `@objc(NSColorModel)`: the runtime name a renamed class carries
            // (evolution proposal `objc-custom-class-name`).
            if let argument = typeDefinition.attributeArgument(for: attribute) {
                Standard("(\(argument))")
            }
            BreakLine()
        }

        // `@Observation.Observable`, where the folded form stands for what the
        // macro generated (evolution proposal `observable-macro-folding`).
        if typeDefinition.observableMacroExpansion != nil, let foldedVisibility = foldedMacroVisibility() {
            try await VisibilityRegion(foldedVisibility) {
                Indent(level: level - 1)
                try await attachedMacroAttribute(.observable, level: level)
                BreakLine()
            }
        }

        // `@_rawLayout(like: T)`: a Swift 6.4 compiler records the like type
        // as an artificial `_rawLayout` field so offline tools can size the
        // struct. The source attribute is what it stands for, so print that;
        // `movesAsLike` leaves no trace in the binary and is not guessed.
        if let rawLayoutStorageField = typeDefinition.fields.first(where: \.isRawLayoutStorage) {
            Indent(level: level - 1)
            Standard("@_rawLayout(like: ")
            try await printThrowingType(rawLayoutStorageField.typeNode.materialize(), isProtocol: false, level: level)
            Standard(")")
            BreakLine()
        } else if let rawLayoutBuiltinStorage = rawLayoutBuiltinStorage(of: typeDefinition) {
            // The other spellings (`size:alignment:`, a non-generic
            // `likeArrayOf:count:`) leave no field record, only the
            // `__swift5_builtin` descriptor every fixed-size raw-layout
            // struct gets; print the layout it records and say where it
            // came from, since `likeArrayOf:` is recorded the same way.
            Indent(level: level - 1)
            Standard("@_rawLayout(size: \(rawLayoutBuiltinStorage.size), alignment: \(rawLayoutBuiltinStorage.alignment))")
            Space()
            comment(.note(FieldRecordRendering.rawLayoutBuiltinStorageComment), as: .note)
            BreakLine()
        }

        // Specialized definitions print their bound generic name (`Box<Int>`,
        // not `Box<A> where …`): from the runtime-resolved metadata — the
        // substitution the dump path performs via
        // `TypedDumper.boundDumpedTypeNode()` — or, specialized offline, the
        // instantiation's name.
        let boundTypeNode = boundTypeNode(of: typeDefinition)

        // This print operation's single wrapper materialization (proposal
        // 0002), threaded into the header and field renderers below.
        let materializedTypeContext = try typeDefinition.materializedTypeContext(in: machO.context)

        accessLevelCommentLines(for: typeDefinition.accessLevel, indentationLevel: level - 1)

        try await DeclarationBlock(level: level) {
            accessLevelKeyword(typeDefinition.accessLevel)
            // The Objective-C protocols the class adopts print here only: the
            // diff and evolution renderers leave them out, as the ABI
            // snapshot does (evolution proposal `swift-declared-objc-protocols`).
            try await renderTypeDeclarationHeader(for: materializedTypeContext, displayParentName: displayParentName, level: level, boundTypeNode: boundTypeNode, objcProtocolNames: typeDefinition.objcProtocolNames)
        } body: {
            // Per-CHILD catch: one nested child whose printing throws drops
            // only itself — the same per-definition contract `printRoot`
            // applies at the top level, pushed into the nested loops. A
            // child's throw once escaped here and the top-level catch
            // discarded the whole enclosing type.
            for child in typeDefinition.typeChildren {
                if let renderedChild = await printCatchedThrowing(
                    dispatchingTo: eventDispatcher,
                    context: .init(name: child.typeName.name, kind: .type),
                    {
                        try await NestedDeclaration {
                            try await nestedDefinition(named: child.typeName.node) {
                                try await printTypeDefinition(child, level: level + 1)
                            }
                        }
                    }
                ) {
                    renderedChild
                }
            }

            for child in typeDefinition.protocolChildren {
                if let renderedChild = await printCatchedThrowing(
                    dispatchingTo: eventDispatcher,
                    context: .init(name: child.protocolName.name, kind: .protocol),
                    {
                        try await NestedDeclaration {
                            try await nestedDefinition(named: child.protocolName.node) {
                                try await printProtocolDefinition(child, level: level + 1)
                            }
                        }
                    }
                ) {
                    renderedChild
                }
            }

            try await bodyAfterNestedDefinitions(of: typeDefinition) {
                try await renderModelFields(typeDefinition, typeContext: materializedTypeContext, level: level)

                try await printDefinition(typeDefinition, level: level)
            }
        }

        eventDispatcher.dispatch(.definitionPrintCompleted(context: printingContext))
    }

    /// Exported-only gate, same contract as `printTypeDefinition`: a protocol
    /// whose descriptor provably is not exported renders as nothing — its
    /// trailing default-implementation extensions go with it — or, when
    /// marking, as usual, visible only while the filter is off.
    public func printProtocolDefinition(_ protocolDefinition: ProtocolDefinition, level: Int = 1, displayParentName: Bool = false) async throws -> SemanticString {
        guard let visibility = exportFilterVisibility(excluded: isExcludedByExportFilter(protocolDefinition)) else { return SemanticString() }
        return try await LargeStackTaskExecution.run {
            try await printIncludedProtocolDefinition(protocolDefinition, level: level, displayParentName: displayParentName)
        }.visible(under: visibility)
    }

    @SemanticStringBuilder
    private func printIncludedProtocolDefinition(_ protocolDefinition: ProtocolDefinition, level: Int, displayParentName: Bool) async throws -> SemanticString {
        // Context and start event FIRST, exactly like `printTypeDefinition`.
        // The materialization below throws (proposal 0002 rebuilt the wrapper
        // from its descriptor), and a failure that precedes the start event
        // makes the caller's catch dispatch a `definitionPrintFailed` with no
        // matching start — an event consumer cannot pair those.
        //
        // The name is the QUALIFIED one: `printTypeDefinition`'s context and
        // every caller-side failure context in `SwiftInterfaceBuilder` use
        // `DefinitionName.name`, while `Protocol.name` is the descriptor's BARE
        // name ("View" against "SwiftUI.View"), so the two events named the same
        // protocol two different ways and could not be correlated at all.
        let printingContext = SwiftIndexEvents.PrintingContext(name: protocolDefinition.protocolName.name, kind: .protocol)
        eventDispatcher.dispatch(.definitionPrintStarted(context: printingContext))

        // This print operation's single wrapper materialization (proposal
        // 0002), threaded into the header and associated-type renderers below.
        let dumpedProtocol = try protocolDefinition.materializedProtocol(in: machO.context)

        try protocolDefinition.index(in: machO)

        // Where each requirement prints, decided once for the header and the
        // `associatedtype` lines alike (evolution proposal
        // `protocol-requirement-placement`).
        let requirementPartition = try ProtocolRequirementPartition(
            requirements: dumpedProtocol.requirementInSignatures,
            associatedTypeNames: dumpedProtocol.descriptor.associatedTypes(in: machO.context),
            placement: configuration.protocolRequirementPlacement,
            in: machO.context
        )

        // As a type's (evolution proposal `private-declaration-source-files`).
        for sourceFileComment in privateDeclarationSourceFileComments(for: [protocolDefinition.protocolName.node], enclosedBy: protocolDefinition.parent.map { [$0.typeName.node] } ?? []) {
            Indent(level: level - 1)
            comment(sourceFileComment, as: .privateDeclarationSource)
            BreakLine()
        }

        accessLevelCommentLines(for: protocolDefinition.accessLevel, indentationLevel: level - 1)

        try await DeclarationBlock(level: level) {
            accessLevelKeyword(protocolDefinition.accessLevel)
            try await renderProtocolDeclarationHeader(for: dumpedProtocol, requirementPartition: requirementPartition, displayParentName: displayParentName)
        } body: {
            // Without them the protocol must not look like one that requires
            // nothing (evolution proposal `legacy-swift-metadata`).
            if !machO.recordsProtocolRequirements {
                BreakLine()
                Indent(level: level)
                comment(.unrecordedProtocolRequirements, as: .note)
                BreakLine()
            }

            try await renderProtocolAssociatedTypes(for: dumpedProtocol, requirementPartition: requirementPartition, suppressedInvertibleProtocolsByAssociatedTypeName: protocolDefinition.suppressedInvertibleProtocolsByAssociatedTypeName, level: level)

            try await printDefinition(protocolDefinition, level: level)

            if !protocolDefinition.strippedSymbolicRequirements.isEmpty {
                optionalContent(.printStrippedSymbolicItem) {
                    for strippedSymbolicRequirement in protocolDefinition.strippedSymbolicRequirements {
                        MemberList(level: level) {
                            optionalContent(.printPWTOffset) {
                                OffsetComment(prefix: "PWT offset", kind: .pwtOffset, offset: strippedSymbolicRequirement.pwtOffset, emit: true, marksStructure: marksCommentStructure)
                            }
                            strippedSymbolicRequirement.strippedSymbolicInfo(markingStructure: marksCommentStructure)
                        }
                    }
                }
            }
        }

        // Which protocols trail their default-implementation extensions is
        // `printsDefaultImplementationExtensionsAfterDeclaration`'s to say: a
        // top-level one only. The interface prints the others' extensions in
        // its top-level block for nested protocols (`SwiftInterfaceBuilder`).
        if protocolDefinition.printsDefaultImplementationExtensionsAfterDeclaration {
            // Per-extension catch: a default-implementation extension whose
            // printing throws drops only itself, not the protocol it trails.
            await BlockList {
                for extensionDefinition in protocolDefinition.defaultImplementationExtensions {
                    await printCatchedThrowing(
                        dispatchingTo: eventDispatcher,
                        context: .init(name: extensionDefinition.extensionName.name, kind: .extension)
                    ) {
                        try await printExtensionDefinition(extensionDefinition)
                    }
                }
            }
        }

        eventDispatcher.dispatch(.definitionPrintCompleted(context: printingContext))
    }

    /// Exported-only gate for extensions. Two rules, ruled at different
    /// points: an extension TARGETING an in-image non-exported declaration
    /// is dropped before any event (like a filtered type); a non-conformance
    /// extension the filter EMPTIES needs its members, which only
    /// `index(in:)` provides, so that rule is evaluated after the start
    /// event and the index — and reports a paired completion around an
    /// empty result, keeping the event stream's start/completion pairing
    /// intact on that path too. When marking, either prints as usual,
    /// visible only while the filter is off.
    public func printExtensionDefinition(_ extensionDefinition: ExtensionDefinition, level: Int = 1) async throws -> SemanticString {
        // The conformance an attached macro generated is part of the
        // expansion: the folded form prints the macro attribute instead
        // (evolution proposal `observable-macro-folding`).
        let macroVisibility: VisibilityCondition? = extensionDefinition.generatingMacro == nil ? .always : macroExpansionVisibility()
        guard let visibility = combinedVisibility(exportFilterVisibility(excluded: isExcludedByExportFilter(extensionDefinition)), macroVisibility) else { return SemanticString() }
        return try await LargeStackTaskExecution.run {
            try await printExtensionDefinitionContents(extensionDefinition, level: level)
        }.visible(under: visibility)
    }

    private func printExtensionDefinitionContents(_ extensionDefinition: ExtensionDefinition, level: Int) async throws -> SemanticString {
        let printingContext = SwiftIndexEvents.PrintingContext(name: extensionDefinition.extensionName.name, kind: .extension)
        eventDispatcher.dispatch(.definitionPrintStarted(context: printingContext))

        try extensionDefinition.index(in: machO)

        let rendered: SemanticString
        if let visibility = exportFilterVisibility(excluded: isEmptiedByExportFilter(extensionDefinition)) {
            rendered = try await printIncludedExtensionDefinition(extensionDefinition, level: level).visible(under: visibility)
        } else {
            rendered = SemanticString()
        }

        eventDispatcher.dispatch(.definitionPrintCompleted(context: printingContext))
        return rendered
    }

    @SemanticStringBuilder
    private func printIncludedExtensionDefinition(_ extensionDefinition: ExtensionDefinition, level: Int) async throws -> SemanticString {
        // An extension of a private type, or a conformance to a private
        // protocol, is declared in that type's or protocol's file (evolution
        // proposal `private-declaration-source-files`).
        for sourceFileComment in privateDeclarationSourceFileComments(for: headerNameNodes(of: extensionDefinition)) {
            Indent(level: level - 1)
            comment(sourceFileComment, as: .privateDeclarationSource)
            BreakLine()
        }

        try await DeclarationBlock(level: level) {
            try await printExtensionHeader(extensionDefinition, level: level)
        } body: {
            try await printExtensionBodyContents(extensionDefinition, level: level) {
                // Stored properties of an `@objc @implementation` that no member
                // definition represents (no accessor symbol survived) — rendered
                // from the ObjC ivar list, ahead of the symbol-derived members.
                await renderUnrepresentedObjCImplementationInstanceVariables(extensionDefinition, level: 1)
            }
        }
    }

    /// What an extension's braces hold: its nested types and protocols, then
    /// `instanceVariables` and its members. Shared with the Generated
    /// Interface of an `@objc @implementation` class, which prints the
    /// implementation's body under the class's own declaration and words its
    /// stored properties itself (evolution proposal
    /// `swift-first-imported-declarations`). It also passes the
    /// `NS_REFINED_FOR_SWIFT` comments that print above a variable, keyed by
    /// `variableKey(of:)`.
    @SemanticStringBuilder
    func printExtensionBodyContents(
        _ extensionDefinition: ExtensionDefinition,
        level: Int,
        refinedForSwiftCommentsByVariableKey: [String: [StructuredComment]] = [:],
        @SemanticStringBuilder instanceVariables: () async -> SemanticString
    ) async throws -> SemanticString {
        // Per-CHILD catch, same contract as `printTypeDefinition`'s
        // nested loops: a nested definition whose printing throws
        // drops only itself, never the whole extension.
        for typeDefinition in extensionDefinition.types {
            if let renderedChild = await printCatchedThrowing(
                dispatchingTo: eventDispatcher,
                context: .init(name: typeDefinition.typeName.name, kind: .type),
                {
                    try await NestedDeclaration {
                        try await nestedDefinition(named: typeDefinition.typeName.node) {
                            try await printTypeDefinition(typeDefinition, level: level + 1)
                        }
                    }
                }
            ) {
                renderedChild
            }
        }

        for protocolDefinition in extensionDefinition.protocols {
            if let renderedChild = await printCatchedThrowing(
                dispatchingTo: eventDispatcher,
                context: .init(name: protocolDefinition.protocolName.name, kind: .protocol),
                {
                    try await NestedDeclaration {
                        try await nestedDefinition(named: protocolDefinition.protocolName.node) {
                            try await printProtocolDefinition(protocolDefinition, level: level + 1)
                        }
                    }
                }
            ) {
                renderedChild
            }
        }

        try await bodyAfterNestedDefinitions(of: extensionDefinition) {
            if !extensionDefinition.associatedTypes.isEmpty {
                try await renderMergedAssociatedTypeRecords(of: extensionDefinition.associatedTypes, level: 1)
            }

            await instanceVariables()

            try await LargeStackTaskExecution.run {
                try await printDefinitionContents(extensionDefinition, level: 1, refinedForSwiftCommentsByVariableKey: refinedForSwiftCommentsByVariableKey)
            }
        }
    }

    /// Renders an extension's header line (`extension Foo : Bar where …`) with no
    /// opening brace or body. Extracted from `printExtensionDefinition` so the
    /// diff renderer can emit it under its own `+`/`-` marker; the definition
    /// printer calls it too, so there is a single source of truth.
    @SemanticStringBuilder
    public func printExtensionHeader(_ extensionDefinition: ExtensionDefinition, level: Int) async throws -> SemanticString {
        // The class body of an `@objc @implementation` (evolution proposal
        // `objc-implementation-class-recognition`). Kept on the header LINE —
        // the diff and evolution renderers anchor on a container's last
        // header line, so the evidence note of an inferred recognition goes
        // inline rather than on a line of its own.
        if let objcImplementation = extensionDefinition.objcImplementation {
            Keyword(.atObjc)
            Space()
            Keyword(.atImplementation)
            Space()
            if objcImplementation.evidence.isInferred {
                comment(.inlineNote(objcImplementation.evidence.description), as: .note)
                Space()
            }
        }
        Keyword(.extension)
        Space()
        await renderExtendedTypeName(extensionDefinition.extensionName)

        // This print operation's single conformance materialization
        // (proposal 0002). Propagates on failure: a public entry must not
        // hold a weaker error contract than the `index(in:)` that precedes
        // it on every in-repo path — both run this same materialization, so
        // in-repo the throw is unreachable, but an external caller invoking
        // this entry directly on an un-indexed definition would otherwise
        // get a confidently wrong `extension Foo` header with the
        // conformance clause, `@retroactive`, and global-actor markers
        // silently missing (a `try?` here once conflated that failure with
        // "no conformance at all").
        let materializedProtocolConformance = try extensionDefinition.materializedProtocolConformance(in: machO.context)

        let conformanceProtocolName = await printConformanceProtocolName(
            of: materializedProtocolConformance,
            isProtocol: extensionDefinition.extensionName.isProtocol,
            level: level
        )
        if let protocolConformance = materializedProtocolConformance,
           let protocolName = conformanceProtocolName {
            Standard(":")
            Space()
            if extensionDefinition.isRetroactive {
                Keyword(.atRetroactive)
                Space()
            }
            if let globalActorReference = protocolConformance.globalActorReference,
               let globalActorTypeName = try? globalActorReference.typeName(in: machO.context),
               let globalActorNode = try? SymbolicDemangler.demangleType(for: globalActorTypeName, in: machO.context) {
                Standard("@")
                try await printThrowingType(globalActorNode, isProtocol: false, level: level)
                Space()
            }
            protocolName
        }

        if let genericSignature = extensionDefinition.genericSignature?.materialize() {
            let nodes = genericSignature.all(of: .printableRequirementKinds)
            let extendedTypePackNames = parameterPackNames(ofTypeExtendedBy: extensionDefinition, conditionalRequirements: materializedProtocolConformance?.conditionalRequirements ?? [])
            for (index, node) in nodes.enumerated() {
                if index == 0 {
                    Space()
                    Keyword(.where)
                    Space()
                }

                try await printRequirement(node, of: genericSignature, parameterPackNames: extendedTypePackNames, isProtocol: extensionDefinition.extensionName.isProtocol)

                if index < nodes.count - 1 {
                    Standard(",")
                    Space()
                }
            }
        }
    }

    /// The protocol a conformance clause names, printed by this printer's own
    /// type printer like every other type reference in the interface — the
    /// global-actor attribute in front of it included.
    ///
    /// It used to go through the demangler's generic `printSemantic`, carried
    /// over from SwiftDump's `dumpProtocolName`, which lost both halves of a
    /// `private` / `fileprivate` protocol's name: its semantic type (it came
    /// out `.standard`) and its span identity. RuntimeViewer highlights and
    /// links a name by those two, so a conformance to a private protocol was
    /// plain, unclickable text while the same protocol named in a member
    /// signature was fine.
    ///
    /// Pre-leaf-migration `dumpProtocolName` semantics: a `nil` protocol node
    /// collapses to an *empty* name but still emits the clause (the dangling
    /// `extension Foo: @retroactive ` form), while a *thrown* resolution error
    /// — `nil` here — drops the whole clause. The post-migration optional-chain
    /// conflated the two, silently suppressing the clause — including its
    /// `@retroactive` / global-actor markers — whenever the reference was
    /// unresolvable.
    private func printConformanceProtocolName(of protocolConformance: ProtocolConformance?, isProtocol: Bool, level: Int) async -> SemanticString? {
        guard let protocolConformance else { return nil }
        do {
            guard let protocolNode = try protocolConformance.protocolNode(in: machO.context) else { return SemanticString() }
            return try await printThrowingType(protocolNode, isProtocol: isProtocol, level: level)
        } catch {
            return nil
        }
    }

    public func printDefinition(_ definition: some Definition, level: Int = 1) async throws -> SemanticString {
        try await LargeStackTaskExecution.run {
            try await printDefinitionContents(definition, level: level)
        }
    }

    @SemanticStringBuilder
    private func printDefinitionContents(_ definition: some Definition, level: Int, refinedForSwiftCommentsByVariableKey: [String: [StructuredComment]] = [:]) async throws -> SemanticString {
        if let mutableDefinition = definition as? (any MutableDefinition) {
            try mutableDefinition.index(in: machO)
        }

        let isProtocol = definition is ProtocolDefinition
        let context = memberRenderingContext(of: definition, isProtocol: isProtocol, refinedForSwiftCommentsByVariableKey: refinedForSwiftCommentsByVariableKey)

        switch configuration.memberSortOrder {
        case .byOffset:
            await printMembersByOffset(definition, level: level, context: context)
        case .byCategory:
            await printMembersByCategory(definition, level: level, context: context)
        }
    }

    /// What every member of one definition renders with, hoisted once per
    /// list: they depend on the enclosing definition, not on the member.
    struct MemberRenderingContext {
        let offsetCommentPrefix: String
        let offsetCommentOption: SwiftVisibilityOption
        let printExportStatus: Bool
        let vtableTransformerClosure: (@Sendable (Int, String?) -> SemanticString)?
        let synthesizedPropertyWrapperMembers: SynthesizedPropertyWrapperMembers
        /// The names of the definition the members are printed in, whose
        /// private declarations their source-file comments leave out.
        let enclosingNodes: [any DemanglingNode]
        /// What the binary records about the class an `@objc @implementation`
        /// extension implements: its stored properties' Objective-C
        /// properties say what their symbols may not.
        let objcImplementation: ObjCImplementationClassFacts?
        /// The Generated Interface of an `@objc @implementation` class words
        /// a property the header refines for Swift right above the Swift
        /// property that took its plain name, before that property's own
        /// comments; keyed by `variableKey(of:)` (evolution proposal
        /// `swift-first-imported-declarations`). Empty everywhere else.
        let refinedForSwiftCommentsByVariableKey: [String: [StructuredComment]]

        func refinedForSwiftComments(above variable: VariableDefinition) -> [StructuredComment] {
            guard !refinedForSwiftCommentsByVariableKey.isEmpty, let variableKey = SwiftDeclarationPrinter.variableKey(of: variable) else { return [] }
            return refinedForSwiftCommentsByVariableKey[variableKey] ?? []
        }
    }

    func memberRenderingContext(of definition: some Definition, isProtocol: Bool, refinedForSwiftCommentsByVariableKey: [String: [StructuredComment]] = [:]) -> MemberRenderingContext {
        MemberRenderingContext(
            offsetCommentPrefix: isProtocol ? "PWT offset" : "Field offset",
            offsetCommentOption: isProtocol ? .printPWTOffset : .printFieldOffset,
            printExportStatus: configuration.printExportStatus,
            vtableTransformerClosure: vtableOffsetTransformerClosure,
            synthesizedPropertyWrapperMembers: synthesizedPropertyWrapperMembers(of: definition),
            enclosingNodes: headerNameNodes(of: definition),
            objcImplementation: (definition as? ExtensionDefinition)?.objcImplementation,
            refinedForSwiftCommentsByVariableKey: refinedForSwiftCommentsByVariableKey
        )
    }

    @SemanticStringBuilder
    private func printMembersByOffset(_ definition: some Definition, level: Int, context: MemberRenderingContext) async -> SemanticString {
        let folding = observableMacroFolding(of: definition)
        await MemberList(level: level) {
            for member in definition.orderedMembers where !context.synthesizedPropertyWrapperMembers.contains(member) {
                if let visibility = exportFilterVisibility(excluded: isExcludedByExportFilter(member)) {
                    await renderMember(member, visibleUnder: visibility, folding: folding) { marksObservationIgnored in
                        await renderMember(member, level: level, context: context, marksObservationIgnored: marksObservationIgnored)
                    }
                }
            }

            // Terminal step: the deallocator symbol is not a member of the
            // ordered descriptor list because it lives in the symbol table
            // only, so `deinit` is appended after all ordered members.
            deinitializer(of: definition)
        }
    }

    @SemanticStringBuilder
    private func printMembersByCategory(_ definition: some Definition, level: Int, context: MemberRenderingContext) async -> SemanticString {
        let folding = observableMacroFolding(of: definition)
        // A class's vtable members come first, in slot order — the order the
        // class metadata lays its vtable out in, and for the class's own
        // slots the source's declaration order — the way the dump walks them
        // (evolution proposal `interface-descriptor-only-vtable-members`).
        // Everything that owns no slot follows, grouped by category. Only a
        // class body has vtable members, so every other definition renders
        // exactly as before.
        await MemberList(level: level) {
            for member in OrderedMember.vtableOrdered(OrderedMember.allMembers(from: definition)) where !context.synthesizedPropertyWrapperMembers.contains(member) {
                if let visibility = exportFilterVisibility(excluded: isExcludedByExportFilter(member)) {
                    await renderMember(member, visibleUnder: visibility, folding: folding) { marksObservationIgnored in
                        await renderMember(member, level: level, context: context, marksObservationIgnored: marksObservationIgnored)
                    }
                }
            }
        }
        for category in MemberCategory.allCases {
            await MemberList(level: level) {
                for member in definition.members(in: category) where member.minVTableOffset == nil && !context.synthesizedPropertyWrapperMembers.contains(member) {
                    if let visibility = exportFilterVisibility(excluded: isExcludedByExportFilter(member)) {
                        await renderMember(member, visibleUnder: visibility, folding: folding) { marksObservationIgnored in
                            await renderMember(member, level: level, context: context, marksObservationIgnored: marksObservationIgnored)
                        }
                    }
                }
            }
        }

        // Terminal category, as `printMembersByOffset`'s terminal step.
        MemberList(level: level) {
            deinitializer(of: definition)
        }
    }

    /// `deinit` and its address comments, each a row of the member list, for
    /// a class or a noncopyable struct or enum; nothing for any other
    /// definition.
    ///
    /// Two address comments may be emitted: the unlabeled one points at the
    /// deallocator (the canonical `deinit` entry), and the labeled
    /// `destructor` one points at the actual user `deinit` body on classes.
    /// The destructor variant collapses to nothing when the type is an actor
    /// or value type.
    private func deinitializer(of definition: some Definition) -> [any SemanticStringComponent] {
        guard let typeDefinition = definition as? TypeDefinition, let deallocatorSymbol = typeDefinition.deallocatorSymbol else { return [] }
        let deallocatorComment = optionalContent(.printMemberAddress) {
            AddressComment(addressString: memberAddressString(forOffset: deallocatorSymbol.offset), emit: true, marksStructure: marksCommentStructure)
        }
        let destructorComment = optionalContent(.printMemberAddress) {
            AddressComment(addressString: memberAddressString(forOffset: typeDefinition.destructorSymbol?.offset), label: "destructor", emit: true, marksStructure: marksCommentStructure)
        }
        return memberRegion(MemberIdentifier.deinitializer, rows: [deallocatorComment, destructorComment, Keyword(.deinit)])
    }

    /// Renders one `OrderedMember` — its offset / vtable / address comments
    /// followed by the member declaration — shared by both the `byOffset` and
    /// `byCategory` paths so the per-member comment layout has a single source of
    /// truth. The emit flags and comment prefix are hoisted by the caller (they
    /// depend on the enclosing definition, not the member).
    ///
    /// The body is wrapped in a `Rows(level: level) { ... }` so each comment
    /// and the trailing declaration become independent rows at the enclosing
    /// `MemberList`'s indent level. Returning a plain `SemanticString` without
    /// `Rows` would fuse them into one row and drop the `BreakLine + Indent`
    /// separators.
    ///
    /// `enclosingNodes` are the names of the definition the member is printed
    /// in, whose private declarations its source-file comments leave out
    /// (evolution proposal `private-declaration-source-files`): a member of a
    /// private type is declared in that type's file.
    ///
    /// `marksObservationIgnored` prints a member variable with
    /// `@Observation.ObservationIgnored` in front of it: a wrapped property of
    /// an `@Observable` class in the folded form (evolution proposal
    /// `observable-macro-folding`).
    func renderMember(
        _ member: OrderedMember,
        level: Int,
        context: MemberRenderingContext,
        marksObservationIgnored: Bool
    ) async -> SemanticString {
        await memberRegion(
            MemberIdentifier.identifier(of: member),
            content: renderMemberRows(member, level: level, context: context, marksObservationIgnored: marksObservationIgnored)
        )
    }

    @SemanticStringBuilder
    private func renderMemberRows(
        _ member: OrderedMember,
        level: Int,
        context: MemberRenderingContext,
        marksObservationIgnored: Bool
    ) async -> SemanticString {
        let offsetCommentPrefix = context.offsetCommentPrefix
        let offsetCommentOption = context.offsetCommentOption
        let printExportStatus = context.printExportStatus
        let vtableTransformerClosure = context.vtableTransformerClosure
        let synthesizedPropertyWrapperMembers = context.synthesizedPropertyWrapperMembers
        let enclosingNodes = context.enclosingNodes
        let offsetCommentKind: AnnotationRegion.Kind = offsetCommentOption == .printPWTOffset ? .pwtOffset : .fieldOffset
        await Rows(level: level) {
            switch member {
            case .allocator(let function), .function(let function):
                for sourceFileComment in privateDeclarationSourceFileComments(for: [function.node], enclosedBy: enclosingNodes) {
                    comment(sourceFileComment, as: .privateDeclarationSource)
                }
                optionalContent(offsetCommentOption) {
                    OffsetComment(prefix: offsetCommentPrefix, kind: offsetCommentKind, offset: function.offset, emit: true, marksStructure: marksCommentStructure)
                }
                optionalContent(.printVTableOffset) {
                    VTableOffsetComment(vtableOffset: function.vtableOffset, label: function.vtableOffsetBase.qualifier(), emit: true, transformer: vtableTransformerClosure, marksStructure: marksCommentStructure)
                }
                optionalContent(.printMemberAddress) {
                    AddressComment(addressString: memberAddressString(forOffset: function.symbol.offset), emit: true, marksStructure: marksCommentStructure)
                }
                // Qualifies the address above (evolution proposal 0007): the
                // witness resolved to a protocol-extension DEFAULT — the code
                // lives on the protocol, and several such witnesses typically
                // share one identical-code-folded address.
                if function.isProtocolExtensionDefault {
                    optionalContent(.printMemberAddress) {
                        comment(.protocolExtensionDefault, as: .protocolExtensionDefault)
                    }
                }
                // Export status is only ruled on for members whose OWN
                // symbols are the linkage surface: an `override` links
                // through the PARENT's dispatch thunk and an `@objc` member
                // dispatches through objc_msgSend, so both routinely carry
                // zero exported symbols of their own while being perfectly
                // reachable — annotating them would be a false positive
                // (verified on the fixture: `public override` and
                // `@objc public dynamic` members both trie-miss).
                let objcFacts = function.resolvedObjCMemberFacts(trustingSelectorNameEvidence: trustsSelectorNameEvidence)
                if printExportStatus, !isReachedThroughAnotherDeclaration(objcFacts, isPossibleOverride: function.isPossibleOverride, symbolNames: [function.symbol.name]) {
                    ExportStatusComment(isExported: exportVerdict(forSymbolNames: [function.symbol.name]), marksStructure: marksCommentStructure)
                }
                for accessLevelComment in accessLevelComments(for: function.accessLevel) {
                    accessLevelComment
                }
                await printFunction(function, level: level)

            case .variable(let variable):
                for refinedForSwiftComment in context.refinedForSwiftComments(above: variable) {
                    comment(refinedForSwiftComment, as: .refinedForSwiftMember)
                }
                for sourceFileComment in privateDeclarationSourceFileComments(for: [variable.node], enclosedBy: enclosingNodes) {
                    comment(sourceFileComment, as: .privateDeclarationSource)
                }
                // A stored property of an `@objc @implementation` carries its
                // REAL field offset (from the ObjC ivar list), so the generic
                // symbol-offset comment gives way to the field-offset one.
                if let storage = variable.objcImplementationStorage {
                    optionalContent(.printFieldOffset) {
                        ObjCImplementationFieldOffsetComment(instanceVariable: storage, emit: true, transformer: configuration.fieldOffsetTransformer, marksStructure: marksCommentStructure)
                    }
                } else {
                    optionalContent(offsetCommentOption) {
                        OffsetComment(prefix: offsetCommentPrefix, kind: offsetCommentKind, offset: variable.offset, emit: true, marksStructure: marksCommentStructure)
                    }
                }
                for accessor in variable.accessors {
                    optionalContent(.printVTableOffset) {
                        VTableOffsetComment(vtableOffset: accessor.vtableOffset, label: accessor.vtableOffsetBase.qualifier(with: accessor.kind.addressLabel), emit: true, transformer: vtableTransformerClosure, marksStructure: marksCommentStructure)
                    }
                    optionalContent(.printMemberAddress) {
                        AddressComment(addressString: memberAddressString(forOffset: accessor.symbol.offset), label: accessor.kind.addressLabel, emit: true, marksStructure: marksCommentStructure)
                    }
                }
                if variable.isProtocolExtensionDefault {
                    optionalContent(.printMemberAddress) {
                        comment(.protocolExtensionDefault, as: .protocolExtensionDefault)
                    }
                }
                let objcFacts = variable.resolvedObjCMemberFacts(trustingSelectorNameEvidence: trustsSelectorNameEvidence)
                if printExportStatus, !isReachedThroughAnotherDeclaration(objcFacts, isPossibleOverride: variable.isPossibleOverride, symbolNames: variable.accessors.map(\.symbol.name)) {
                    ExportStatusComment(isExported: exportVerdict(forSymbolNames: variable.accessors.map(\.symbol.name)), marksStructure: marksCommentStructure)
                }
                // The accessor block prints the bare `init` of a SE-0400 init
                // accessor whose fields nothing in the image names, and says
                // so here (evolution proposal `init-accessor-recovery`).
                if variable.hasInitAccessor, variable.initializedFieldNames == nil, variable.objcImplementationStorage == nil, !marksObservationIgnored {
                    comment(.initAccessorFieldsNotRecorded, as: .initAccessorFields)
                }
                for accessLevelComment in accessLevelComments(for: variable.accessLevel, setter: variable.setterAccessLevel) {
                    accessLevelComment
                }
                if let storage = variable.objcImplementationStorage {
                    await printObjCImplementationStoredProperty(variable, storage: storage, objcProperty: context.objcImplementation?.objcProperty(storedIn: storage, swiftPropertyName: variable.name), level: level)
                } else if marksObservationIgnored {
                    await printObservationIgnoredVariable(variable, level: level, propertyWrapperAttributeTypeNode: synthesizedPropertyWrapperMembers.wrapperAttributeTypeNode(for: variable))
                } else {
                    await printVariable(variable, level: level, propertyWrapperAttributeTypeNode: synthesizedPropertyWrapperMembers.wrapperAttributeTypeNode(for: variable))
                }

            case .subscript(let `subscript`):
                for sourceFileComment in privateDeclarationSourceFileComments(for: [`subscript`.node], enclosedBy: enclosingNodes) {
                    comment(sourceFileComment, as: .privateDeclarationSource)
                }
                optionalContent(offsetCommentOption) {
                    OffsetComment(prefix: offsetCommentPrefix, kind: offsetCommentKind, offset: `subscript`.offset, emit: true, marksStructure: marksCommentStructure)
                }
                for accessor in `subscript`.accessors {
                    optionalContent(.printVTableOffset) {
                        VTableOffsetComment(vtableOffset: accessor.vtableOffset, label: accessor.vtableOffsetBase.qualifier(with: accessor.kind.addressLabel), emit: true, transformer: vtableTransformerClosure, marksStructure: marksCommentStructure)
                    }
                    optionalContent(.printMemberAddress) {
                        AddressComment(addressString: memberAddressString(forOffset: accessor.symbol.offset), label: accessor.kind.addressLabel, emit: true, marksStructure: marksCommentStructure)
                    }
                }
                if `subscript`.isProtocolExtensionDefault {
                    optionalContent(.printMemberAddress) {
                        comment(.protocolExtensionDefault, as: .protocolExtensionDefault)
                    }
                }
                let objcFacts = `subscript`.resolvedObjCMemberFacts(trustingSelectorNameEvidence: trustsSelectorNameEvidence)
                if printExportStatus, !isReachedThroughAnotherDeclaration(objcFacts, isPossibleOverride: `subscript`.isPossibleOverride, symbolNames: `subscript`.accessors.map(\.symbol.name)) {
                    ExportStatusComment(isExported: exportVerdict(forSymbolNames: `subscript`.accessors.map(\.symbol.name)), marksStructure: marksCommentStructure)
                }
                for accessLevelComment in accessLevelComments(for: `subscript`.accessLevel, setter: `subscript`.setterAccessLevel) {
                    accessLevelComment
                }
                await printSubscript(`subscript`, level: level)
            }
        }
    }

    /// Export-status line for a TOP-LEVEL declaration (global variable /
    /// function), rendered by `SwiftInterfaceBuilder.printRoot`'s globals
    /// blocks — those never route through `renderMember`, so without this
    /// the flag would silently skip them. Globals need no `override`/`@objc`
    /// exemption (neither exists at top level). Renders empty when nothing
    /// should be emitted (flag off, or no negative verdict).
    @SemanticStringBuilder
    package func globalExportStatusComment(forSymbolNames symbolNames: [String]) -> SemanticString {
        if configuration.printExportStatus, exportVerdict(forSymbolNames: symbolNames) == false {
            // No trailing `BreakLine()`: the caller is a `BlockList`, which
            // already emits one leading break per non-empty item, so a break
            // here would separate the comment from the declaration it
            // annotates by a blank line (the member path's `Rows` keeps
            // `ExportStatusComment` adjacent the same way).
            comment(.exportStatus, as: .exportStatus)
        }
    }

    /// The member-level export verdict backing `ExportStatusComment`
    /// (evolution proposal 0008): `false` only when EVERY symbol of the
    /// member provably lacks an export-trie entry, `true` as soon as one is
    /// exported, `nil` when there is no evidence to rule on — no symbols
    /// joined, or the image carries no export information at all — so the
    /// annotation never fires on a guess. Internal (not private): the
    /// stored-field leg lives in `SwiftDeclarationPrinter+Headers.swift`.
    func exportVerdict(forSymbolNames symbolNames: [String]) -> Bool? {
        @Dependency(\.swiftSymbolIndexStore) var symbolIndexStore
        return symbolIndexStore.isExportedIncludingDerivedSymbols(names: symbolNames, in: machO)
    }

    /// - Parameter propertyWrapperAttributeTypeNode: The wrapper type to print
    ///   as the property's attribute (`@Wrapper var x`), when the enclosing
    ///   type recognized `x` as a wrapped property — see
    ///   `synthesizedPropertyWrapperMembers(of:)`. `nil` prints no attribute.
    @SemanticStringBuilder
    public func printVariable(_ variable: VariableDefinition, level: Int, propertyWrapperAttributeTypeNode: Node? = nil) async -> SemanticString {
        await dispatchingCatchedThrowing(.init(name: variable.name, kind: .variable)) {
            try await printThrowingVariable(variable, level: level, propertyWrapperAttributeTypeNode: propertyWrapperAttributeTypeNode)
        }
    }

    @SemanticStringBuilder
    public func printFunction(_ function: FunctionDefinition, level: Int) async -> SemanticString {
        await dispatchingCatchedThrowing(.init(name: function.name, kind: .function)) {
            try await printThrowingFunction(function, level: level)
        }
    }

    @SemanticStringBuilder
    public func printSubscript(_ `subscript`: SubscriptDefinition, level: Int) async -> SemanticString {
        await dispatchingCatchedThrowing(.init(name: "subscript", kind: .subscript)) {
            try await printThrowingSubscript(`subscript`, level: level)
        }
    }

    @SemanticStringBuilder
    public func printType(_ typeNode: Node, isProtocol: Bool, level: Int) async -> SemanticString {
        await printCatchedThrowing(dispatchingTo: eventDispatcher, degradationSource: .typeNodeRendering) {
            try await printThrowingType(typeNode, isProtocol: isProtocol, level: level)
        }
    }

    func dispatchingCatchedThrowing(_ context: SwiftIndexEvents.PrintingContext, @SemanticStringBuilder _ body: () async throws -> SemanticString) async -> SemanticString? {
        do {
            return try await body()
        } catch {
            eventDispatcher.dispatch(.definitionPrintFailed(context: context, error: error))
            return nil
        }
    }

    @SemanticStringBuilder
    public func printThrowingVariable(_ variable: VariableDefinition, level: Int, propertyWrapperAttributeTypeNode: Node? = nil) async throws -> SemanticString {
        try await printThrowingVariable(variable, level: level, propertyWrapperAttributeTypeNode: propertyWrapperAttributeTypeNode, placesWrapperAttributeOnItsOwnLine: false)
    }

    /// `placesWrapperAttributeOnItsOwnLine` puts the wrapper attribute on a
    /// line of its own, as the `@Observable` folding does under
    /// `@Observation.ObservationIgnored` (evolution proposal
    /// `observable-nested-expansion`).
    @SemanticStringBuilder
    func printThrowingVariable(_ variable: VariableDefinition, level: Int, propertyWrapperAttributeTypeNode: Node?, placesWrapperAttributeOnItsOwnLine: Bool) async throws -> SemanticString {
        // The wrapper attribute comes first, as the compiler's own
        // swiftinterface prints it (`@SwiftUICore.Binding public var isOn`).
        if let propertyWrapperAttributeTypeNode {
            Standard("@")
            try await printThrowingType(propertyWrapperAttributeTypeNode, isProtocol: false, level: level)
            if placesWrapperAttributeOnItsOwnLine {
                BreakLine()
                Indent(level: level)
            } else {
                Space()
            }
        }
        try await printUnderObjCVerdicts(of: variable.resolvedObjCMemberFacts(trustingSelectorNameEvidence:)) { objcFacts in
            objcAttributes(objcFacts, accessLevel: variable.accessLevel)
            var printer = SemanticVariableNodePrinter(isStored: variable.isStored, isOverride: objcFacts.isOverride, isClassMember: objcFacts.isClassMember, isFinal: objcFacts.isFinal, accessorKeywords: AccessorBlockKeywords(of: variable), indentation: level, parameterPackNames: parameterPackNames(ofTypeDeclaring: variable.node), delegate: self)
            try await printer.printRoot(variable.node.materialize())
        }
    }

    @SemanticStringBuilder
    public func printThrowingFunction(_ function: FunctionDefinition, level: Int) async throws -> SemanticString {
        try await printUnderObjCVerdicts(of: function.resolvedObjCMemberFacts(trustingSelectorNameEvidence:)) { objcFacts in
            objcAttributes(objcFacts, accessLevel: function.accessLevel)
            var printer = SemanticFunctionNodePrinter(isOverride: objcFacts.isOverride, isClassMember: objcFacts.isClassMember, isFinal: objcFacts.isFinal, parameterPackNames: parameterPackNames(ofTypeDeclaring: function.node), delegate: self)
            try await printer.printRoot(function.node.materialize())
        }
    }

    @SemanticStringBuilder
    public func printThrowingSubscript(_ `subscript`: SubscriptDefinition, level: Int) async throws -> SemanticString {
        try await printUnderObjCVerdicts(of: `subscript`.resolvedObjCMemberFacts(trustingSelectorNameEvidence:)) { objcFacts in
            objcAttributes(objcFacts, accessLevel: `subscript`.accessLevel)
            var printer = SemanticSubscriptNodePrinter(isOverride: objcFacts.isOverride, isClassMember: objcFacts.isClassMember, isFinal: objcFacts.isFinal, accessorKeywords: AccessorBlockKeywords(of: `subscript`), indentation: level, parameterPackNames: parameterPackNames(ofTypeDeclaring: `subscript`.node), delegate: self)
            try await printer.printRoot(`subscript`.node.materialize())
        }
    }

    @SemanticStringBuilder
    public func printThrowingType(_ typeNode: Node, isProtocol: Bool, level: Int) async throws -> SemanticString {
        var printer = SemanticTypeNodePrinter(delegate: self, isProtocol: isProtocol)
        try await printer.printRoot(typeNode)
    }

    /// One requirement of an extension's `where` clause. Printed with the
    /// signature it belongs to: a requirement names a pack parameter like any
    /// other, and `repeat each A: P` came out as `A: P`.
    @SemanticStringBuilder
    private func printRequirement(_ requirement: Node, of genericSignature: Node, parameterPackNames: Set<String>, isProtocol: Bool) async throws -> SemanticString {
        var printer = SemanticTypeNodePrinter(delegate: self, isProtocol: isProtocol, requirementOf: genericSignature, parameterPackNames: parameterPackNames)
        try await printer.printRoot(requirement)
    }

    /// The packs among the parameters of the type a member is declared in,
    /// which the member's own symbol mostly does not mark.
    private func parameterPackNames(ofTypeDeclaring memberNode: NodeReference) -> Set<String> {
        guard let typeNode = memberNode.declarationContextNode else { return [] }
        return ParameterPackIndex.shared.parameterPackNames(ofType: typeNode, in: machO)
    }

    /// The packs among the parameters of the type an extension extends.
    ///
    /// A type of another image has no descriptor in this one, so what the
    /// extension brings along answers for it: the conformance's requirements,
    /// and the types it declares, which have the extended type's parameters
    /// in scope beside their own.
    private func parameterPackNames(ofTypeExtendedBy extensionDefinition: ExtensionDefinition, conditionalRequirements: [GenericRequirementDescriptor]) -> Set<String> {
        var parameterPackNames = ParameterPackIndex.shared.parameterPackNames(ofType: extensionDefinition.extensionName.node, in: machO)
        parameterPackNames.formUnion(ParameterPackIndex.parameterPackNames(constrainedBy: conditionalRequirements, in: machO.context))
        for typeDefinition in extensionDefinition.types {
            parameterPackNames.formUnion(ParameterPackIndex.shared.parameterPackNames(ofType: typeDefinition.typeName.node, in: machO))
        }
        return parameterPackNames
    }

    /// Routes an opaque-type rewrite failure into this printer's event stream.
    ///
    /// `Node+OpaqueType` lives in `SwiftDeclarationRendering`, which
    /// `SwiftDeclaration` depends on, so it cannot name the event types itself
    /// and takes a closure instead. This is where the closure is bound.
    func opaqueTypeDegradationReporter(subject: String?) -> OpaqueTypeDegradationReporter {
        let eventDispatcher = eventDispatcher
        return { error in
            eventDispatcher.dispatch(
                .renderingDegraded(
                    context: .init(source: .opaqueTypeRewrite, subject: subject),
                    error: error
                )
            )
        }
    }

    func memberAddressString(forOffset offset: Int?) -> String? {
        guard let offset else { return nil }
        return machO.addressString(forOffset: offset)
    }

    private var vtableOffsetTransformerClosure: (@Sendable (Int, String?) -> SemanticString)? {
        guard let transformer = configuration.vtableOffsetTransformer else { return nil }
        return { slotOffset, label in transformer((slotOffset, label)) }
    }

    /// Whether every comment is marked with its kind and segments (evolution
    /// proposal `comment-structure`).
    package var marksCommentStructure: Bool {
        configuration.marksCommentStructure
    }

    /// `comment` as printed, marked as a comment of `kind` when marking
    /// comment structure.
    package func comment(_ comment: StructuredComment, as kind: AnnotationRegion.Kind?) -> SemanticString {
        comment.printed(markingStructure: marksCommentStructure, as: kind)
    }
}

/// Renders `body`, dropping only what it was rendering if it throws.
///
/// The failure is always reported, and always as an event — it must NOT be
/// printed. `swift-section interface` / `dump` stream the generated Swift to
/// stdout (`InterfaceCommand.swift:106`, `DumpCommand.swift:294`), so anything a
/// library writes there lands inside the generated output and corrupts any piped
/// or redirected interface. Issue #102 reported both halves of this from the
/// field: a run that lost 8,375 definitions emitted **zero**
/// `definitionPrintFailed` events, and its only signal was a bare
/// `unexpected(at: 8)` on stdout, fully buffered and therefore surfacing far
/// from its cause.
///
/// The dispatcher is required rather than optional. When it was optional, the
/// callers that passed nothing fell to a stderr `else` branch — which is how a
/// library ended up choosing where diagnostics go, and how the branch could
/// raise on a closed stderr and abort the host. Where the failure has no
/// definition identity (`context == nil`) it is reported as
/// ``SwiftIndexEvents/DegradationSource`` instead; a dispatcher with no handlers
/// still has `Dispatcher`'s own floor beneath it, so nothing lands nowhere.
package func printCatchedThrowing(
    isolation: isolated (any Actor)? = #isolation,
    dispatchingTo eventDispatcher: SwiftIndexEvents.Dispatcher,
    context: SwiftIndexEvents.PrintingContext? = nil,
    degradationSource: SwiftIndexEvents.DegradationSource = .typeNodeRendering,
    @SemanticStringBuilder _ body: () async throws -> SemanticString
) async -> SemanticString? {
    do {
        return try await body()
    } catch {
        if let context {
            eventDispatcher.dispatch(.definitionPrintFailed(context: context, error: error))
        } else {
            eventDispatcher.dispatch(
                .renderingDegraded(context: .init(source: degradationSource), error: error)
            )
        }
        return nil
    }
}

extension SwiftDeclarationPrinter: NodePrintableDelegate {
    public func moduleName(forTypeName typeName: String) async -> String? {
        await typeNameResolverRegistry.moduleNameResolvers.asyncFirstNonNil { await $0.moduleName(forTypeName: typeName) }
    }

    public func swiftName(forCName cName: String, category: CImportedTypeNameCategory) async -> String? {
        await typeNameResolverRegistry.cImportedNameResolvers.asyncFirstNonNil { await $0.swiftName(forCName: cName, category: category) }
    }

    public func declaringModuleName(ofMovedTypeNamed typeName: String, originallyDefinedIn originalModuleName: String) async -> String? {
        await typeNameResolverRegistry.movedTypeModuleResolvers.asyncFirstNonNil { await $0.declaringModuleName(ofMovedTypeNamed: typeName, originallyDefinedIn: originalModuleName) }
    }

    public func opaqueType(forNode node: Node, index: Int?) async -> String? {
        await opaqueType(forNode: node, index: index, spellingOptions: configuration.spellingOptions)
    }

    public func opaqueType(forNode node: Node, index: Int?, spellingOptions: DemangleOptions) async -> String? {
        await typeNameResolverRegistry.opaqueTypeResolvers.asyncFirstNonNil { await $0.opaqueType(forNode: node, index: index, spellingOptions: spellingOptions) }
    }

    @available(*, deprecated, renamed: "opaqueType(forNode:index:spellingOptions:)", message: "Pass the spelling options; module selectors are one of them.")
    public func opaqueType(forNode node: Node, index: Int?, usesModuleSelectors: Bool) async -> String? {
        await opaqueType(forNode: node, index: index, spellingOptions: usesModuleSelectors ? .useModuleSelectors : [])
    }

    var marksOptionalContent: Bool {
        configuration.marksOptionalContent
    }

    var usesModuleSelectors: Bool {
        configuration.usesModuleSelectors
    }

    var usesExistentialAny: Bool {
        configuration.usesExistentialAny
    }

    var cImportedTypeNameSpelling: CImportedTypeNameSpelling {
        configuration.cImportedTypeNameSpelling
    }

    func cImportedTypeSwiftName(forIdentity identity: Node) -> String? {
        cImportedTypeSwiftNames().swiftName(forIdentity: identity)
    }
}
