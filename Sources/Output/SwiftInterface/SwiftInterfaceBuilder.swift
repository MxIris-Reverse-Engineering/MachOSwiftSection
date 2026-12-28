import Foundation
import SwiftDeclaration
@_spi(Support) import SwiftIndexing
@_spi(Support) import SwiftPrinting
@_spi(Support) import SwiftSpecialization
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

public final class SwiftInterfaceBuilder<MachO: MachOFieldLayoutRenderable>: Sendable {
    private static var internalModules: [String] {
        ["Swift", "_Concurrency", "_StringProcessing", "_SwiftConcurrencyShims"]
    }

    public let machO: MachO

    @_spi(Support)
    public let indexer: SwiftDeclarationIndexer<MachO>

    @_spi(Support)
    public let printer: SwiftDeclarationPrinter<MachO>

    @Mutex
    public var configuration: SwiftInterfaceBuilderConfiguration = .init()

    @Mutex
    public private(set) var importedModules: OrderedSet<String> = []

    @Mutex
    public private(set) var extraDataProviders: [any SwiftInterfaceBuilderExtraDataProvider] = []

    private let eventDispatcher: SwiftIndexEvents.Dispatcher

    private var allExtensionDefinitions: [ExtensionDefinition] {
        // Attached definitions render trailing their protocol declaration
        // (evolution proposal 0007) — repeating them here was the duplicate
        // `extension P` block issue #106 §5 reported.
        (indexer.typeExtensionDefinitions.values.flatMap { $0 } + indexer.protocolExtensionDefinitions.values.flatMap { $0 } + indexer.typeAliasExtensionDefinitions.values.flatMap { $0 } + indexer.conformanceExtensionDefinitions.values.flatMap { $0 })
            .filter { !$0.isAttachedToProtocolDefinition }
    }

    /// Creates a new Swift interface builder for the given Mach-O binary.
    ///
    /// - Parameters:
    ///   - configuration: Configuration options for the builder. Defaults to a basic configuration.
    ///   - eventDispatcher: An event dispatcher for handling logging and progress events. A new one is created by default.
    ///   - machO: The Mach-O binary to analyze and generate interfaces from.
    /// - Throws: An error if the binary cannot be read or if required Swift sections are missing.
    public init(configuration: SwiftInterfaceBuilderConfiguration = .init(), eventHandlers: [any SwiftIndexEvents.Handler] = [], in machO: MachO) throws {
        self.eventDispatcher = .init()
        self.machO = machO
        self.indexer = .init(configuration: configuration.indexConfiguration, eventHandlers: eventHandlers, in: machO)
        self.printer = .init(configuration: configuration.printConfiguration, eventHandlers: eventHandlers, in: machO)
        self.configuration = configuration
        eventDispatcher.addHandlers(eventHandlers)
    }

    @_spi(Support)
    public init(indexer: SwiftDeclarationIndexer<MachO>, printer: SwiftDeclarationPrinter<MachO>, eventHandlers: [any SwiftIndexEvents.Handler] = [], in machO: MachO) {
        self.eventDispatcher = .init()
        self.machO = machO
        self.indexer = indexer
        self.printer = printer
        self.configuration = .init(indexConfiguration: indexer.configuration, printConfiguration: printer.configuration)
        eventDispatcher.addHandlers(eventHandlers)
    }
    
    public func addExtraDataProvider(_ extraDataProvider: some SwiftInterfaceBuilderExtraDataProvider) {
        extraDataProviders.append(extraDataProvider)
        if let typeNameResolver = extraDataProvider as? any TypeNameResolving {
            printer.addTypeNameResolver(typeNameResolver)
        }
    }

    public func removeAllExtraDataProviders() {
        extraDataProviders.removeAll()
        printer.removeAllTypeNameResolvers()
    }

    /// Prepares the builder by indexing all symbols and collecting module information.
    /// This is an asynchronous operation that must be called before generating interfaces.
    ///
    /// The preparation process includes:
    /// - Indexing all types, protocols, and extensions
    /// - Building cross-reference maps for conformances and associated types
    /// - Collecting all required module imports
    ///
    /// Runs on the demangler's large-stack task executor
    /// (`LargeStackTaskExecution.run`, evolution proposal
    /// `large-stack-executor-and-cross-version-parallelism`), as does
    /// `printRoot()`: every demangle / print / remangle inside runs inline
    /// instead of hopping to a pool thread per call. Output is independent
    /// of where it runs.
    ///
    /// - Throws: An error if indexing fails or if required data cannot be extracted.
    public func prepare() async throws {
        try await LargeStackTaskExecution.run {
            try await prepareContents()
        }
    }

    private func prepareContents() async throws {
        eventDispatcher.dispatch(.phaseTransition(phase: .preparation, state: .started))

        for extraDataProvider in extraDataProviders {
            do {
                try await extraDataProvider.setup()
            } catch {
                eventDispatcher.dispatch(
                    .renderingDegraded(context: .init(source: .extraDataProvider), error: error)
                )
            }
        }

        do {
            try await indexer.prepare()
        } catch {
            eventDispatcher.dispatch(.phaseTransition(phase: .indexing, state: .failed(error)))
            throw error
        }

        do {
            try await collectModules()
        } catch {
            eventDispatcher.dispatch(.phaseTransition(phase: .moduleCollection, state: .failed(error)))
            throw error
        }

        eventDispatcher.dispatch(.phaseTransition(phase: .preparation, state: .completed))
    }

    public func printRoot() async throws -> SemanticString {
        installExportFilterScope()
        return try await LargeStackTaskExecution.run {
            try await printRootContents()
        }
    }

    /// The interface of `entries` alone, in the order given, a blank line
    /// between two of their blocks: what ``printRoot()`` prints of them, under
    /// the header when one is configured. The imports and the globals are the
    /// image's and not printed.
    ///
    /// A block that throws drops only itself and is reported as
    /// ``printRoot()`` reports it.
    @_spi(Support)
    public func printEntries(_ entries: [SwiftInterfaceEntry], of catalog: SwiftInterfaceEntryCatalog<MachO>) async -> SemanticString {
        installExportFilterScope()
        return await LargeStackTaskExecution.run {
            await printEntriesContents(definitions: entries.flatMap(catalog.definitions(of:)))
        }
    }

    @SemanticStringBuilder
    private func printEntriesContents(definitions: [SwiftInterfaceDefinition]) async -> SemanticString {
        if let interfaceHeaderInfo = configuration.interfaceHeaderInfo {
            // Ends with a blank line of its own.
            InterfaceHeaderBlock(interfaceHeaderInfo, marksCommentStructure: printer.marksCommentStructure)
        }
        await printedBlocks(of: definitions).joined(separator: SemanticString(stringLiteral: "\n\n"))
    }

    private func printedBlocks(of definitions: [SwiftInterfaceDefinition]) async -> [SemanticString] {
        var blocks: [SemanticString] = []
        for definition in definitions {
            let block = await printCatchedThrowing(dispatchingTo: eventDispatcher, context: definition.printingContext) {
                try await printer.printDefinition(definition)
            }
            if let block {
                blocks.append(block)
            }
        }
        return blocks
    }

    /// Exported-only filter (evolution proposal `exported-only-interface`): the
    /// printer rules on types, protocols and members by itself, but an
    /// `extension`'s verdict needs the indexer's complete in-image tables — a
    /// stripped image carries no symbol for a non-exported type, so only the
    /// index can say whether an extension's target is a dropped in-image
    /// declaration. Installed per print so a configuration update between
    /// prints is honored, and for a marked print too, which marks what the
    /// filter would drop (evolution proposal `exported-only-marking-mode`).
    private func installExportFilterScope() {
        if printer.configuration.printExportedDeclarationsOnly || printer.configuration.marksOptionalContent {
            printer.installExportFilterScope(types: indexer.allTypeDefinitions.values, protocols: indexer.allProtocolDefinitions.values)
        }
    }

    @SemanticStringBuilder
    private func printRootContents() async throws -> SemanticString {
        // Leading header (evolution proposal 0008), deliberately independent
        // of the imports block below — flag-gated, default absent.
        if let interfaceHeaderInfo = configuration.interfaceHeaderInfo {
            InterfaceHeaderBlock(interfaceHeaderInfo, marksCommentStructure: printer.marksCommentStructure)
        }

        ImportsBlock(OrderedSet(Self.internalModules + importedModules).sorted())

        // The two globals blocks carry no printing context because they cannot
        // fail as a block: `printVariable` / `printFunction` are non-throwing —
        // each already catches per member and dispatches its own
        // `definitionPrintFailed`. These wrappers are belt-and-braces, so there
        // is no definition identity to attribute a block-level failure to, and
        // they report as `.definitionBlock` degradations instead.
        // A global the exported-only filter rules out is left out, or, when
        // marking, printed in a region visible only while the filter is off;
        // a region keeps its items, so each comment line stays an item of
        // its own.
        await printCatchedThrowing(dispatchingTo: eventDispatcher, degradationSource: .definitionBlock) {
            await BlockList {
                for variable in indexer.globalVariableDefinitions {
                    if let visibility = printer.exportFilterVisibility(excluded: printer.isExcludedByExportFilter(globalSymbolNames: variable.accessors.map(\.symbol.name))) {
                        await VisibilityRegion(visibility) {
                            // One item per line: the list breaks before each
                            // (evolution proposal `private-declaration-source-files`).
                            for sourceFileComment in printer.privateDeclarationSourceFileComments(for: [variable.node]) {
                                printer.comment(sourceFileComment, as: .privateDeclarationSource)
                            }
                            printer.globalExportStatusComment(forSymbolNames: variable.accessors.map(\.symbol.name))
                            for accessLevelComment in printer.accessLevelComments(for: variable.accessLevel, setter: variable.setterAccessLevel) {
                                accessLevelComment
                            }
                            await printer.printVariable(variable, level: 0)
                        }
                    }
                }
            }
        }

        await printCatchedThrowing(dispatchingTo: eventDispatcher, degradationSource: .definitionBlock) {
            await BlockList {
                for function in indexer.globalFunctionDefinitions {
                    if let visibility = printer.exportFilterVisibility(excluded: printer.isExcludedByExportFilter(globalSymbolNames: [function.symbol.name])) {
                        await VisibilityRegion(visibility) {
                            for sourceFileComment in printer.privateDeclarationSourceFileComments(for: [function.node]) {
                                printer.comment(sourceFileComment, as: .privateDeclarationSource)
                            }
                            printer.globalExportStatusComment(forSymbolNames: [function.symbol.name])
                            for accessLevelComment in printer.accessLevelComments(for: function.accessLevel) {
                                accessLevelComment
                            }
                            await printer.printFunction(function, level: 0)
                        }
                    }
                }
            }
        }

        // Each definition is caught individually: one definition whose
        // printing throws (e.g. an unresolvable reference in a legacy or
        // damaged binary) drops only itself, never the whole block. A
        // block-level catch used to blank every type of the interface the
        // moment a single one threw.
        await BlockList {
            for typeDefinition in indexer.rootTypeDefinitions.values {
                await printCatchedThrowing(
                    dispatchingTo: eventDispatcher,
                    context: .init(name: typeDefinition.typeName.name, kind: .type)
                ) {
                    try await printer.printTypeDefinition(typeDefinition)
                }
            }
        }

        await BlockList {
            // Specialized variants live on each `TypeDefinition` rather
            // than on the indexer (the indexer is intentionally agnostic
            // of user-driven specialization). Walk every type definition
            // in the module and surface any specialized children it has
            // accumulated through `specialize(with:in:)`.
            for typeDefinition in indexer.allTypeDefinitions.values {
                for specialized in typeDefinition.specializedChildren {
                    await printCatchedThrowing(
                        dispatchingTo: eventDispatcher,
                        context: .init(name: specialized.typeName.name, kind: .type)
                    ) {
                        try await printer.printTypeDefinition(specialized)
                    }
                }
            }
        }

        await BlockList {
            for protocolDefinition in indexer.rootProtocolDefinitions.values {
                await printCatchedThrowing(
                    dispatchingTo: eventDispatcher,
                    context: .init(name: protocolDefinition.protocolName.name, kind: .protocol)
                ) {
                    try await printer.printProtocolDefinition(protocolDefinition)
                }
            }
        }

        // `@objc` protocols declared in Swift, which have no protocol
        // descriptor (evolution proposal `swift-declared-objc-protocols`).
        // Each trails its own default-implementation extensions, a nested
        // one included: it prints in an `extension` of its parent.
        await BlockList {
            for objcProtocolDefinition in indexer.objcProtocolDefinitions.values {
                await printCatchedThrowing(
                    dispatchingTo: eventDispatcher,
                    context: .init(name: objcProtocolDefinition.protocolName.name, kind: .protocol)
                ) {
                    try await printer.printObjCProtocolDefinition(objcProtocolDefinition)
                }
            }
        }

        await BlockList {
            // NESTED protocols' default-implementation / protocol-extension
            // blocks: the per-protocol printer emits them trailing TOP-LEVEL
            // protocol declarations only (extension blocks cannot nest inside
            // a parent's body), so nested protocols' blocks surface here at
            // the top level instead. The loop takes exactly the protocols
            // `printsDefaultImplementationExtensionsAfterDeclaration` rules
            // out — the printer reads the same property — so each block
            // prints once. This loop was dead before evolution
            // proposal 0007 — it filtered ROOT protocols on `parent != nil`,
            // which no root ever satisfies, so nested protocols' blocks never
            // printed at all. A protocol declared in an extension of another
            // module's type is nested too, with an extension context instead
            // of a parent; its blocks used to print inside that extension's
            // braces (evolution proposal `nested-definition-regions`).
            for protocolDefinition in indexer.allProtocolDefinitions.values where !protocolDefinition.printsDefaultImplementationExtensionsAfterDeclaration {
                for extensionDefinition in indexedDefaultImplementationExtensions(of: protocolDefinition) {
                    await printCatchedThrowing(
                        dispatchingTo: eventDispatcher,
                        context: .init(name: extensionDefinition.extensionName.name, kind: .extension)
                    ) {
                        try await printer.printExtensionDefinition(extensionDefinition)
                    }
                }
            }
        }

        await BlockList {
            for extensionDefinition in allExtensionDefinitions {
                await printCatchedThrowing(
                    dispatchingTo: eventDispatcher,
                    context: .init(name: extensionDefinition.extensionName.name, kind: .extension)
                ) {
                    try await printer.printExtensionDefinition(extensionDefinition)
                }
            }
        }

        // The Objective-C protocols the image's extensions of other modules'
        // classes adopt (evolution proposal `swift-declared-objc-protocols`),
        // one extension per category; no conformance record names them.
        await BlockList {
            for conformance in indexer.objcCategoryConformances {
                await printCatchedThrowing(
                    dispatchingTo: eventDispatcher,
                    context: .init(name: conformance.extendedTypeName.name, kind: .extension)
                ) {
                    try await printer.printDefinition(.objcCategoryConformance(conformance, isNotExported: indexer.isNotExported(conformance)))
                }
            }
        }
    }

    /// `protocolDefinition`'s default-implementation extensions, read once
    /// it is indexed. The list is complete only then: the protocol's own pass
    /// synthesizes the extension of a default the module indexer's symbol scan
    /// misses — under library evolution, a default witness named after the
    /// requirement itself. A protocol nested in a type is indexed by the time
    /// the nested protocols' block prints, its type printed before it; one
    /// declared in an extension prints, and indexes, only in the extensions
    /// block after it, so its synthesized extension printed nowhere. A pass
    /// that fails is reported when the protocol prints.
    private func indexedDefaultImplementationExtensions(of protocolDefinition: ProtocolDefinition) -> [ExtensionDefinition] {
        try? protocolDefinition.index(in: machO)
        return protocolDefinition.defaultImplementationExtensions
    }

    private func collectModules() async throws {
        eventDispatcher.dispatch(.moduleCollectionStarted)
        @Dependency(\.swiftSymbolIndexStore)
        var symbolIndexStore

        var usedModules: OrderedSet<String> = []
        let filterModules: Set<String> = [cModule, objcModule, stdlibName]
        let (symbolCount, moduleNames) = symbolIndexStore.moduleNamesInAllSymbols(in: machO)

        eventDispatcher.dispatch(.symbolScanStarted(context: SwiftIndexEvents.SymbolScanContext(totalSymbols: symbolCount, filterModules: Array(filterModules.sorted()))))

        for module in moduleNames where !filterModules.contains(module) {
            usedModules.append(module)
            eventDispatcher.dispatch(.moduleFound(context: SwiftIndexEvents.ModuleContext(moduleName: module)))
        }

        importedModules = usedModules
        eventDispatcher.dispatch(.moduleCollectionCompleted(result: SwiftIndexEvents.ModuleCollectionResult(moduleCount: usedModules.count, modules: Array(usedModules.sorted()))))
    }
}
