import SwiftDeclaration
import SwiftDeclarationRendering
import Foundation
import MachOSwiftSection
import MemberwiseInit
import OrderedCollections
@_spi(Internals) import Demangling
import SwiftThunkAnalysis
import SwiftInspection
import SwiftObjCInterop
import SwiftStdlibToolbox
import MachOKit
import MachOFoundation
import Dependencies
import SwiftSectionUtilities
@_spi(Internals) import SwiftSymbols
@_spi(Internals) import MachOCaches
@_spi(Internals) import SwiftInspection

public struct MachOIndexedValue<MachO: MachOSwiftSectionRepresentableWithCache, Value> {
    public let machO: MachO
    public let value: Value

    @inlinable
    public init(machO: MachO, value: Value) {
        self.machO = machO
        self.value = value
    }
}

extension MachOIndexedValue: Equatable where Value: Equatable {
    public static func == (left: Self, right: Self) -> Bool {
        left.value == right.value
    }
}

extension MachOIndexedValue: Hashable where Value: Hashable {
    public func hash(into hasher: inout Hasher) {
        hasher.combine(value)
    }
}

extension MachOIndexedValue: Sendable where Value: Sendable {}

@_spi(Support)
public final class SwiftDeclarationIndexer<MachO: MachOSwiftSectionRepresentableWithCache>: Sendable {
    /// Indexing-local carrier for a nested type's resolved-but-unlinked
    /// parent context (evolution proposal 0002). Lives only for the duration
    /// of `indexTypes()` — it replaced the stored
    /// `TypeDefinition.parentContext` property, which kept a second
    /// fully-parsed `TypeContextWrapper` inline on every affected definition
    /// with no reader after indexing.
    private enum UnlinkedParentContext {
        case `extension`(ExtensionContext)
        case type(TypeContextWrapper)
        case symbol(Symbol)
    }

    /// Snapshot of the six public statistics accessors' answers, frozen at
    /// the end of `prepare()` immediately before the section-wrapper
    /// populations are released (evolution proposal 0002). The accessors
    /// read this snapshot, so they keep answering after the arrays they
    /// were once computed from are gone; before preparation every count
    /// is 0, matching the empty arrays they mirror.
    @usableFromInline
    struct PreparationStatistics: Sendable {
        @usableFromInline var numberOfTypes: Int = 0
        @usableFromInline var numberOfEnums: Int = 0
        @usableFromInline var numberOfStructs: Int = 0
        @usableFromInline var numberOfClasses: Int = 0
        @usableFromInline var numberOfProtocols: Int = 0
        @usableFromInline var numberOfProtocolConformances: Int = 0
    }

    @usableFromInline
    final class Storage: Sendable {
        @usableFromInline @Mutex
        var preparationStatistics: PreparationStatistics = .init()

        @usableFromInline @Mutex
        var types: [TypeContextWrapper] = []

        @usableFromInline @Mutex
        var protocols: [MachOSwiftSection.`Protocol`] = []

        @usableFromInline @Mutex
        var protocolConformances: [ProtocolConformance] = []

        @usableFromInline @Mutex
        var associatedTypes: [AssociatedType] = []

        /// Name-level forward map of the conformance section (evolution
        /// proposal 0002): which protocols each type conforms to. This is
        /// the only per-(type, protocol) fact any post-indexing consumer
        /// reads — the parsed `ProtocolConformance` / `AssociatedType`
        /// values that previously backed the keyed maps here are indexing
        /// transients now, released when `prepare()` finishes.
        @usableFromInline @Mutex
        var conformingProtocolNamesByTypeName: OrderedDictionary<TypeName, OrderedSet<ProtocolName>> = [:]

        @usableFromInline @Mutex
        var conformingTypesByProtocolName: OrderedDictionary<ProtocolName, OrderedSet<TypeName>> = [:]

        @usableFromInline @Mutex
        var rootTypeDefinitions: OrderedDictionary<TypeName, TypeDefinition> = [:]

        @usableFromInline @Mutex
        var allTypeDefinitions: OrderedDictionary<TypeName, TypeDefinition> = [:]

        @usableFromInline @Mutex
        var rootProtocolDefinitions: OrderedDictionary<ProtocolName, ProtocolDefinition> = [:]

        @usableFromInline @Mutex
        var allProtocolDefinitions: OrderedDictionary<ProtocolName, ProtocolDefinition> = [:]

        /// The image's `@objc` protocols declared in Swift (evolution
        /// proposal `swift-declared-objc-protocols`), which no protocol
        /// descriptor lists.
        @usableFromInline @Mutex
        var objcProtocolDefinitions: OrderedDictionary<ProtocolName, ObjCProtocolDefinition> = [:]

        /// The Objective-C protocols the image's extensions of other
        /// modules' classes adopt, from their categories (evolution proposal
        /// `swift-declared-objc-protocols`).
        @usableFromInline @Mutex
        var objcCategoryConformances: [ObjCCategoryConformance] = []

        @usableFromInline @Mutex
        var typeExtensionDefinitions: OrderedDictionary<ExtensionName, [ExtensionDefinition]> = [:]

        @usableFromInline @Mutex
        var protocolExtensionDefinitions: OrderedDictionary<ExtensionName, [ExtensionDefinition]> = [:]

        @usableFromInline @Mutex
        var typeAliasExtensionDefinitions: OrderedDictionary<ExtensionName, [ExtensionDefinition]> = [:]

        @usableFromInline @Mutex
        var conformanceExtensionDefinitions: OrderedDictionary<ExtensionName, [ExtensionDefinition]> = [:]

        @usableFromInline @Mutex
        var globalVariableDefinitions: [VariableDefinition] = []

        @usableFromInline @Mutex
        var globalFunctionDefinitions: [FunctionDefinition] = []
    }

    @usableFromInline
    struct AllStorageCache: @unchecked Sendable {
        var allConformingProtocolNamesByTypeName: OrderedDictionary<TypeName, OrderedSet<ProtocolName>>?
        var allConformingTypesByProtocolName: OrderedDictionary<ProtocolName, OrderedSet<MachOIndexedValue<MachO, TypeName>>>?
        var allRootTypeDefinitions: OrderedDictionary<TypeName, MachOIndexedValue<MachO, TypeDefinition>>?
        var allAllTypeDefinitions: OrderedDictionary<TypeName, MachOIndexedValue<MachO, TypeDefinition>>?
        var allRootProtocolDefinitions: OrderedDictionary<ProtocolName, MachOIndexedValue<MachO, ProtocolDefinition>>?
        var allAllProtocolDefinitions: OrderedDictionary<ProtocolName, MachOIndexedValue<MachO, ProtocolDefinition>>?
        var allObjCProtocolDefinitions: OrderedDictionary<ProtocolName, MachOIndexedValue<MachO, ObjCProtocolDefinition>>?
        var allTypeExtensionDefinitions: OrderedDictionary<ExtensionName, [MachOIndexedValue<MachO, ExtensionDefinition>]>?
        var allProtocolExtensionDefinitions: OrderedDictionary<ExtensionName, [MachOIndexedValue<MachO, ExtensionDefinition>]>?
        var allTypeAliasExtensionDefinitions: OrderedDictionary<ExtensionName, [MachOIndexedValue<MachO, ExtensionDefinition>]>?
        var allConformanceExtensionDefinitions: OrderedDictionary<ExtensionName, [MachOIndexedValue<MachO, ExtensionDefinition>]>?
        var allGlobalVariableDefinitions: [MachOIndexedValue<MachO, VariableDefinition>]?
        var allGlobalFunctionDefinitions: [MachOIndexedValue<MachO, FunctionDefinition>]?

        // The two entries derived from this image alone, so they outlive a
        // change of sub-indexers (`resetAggregatedStorageCache()`).
        var classInheritanceTableStorage: ImageTableStorage<ClassInheritanceTable> = .init()
        var mangledNameTableStorage: ImageTableStorage<MangledNameTable> = .init()
    }

    public let machO: MachO

    @Mutex
    public private(set) var configuration: SwiftDeclarationIndexConfiguration = .init()

    @Mutex
    public private(set) var subIndexers: [SwiftDeclarationIndexer<MachO>] = []

    @usableFromInline
    let currentStorage: Storage = .init()

    @Mutex
    @usableFromInline
    var allStorageCache: AllStorageCache = .init()

    /// `package` so a renderer driving this indexer can hand the same dispatcher
    /// to its printers, keeping one sink set for the whole run.
    package let eventDispatcher: SwiftIndexEvents.Dispatcher = .init()

    @Mutex
    private var isPrepared: Bool = false

    public init(configuration: SwiftDeclarationIndexConfiguration = .init(), eventHandlers: [any SwiftIndexEvents.Handler] = [], in machO: MachO) {
        self.machO = machO
        self.configuration = configuration
        eventDispatcher.addHandlers(eventHandlers)
    }

    /// Deregisters this indexer as a live owner of the image's caches. The
    /// registry evicts what `prepare()` claimed — and only when this was the
    /// image's LAST live indexer: an earlier-deinitializing sibling must never
    /// wipe caches out from under a still-live one (the survivor's
    /// already-built names would keep an orphaned store alive while new names
    /// land in a fresh one, splitting the `store ===` fast paths for the rest
    /// of its lifetime). PR #103 review, finding M6; the per-group claims and
    /// the `dependents` pairing live in `SharedCacheRegistry` now.
    deinit {
        SharedCacheRegistry.shared.deregisterLiveOwner(ObjectIdentifier(self), for: SharedCacheKey(machO))
    }

    public func updateConfiguration(_ newConfiguration: SwiftDeclarationIndexConfiguration) async throws {
        let oldConfiguration = configuration

        configuration = newConfiguration

        if oldConfiguration.showCImportedTypes != newConfiguration.showCImportedTypes {
            // `prepare()` is guarded by `isPrepared`, which nothing ever
            // reset — so this re-preparation was a silent no-op on an
            // already-prepared indexer and the configuration change never
            // took effect. Resetting makes the re-run real; the bucket reset
            // at the top of `index()` (evolution proposal 0007) keeps the
            // re-run from duplicating every appended extension block.
            isPrepared = false
            try await prepare()
        }
    }

    public func addSubIndexer(_ subIndexer: SwiftDeclarationIndexer<MachO>) {
        subIndexers.append(subIndexer)
        resetAggregatedStorageCache()
    }

    public func removeSubIndexer(at index: Int) {
        subIndexers.remove(at: index)
        resetAggregatedStorageCache()
    }

    /// Drops what was merged from the sub-indexers and keeps what describes
    /// this image alone. `prepare()` replaces the whole cache instead.
    private func resetAggregatedStorageCache() {
        _allStorageCache.withLock { cache in
            cache = AllStorageCache(
                classInheritanceTableStorage: cache.classInheritanceTableStorage,
                mangledNameTableStorage: cache.mangledNameTableStorage
            )
        }
    }

    /// Detaches a previously registered sub-indexer by identity, the inverse of
    /// `addSubIndexer(_:)`. No-op when it was never registered.
    ///
    /// Registration is what keeps a per-image indexer — and therefore its whole
    /// declaration graph, including the `NodeStore` its definitions reference —
    /// alive for as long as the aggregate lives. Dropping the last reference
    /// lets the sub-indexer deinit, which in turn evicts its `SwiftSymbolIndexStore`
    /// entry (see this type's `deinit`), so per-image memory is actually
    /// reclaimed. Callers that hold the indexer rather than its position should
    /// prefer this over the index-based overload.
    ///
    /// The search and the removal share one critical section: looking the
    /// position up through the property's getter and then removing it through
    /// `removeSubIndexer(at:)` would take the lock twice, and a concurrent
    /// removal in between would either detach the wrong sub-indexer or trap on
    /// an out-of-range index.
    public func removeSubIndexer(_ subIndexer: SwiftDeclarationIndexer<MachO>) {
        let didRemoveSubIndexer = _subIndexers.withLock { registeredSubIndexers in
            guard let index = registeredSubIndexers.firstIndex(where: { $0 === subIndexer }) else { return false }
            registeredSubIndexers.remove(at: index)
            return true
        }
        guard didRemoveSubIndexer else { return }
        resetAggregatedStorageCache()
    }

    /// Indexes the image (section extraction, per-definition construction,
    /// extension-container unification, per-image cache claims). Runs on the
    /// demangler's large-stack task executor (evolution proposal
    /// `large-stack-executor-and-cross-version-parallelism`): every demangle
    /// and print inside runs inline instead of hopping to a pool thread per
    /// call. Output is independent of where it runs.
    public func prepare() async throws {
        if isPrepared { return }
        try await LargeStackTaskExecution.run {
            try await prepareIndexes()
        }
    }

    private func prepareIndexes() async throws {
        eventDispatcher.dispatch(.phaseTransition(phase: .preparation, state: .started))

        for subIndexer in subIndexers {
            try await subIndexer.prepare()
        }

        do {
            eventDispatcher.dispatch(.extractionStarted(section: .swiftTypes))
            currentStorage.types = try machO.swift.types
            eventDispatcher.dispatch(.extractionCompleted(result: SwiftIndexEvents.ExtractionResult(section: .swiftTypes, count: currentStorage.types.count)))
        } catch {
            eventDispatcher.dispatch(.extractionFailed(section: .swiftTypes, error: error))
            currentStorage.types = []
        }

        do {
            eventDispatcher.dispatch(.extractionStarted(section: .swiftProtocols))
            currentStorage.protocols = try machO.swift.protocols
            eventDispatcher.dispatch(.extractionCompleted(result: SwiftIndexEvents.ExtractionResult(section: .swiftProtocols, count: currentStorage.protocols.count)))
        } catch {
            eventDispatcher.dispatch(.extractionFailed(section: .swiftProtocols, error: error))
            currentStorage.protocols = []
        }

        do {
            eventDispatcher.dispatch(.extractionStarted(section: .protocolConformances))
            currentStorage.protocolConformances = try machO.swift.protocolConformances
            eventDispatcher.dispatch(.extractionCompleted(result: SwiftIndexEvents.ExtractionResult(section: .protocolConformances, count: currentStorage.protocolConformances.count)))
        } catch {
            eventDispatcher.dispatch(.extractionFailed(section: .protocolConformances, error: error))
            currentStorage.protocolConformances = []
        }

        do {
            eventDispatcher.dispatch(.extractionStarted(section: .associatedTypes))
            currentStorage.associatedTypes = try machO.swift.associatedTypes
            eventDispatcher.dispatch(.extractionCompleted(result: SwiftIndexEvents.ExtractionResult(section: .associatedTypes, count: currentStorage.associatedTypes.count)))
        } catch {
            eventDispatcher.dispatch(.extractionFailed(section: .associatedTypes, error: error))
            currentStorage.associatedTypes = []
        }

        @Dependency(\.swiftSymbolIndexStore)
        var symbolIndexStore

        // Register this indexer as a live owner of the image's caches before
        // kicking off the build. The registry claims, inside its own lock,
        // every eviction group that has no finished entry for the image yet:
        // whichever ones are absent now are the ones this `prepare()` is
        // about to install, so those — and only those — are claimed. A claim
        // means "an indexer built this entry", never which one; the eviction
        // itself runs in the deinit of the image's LAST live indexer, so a
        // shared entry never disappears under a live sibling. False-positive
        // claims (an entry someone else then rebuilds) are fine: the worst
        // case is a redundant rebuild after every indexer is gone, which is
        // exactly the pre-cache status quo. Entries built by non-indexer
        // callers before this point are never claimed and never evicted here.
        SharedCacheRegistry.shared.registerLiveOwner(ObjectIdentifier(self), for: SharedCacheKey(machO))

        eventDispatcher.dispatch(.extractionStarted(section: .symbolIndex))
        var symbolIndexTotalCount = 0
        for await progress in symbolIndexStore.prepareWithProgress(in: machO) {
            symbolIndexTotalCount = progress.totalCount
            eventDispatcher.dispatch(.symbolIndexProgress(currentCount: progress.currentCount, totalCount: progress.totalCount))
        }
        eventDispatcher.dispatch(.extractionCompleted(result: SwiftIndexEvents.ExtractionResult(section: .symbolIndex, count: symbolIndexTotalCount)))

        do {
            try await index()
        } catch {
            eventDispatcher.dispatch(.phaseTransition(phase: .indexing, state: .failed(error)))
            throw error
        }

        // Freeze the public statistics BEFORE the wrapper populations are
        // released below — post-preparation is the accessors' only useful
        // reading time, and without this snapshot they would silently
        // answer 0 (indistinguishable from an empty binary).
        let indexedTypes = currentStorage.types
        currentStorage.preparationStatistics = PreparationStatistics(
            numberOfTypes: indexedTypes.count,
            numberOfEnums: indexedTypes.count(where: \.isEnum),
            numberOfStructs: indexedTypes.count(where: \.isStruct),
            numberOfClasses: indexedTypes.count(where: \.isClass),
            numberOfProtocols: currentStorage.protocols.count,
            numberOfProtocolConformances: currentStorage.protocolConformances.count
        )

        // The section-wrapper populations are inputs to the index passes and
        // nothing else (evolution proposal 0002): every fact a post-indexing
        // consumer needs has been frozen onto the definitions or the
        // name-level maps above. Releasing them here drops the eagerly
        // parsed trailing-object arrays (`[ResilientWitness]` chief among
        // them) for the indexer's whole lifetime.
        currentStorage.types = []
        currentStorage.protocols = []
        currentStorage.protocolConformances = []
        currentStorage.associatedTypes = []

        eventDispatcher.dispatch(.phaseTransition(phase: .preparation, state: .completed))

        allStorageCache = AllStorageCache()
        isPrepared = true
    }

    /// Installs the configuration's ObjC member recovery options for the
    /// image (the name-only override inference switch). Both the type pass
    /// and the extension pass read the store, so a host that renders without
    /// an indexer — `swift-section dump` — registers the same way.
    /// Installs the two per-image consumers of the configured dependency
    /// search paths: the property-wrapper catalog and — for a file, whose
    /// superclass and category-target binds the ObjC reader cannot follow —
    /// the ObjC ancestor resolver (evolution proposal
    /// `objc-ancestor-dependency-closure`). Both take the SAME lazily
    /// resolved closure: resolving it twice would index every search-path
    /// cache twice. Search paths that fail to open are reported the way
    /// `SwiftInterfaceBuilderDependencies` reports them, when the closure is
    /// first resolved; an in-process image resolves through the loaded
    /// images and needs no resolver.
    private func registerDependencyClosureConsumers() {
        guard let machOFile = machO.asMachOFile else {
            PropertyWrapperTypeCatalogStore.shared.register(
                PropertyWrapperTypeCatalog.make(root: machO, searchPaths: configuration.dependencySearchPaths),
                for: machO
            )
            if let machOImage = machO.asMachOImage {
                ObjCAncestorResolverStore.shared.register(ObjCAncestorResolver(inProcessRoot: machOImage), for: machO)
            }
            return
        }
        let searchPaths = configuration.dependencySearchPaths
        let sharedClosure = SharedDependencyClosure { [weak eventDispatcher] in
            let closure = DependencyClosure(root: machOFile, searchPaths: searchPaths, traversal: .transitive)
            for loadFailure in closure.searchPathLoadFailures {
                // The subject is the bare path for a path-carrying entry,
                // as `SwiftInterfaceBuilderDependencies` reports it.
                let subject: String = switch loadFailure.searchPath {
                case .machOFile(let path), .dyldSharedCache(let path), .systemRoot(let path): path
                case .systemDyldSharedCache: loadFailure.searchPath.description
                }
                eventDispatcher?.dispatch(.renderingDegraded(
                    context: .init(source: .dependencyLoad, subject: subject),
                    error: loadFailure.error
                ))
            }
            return closure
        }
        PropertyWrapperTypeCatalogStore.shared.register(
            PropertyWrapperTypeCatalog.make(root: machOFile) { sharedClosure.closure.images },
            for: machO
        )
        ObjCAncestorResolverStore.shared.register(
            ObjCAncestorResolver { sharedClosure.closure.images },
            for: machO
        )
    }

    private func index() async throws {
        eventDispatcher.dispatch(.phaseTransition(phase: .indexing, state: .started))

        // Idempotence (evolution proposal 0007): the extension producers below
        // APPEND into these buckets (the nested-type discovery in
        // `indexTypes`, the member-symbol scan in `indexExtensions`), so a
        // re-entered run — a retried `prepare()`, `updateConfiguration(_:)` —
        // used to duplicate every appended extension block verbatim while the
        // assigned dictionaries stayed correct.
        currentStorage.typeExtensionDefinitions = [:]
        currentStorage.protocolExtensionDefinitions = [:]
        currentStorage.typeAliasExtensionDefinitions = [:]
        currentStorage.conformanceExtensionDefinitions = [:]

        do {
            eventDispatcher.dispatch(.phaseOperationStarted(phase: .indexing, operation: .typeIndexing))
            // Wrapped-property recovery (`TypeDefinition.index(in:)`) asks this
            // catalog whether a field's type is a wrapper from another image;
            // install it with the configured search paths before any type is
            // indexed, or the store would fall back to the system cache.
            registerDependencyClosureConsumers()
            try await indexTypes()
            eventDispatcher.dispatch(.phaseOperationCompleted(phase: .indexing, operation: .typeIndexing))
        } catch {
            eventDispatcher.dispatch(.phaseOperationFailed(phase: .indexing, operation: .typeIndexing, error: error))
            throw error
        }

        do {
            eventDispatcher.dispatch(.phaseOperationStarted(phase: .indexing, operation: .protocolIndexing))
            try await indexProtocols()
            indexObjCProtocols()
            eventDispatcher.dispatch(.phaseOperationCompleted(phase: .indexing, operation: .protocolIndexing))
        } catch {
            eventDispatcher.dispatch(.phaseOperationFailed(phase: .indexing, operation: .protocolIndexing, error: error))
            throw error
        }

        do {
            eventDispatcher.dispatch(.phaseOperationStarted(phase: .indexing, operation: .conformanceIndexing))
            try await indexConformances()
            currentStorage.objcCategoryConformances = ObjCCategoryConformance.all(in: machO)
            eventDispatcher.dispatch(.phaseOperationCompleted(phase: .indexing, operation: .conformanceIndexing))
        } catch {
            eventDispatcher.dispatch(.phaseOperationFailed(phase: .indexing, operation: .conformanceIndexing, error: error))
            throw error
        }

        do {
            eventDispatcher.dispatch(.phaseOperationStarted(phase: .indexing, operation: .extensionIndexing))
            try await indexExtensions()
            eventDispatcher.dispatch(.phaseOperationCompleted(phase: .indexing, operation: .extensionIndexing))
        } catch {
            eventDispatcher.dispatch(.phaseOperationFailed(phase: .indexing, operation: .extensionIndexing, error: error))
            throw error
        }

        unifyExtensionContainers()

        try await indexGlobals()

        eventDispatcher.dispatch(.phaseTransition(phase: .indexing, state: .completed))
    }

    private func indexTypes() async throws {
        eventDispatcher.dispatch(.typeIndexingStarted(totalTypes: currentStorage.types.count))
        var currentModuleTypeDefinitions: OrderedDictionary<TypeName, TypeDefinition> = [:]
        var cImportedCount = 0
        var successfulCount = 0
        var failedCount = 0

        for type in currentStorage.types {
            if let isCImportedContext = try? type.contextDescriptorWrapper.contextDescriptor.isCImportedContextDescriptor(in: machO.context), !configuration.showCImportedTypes, isCImportedContext {
                cImportedCount += 1
                eventDispatcher.dispatch(.typeProcessingSkippedCImported)
                continue
            }

            do {
                let declaration = try await TypeDefinition(type: type, in: machO)
                currentModuleTypeDefinitions[declaration.typeName] = declaration
                successfulCount += 1
                eventDispatcher.dispatch(.typeProcessed(context: SwiftIndexEvents.TypeContext(typeName: declaration.typeName.name, kind: declaration.typeName.kind)))
            } catch {
                failedCount += 1
                let failedTypeName = try? type.typeName(in: machO.context)
                eventDispatcher.dispatch(.typeProcessingFailed(typeName: failedTypeName?.name, error: error))
            }
        }

        var nestedTypeCount = 0
        var extensionTypeCount = 0

        // Indexing-local carrier for the resolved-but-unlinked parent context
        // of a nested type (evolution proposal 0002): written by the nesting
        // walk below, read once by the synthetic-extension pass, released when
        // this function returns. It was previously a stored
        // `TypeDefinition.parentContext` property, which retained a second
        // fully-parsed `TypeContextWrapper` on every affected definition for
        // the definition's lifetime with no reader after this function.
        var unlinkedParentContextsByTypeName: [TypeName: UnlinkedParentContext] = [:]

        // One type can have several records: libswiftCore lists
        // `Dictionary.Iterator` five times. They make one definition, which
        // its parent holds once.
        var nestedTypeNames: Set<TypeName> = []

        for type in currentStorage.types {
            guard let typeName = try? type.typeName(in: machO.context), let childDefinition = currentModuleTypeDefinitions[typeName], nestedTypeNames.insert(typeName).inserted else {
                continue
            }

            var resolvedParentName: String?
            var parentContext = try ContextWrapper.type(type).parent(in: machO.context)
            var walkedParentCount = 0

            parentLoop: while let currentContextOrSymbol = parentContext {
                // A chain no compiler emits leads back into itself: the
                // type stays a root.
                walkedParentCount += 1
                guard walkedParentCount <= ContextDescriptorParentChain.maximumLength else { break parentLoop }
                switch currentContextOrSymbol {
                case .symbol(let symbol):
                    unlinkedParentContextsByTypeName[typeName] = .symbol(symbol)
                    break parentLoop
                case .element(let currentContext):
                    if case .type(let typeContext) = currentContext, let parentTypeName = try? typeContext.typeName(in: machO.context) {
                        if let parentDefinition = currentModuleTypeDefinitions[parentTypeName] {
                            childDefinition.parent = parentDefinition
                            parentDefinition.typeChildren.append(childDefinition)
                            resolvedParentName = parentTypeName.name
                        } else {
                            unlinkedParentContextsByTypeName[typeName] = .type(typeContext)
                            resolvedParentName = parentTypeName.name
                        }
                        nestedTypeCount += 1
                        break parentLoop
                    } else if case .extension(let extensionContext) = currentContext {
                        unlinkedParentContextsByTypeName[typeName] = .extension(extensionContext)
                        extensionTypeCount += 1
                        break parentLoop
                    }
                    parentContext = try currentContext.parent(in: machO.context)
                }
            }

            eventDispatcher.dispatch(.typeNestingResolved(context: SwiftIndexEvents.TypeNestingContext(childTypeName: typeName.name, parentTypeName: resolvedParentName)))
        }

        var rootTypeDefinitions: OrderedDictionary<TypeName, TypeDefinition> = [:]

        for (typeName, typeDefinition) in currentModuleTypeDefinitions {
            if typeDefinition.parent == nil, unlinkedParentContextsByTypeName[typeName] == nil {
                rootTypeDefinitions[typeName] = typeDefinition
            } else if let parentContext = unlinkedParentContextsByTypeName[typeName] {
                switch parentContext {
                case .extension(let extensionContext):
                    guard let extendedContextMangledName = extensionContext.extendedContextMangledName else { continue }
                    guard let extensionTypeNode = try extendedTypeNode(forExtendedContext: extendedContextMangledName) else { continue }
                    guard let extensionTypeKind = try extendedTypeKind(of: extensionTypeNode, extendedContext: extendedContextMangledName) else { continue }

                    let extensionTypeName = TypeName(node: InternedNodeReferenceCache.shared.reference(interning: extensionTypeNode, in: machO), kind: extensionTypeKind)

                    var genericSignature: NodeReference?

                    if let currentRequirements = extensionContext.genericContext?.uniqueCurrentRequirements(in: machO.context), !currentRequirements.isEmpty {
                        genericSignature = try SymbolicDemangler.buildGenericSignature(for: currentRequirements, in: machO.context).map { InternedNodeReferenceCache.shared.reference(interning: $0, in: machO) }
                    }

                    let extensionDefinition = ExtensionDefinition(extensionName: extensionTypeName.extensionName, genericSignature: genericSignature, protocolConformance: nil)
                    extensionDefinition.types = [typeDefinition]
                    currentStorage.typeExtensionDefinitions[extensionDefinition.extensionName, default: []].append(extensionDefinition)
                case .type(let parentType):
                    let parentTypeName = try parentType.typeName(in: machO.context)
                    let extensionDefinition = ExtensionDefinition(extensionName: parentTypeName.extensionName, genericSignature: nil, protocolConformance: nil)
                    extensionDefinition.types = [typeDefinition]
                    currentStorage.typeExtensionDefinitions[extensionDefinition.extensionName, default: []].append(extensionDefinition)
                case .symbol(let symbol):
                    guard let type = try SymbolicDemangler.demangleType(for: symbol, in: machO.context)?.first(of: .type), let kind = type.typeKind else { continue }
                    let parentTypeName = TypeName(node: InternedNodeReferenceCache.shared.reference(interning: type, in: machO), kind: kind)
                    let extensionDefinition = ExtensionDefinition(extensionName: parentTypeName.extensionName, genericSignature: nil, protocolConformance: nil)
                    extensionDefinition.types = [typeDefinition]
                    currentStorage.typeExtensionDefinitions[extensionDefinition.extensionName, default: []].append(extensionDefinition)
                }
            }
        }

        currentStorage.rootTypeDefinitions = rootTypeDefinitions
        currentStorage.allTypeDefinitions = currentModuleTypeDefinitions

        eventDispatcher.dispatch(.typeIndexingCompleted(result: SwiftIndexEvents.TypeIndexingResult(totalProcessed: currentStorage.types.count, successful: successfulCount, failed: failedCount, cImportedSkipped: cImportedCount, nestedTypes: nestedTypeCount, extensionTypes: extensionTypeCount)))
    }

    /// The extended type of the extension whose descriptor's extended
    /// context is `mangledName`, unbound — the tree its synthetic extension
    /// is keyed and named by.
    ///
    /// IRGen (`addExtendedContext`) mangles the extension's
    /// `getSelfInterfaceType()`, which binds a generic type to its own
    /// parameters: `Optional<A>`, `Outer<A>.Inner`, or `Box<Int?>` under a
    /// same-type requirement. Member symbols and a type's own descriptor name
    /// the unbound nominal, and `ExtensionName` compares trees structurally,
    /// so a bound key split one type's extensions in two — SwiftUI's
    /// `extension Optional where Wrapped: Commands { struct Child }` was
    /// listed as an extension of `A?` beside `Swift.Optional` — and a type
    /// nested in a constrained extension of this image's own generic type
    /// never reached that type. The requirements stay in the extension's
    /// generic signature. A tree that names no nominal (a protocol
    /// extension's `Self`) is returned as demangled.
    private func extendedTypeNode(forExtendedContext mangledName: MangledName) throws -> Node? {
        guard let typeNode = try SymbolicDemangler.demangleType(for: mangledName, in: machO.context).first(of: .type) else { return nil }
        guard let nominal = typeNode.unboundNominal() else { return typeNode }
        return Node.createTransient(kind: .type, child: nominal)
    }

    /// The kind a synthetic extension of the extended type `node` spells is
    /// filed under (`ExtensionName.kind`, which a host such as RuntimeViewer
    /// groups extensions by).
    ///
    /// The tree decides, except for a C typedef the importer promoted to a
    /// nominal type: it demangles as a `typeAlias` whatever its descriptor
    /// is (evolution proposal `type-import-info-identity`), and
    /// `Node.typeKind`'s `.struct` fallback cannot tell a CF class from a
    /// typedef struct — it filed SwiftUICore's `__C.AGSubgraphRef` extension
    /// under structs once the name stopped being `__C.Subgraph`. The extended
    /// context's descriptor can tell, and it is reachable exactly when the
    /// mangling opens with a symbolic reference to it; when it is not, the
    /// fallback stands. Pinned by `CImportedExtensionKindTests`.
    private func extendedTypeKind(of node: Node, extendedContext mangledName: MangledName) throws -> TypeKind? {
        if node.children.first?.kind == .typeAlias,
           let descriptor = try SymbolicDemangler.extendedTypeContextDescriptor(forExtendedContext: mangledName, in: machO.context) {
            return descriptor.kind
        }
        return node.typeKind
    }

    private func indexProtocols() async throws {
        eventDispatcher.dispatch(.protocolIndexingStarted(totalProtocols: currentStorage.protocols.count))
        var rootProtocolDefinitions: OrderedDictionary<ProtocolName, ProtocolDefinition> = [:]
        var allProtocolDefinitions: OrderedDictionary<ProtocolName, ProtocolDefinition> = [:]
        var successfulCount = 0
        var failedCount = 0

        for proto in currentStorage.protocols {
            var protocolName: ProtocolName?
            do {
                let protocolDefinition = try ProtocolDefinition(protocol: proto, in: machO)
                protocolName = try proto.protocolName(in: machO.context)
                if let protocolName {
                    var parentContext = try ContextWrapper.protocol(proto).parent(in: machO.context)?.resolved
                    var isRoot = true
                    var walkedParentCount = 0
                    while let currentContext = parentContext {
                        // A chain no compiler emits leads back into itself:
                        // the protocol stays a root.
                        walkedParentCount += 1
                        guard walkedParentCount <= ContextDescriptorParentChain.maximumLength else { break }
                        if case .type(let typeContext) = currentContext, let parentTypeName = try? typeContext.typeName(in: machO.context) {
                            if let parentDefinition = currentStorage.allTypeDefinitions[parentTypeName] {
                                protocolDefinition.parent = parentDefinition
                                parentDefinition.protocolChildren.append(protocolDefinition)
                                isRoot = false
                            }
                            break
                        } else if case .extension(let extensionContext) = currentContext {
                            protocolDefinition.extensionContext = extensionContext
                            isRoot = false
                            break
                        }
                        parentContext = try currentContext.parent(in: machO.context)?.resolved
                    }
                    allProtocolDefinitions[protocolName] = protocolDefinition
                    if isRoot {
                        rootProtocolDefinitions[protocolName] = protocolDefinition
                    } else if let extensionContext = protocolDefinition.extensionContext, let extendedContextMangledName = extensionContext.extendedContextMangledName {
                        guard let typeNode = try extendedTypeNode(forExtendedContext: extendedContextMangledName) else { continue }
                        guard let typeKind = try extendedTypeKind(of: typeNode, extendedContext: extendedContextMangledName) else { continue }
                        let typeName = TypeName(node: InternedNodeReferenceCache.shared.reference(interning: typeNode, in: machO), kind: typeKind)
                        var genericSignature: NodeReference?
                        if let currentRequirements = extensionContext.genericContext?.uniqueCurrentRequirements(in: machO.context), !currentRequirements.isEmpty {
                            genericSignature = try SymbolicDemangler.buildGenericSignature(for: currentRequirements, in: machO.context).map { InternedNodeReferenceCache.shared.reference(interning: $0, in: machO) }
                        }
                        let extensionDefinition = ExtensionDefinition(extensionName: typeName.extensionName, genericSignature: genericSignature, protocolConformance: nil)
                        extensionDefinition.protocols = [protocolDefinition]
                        currentStorage.typeExtensionDefinitions[extensionDefinition.extensionName, default: []].append(extensionDefinition)
                    }

                    successfulCount += 1

                    eventDispatcher.dispatch(.protocolProcessed(context: SwiftIndexEvents.ProtocolContext(protocolName: protocolName.name, requirementCount: proto.requirements.count)))
                } else {
                    failedCount += 1
                }
            } catch {
                eventDispatcher.dispatch(.protocolProcessingFailed(protocolName: protocolName?.name ?? "unknown", error: error))
                failedCount += 1
            }
        }

        currentStorage.rootProtocolDefinitions = rootProtocolDefinitions
        currentStorage.allProtocolDefinitions = allProtocolDefinitions
        eventDispatcher.dispatch(.protocolIndexingCompleted(result: SwiftIndexEvents.ProtocolIndexingResult(totalProcessed: currentStorage.protocols.count, successful: successfulCount, failed: failedCount)))
    }

    /// The image's `@objc` protocols declared in Swift (evolution proposal
    /// `swift-declared-objc-protocols`): the compiler gives them no protocol
    /// descriptor, so `indexProtocols()` never sees them. Their requirements
    /// are read lazily, by each definition's `index(in:)`.
    private func indexObjCProtocols() {
        var objcProtocolDefinitions: OrderedDictionary<ProtocolName, ObjCProtocolDefinition> = [:]
        for declaredProtocol in SwiftDeclaredObjCProtocolIndex.shared.protocols(in: machO) {
            do {
                let definition = try ObjCProtocolDefinition(declaredProtocol: declaredProtocol, in: machO)
                objcProtocolDefinitions[definition.protocolName] = definition
            } catch {
                eventDispatcher.dispatch(.protocolProcessingFailed(protocolName: declaredProtocol.qualifiedName, error: error))
            }
        }
        currentStorage.objcProtocolDefinitions = objcProtocolDefinitions
    }

    private func indexConformances() async throws {
        eventDispatcher.dispatch(.conformanceIndexingStarted(input: SwiftIndexEvents.ConformanceIndexingInput(totalConformances: currentStorage.protocolConformances.count, totalAssociatedTypes: currentStorage.associatedTypes.count)))
        var protocolConformancesByTypeName: OrderedDictionary<TypeName, OrderedDictionary<ProtocolName, ProtocolConformance>> = [:]
        var failedConformances = 0

        for conformance in currentStorage.protocolConformances {
            var typeName: TypeName?
            var protocolName: ProtocolName?
            do {
                typeName = try conformance.typeName(in: machO.context)
                protocolName = try conformance.protocolName(in: machO.context)
                if let typeName, let protocolName {
                    protocolConformancesByTypeName[typeName, default: [:]][protocolName] = conformance
                    currentStorage.conformingProtocolNamesByTypeName[typeName, default: []].append(protocolName)
                    currentStorage.conformingTypesByProtocolName[protocolName, default: []].append(typeName)
                    eventDispatcher.dispatch(.conformanceFound(context: SwiftIndexEvents.ConformanceContext(typeName: typeName.name, protocolName: protocolName.name)))
                } else {
                    eventDispatcher.dispatch(.nameExtractionWarning(for: .protocolConformance))
                    failedConformances += 1
                }
            } catch {
                let context = SwiftIndexEvents.ConformanceContext(typeName: typeName?.name ?? "unknown", protocolName: protocolName?.name ?? "unknown")
                eventDispatcher.dispatch(.conformanceProcessingFailed(context: context, error: error))
                failedConformances += 1
            }
        }

        var associatedTypesByTypeName: OrderedDictionary<TypeName, OrderedDictionary<ProtocolName, AssociatedType>> = [:]
        var failedAssociatedTypes = 0

        for associatedType in currentStorage.associatedTypes {
            var typeName: TypeName?
            var protocolName: ProtocolName?
            do {
                typeName = try associatedType.typeName(in: machO.context)
                protocolName = try associatedType.protocolName(in: machO.context)

                if let typeName, let protocolName {
                    associatedTypesByTypeName[typeName, default: [:]][protocolName] = associatedType
                    eventDispatcher.dispatch(.associatedTypeFound(context: SwiftIndexEvents.ConformanceContext(typeName: typeName.name, protocolName: protocolName.name)))
                } else {
                    eventDispatcher.dispatch(.nameExtractionWarning(for: .associatedType))
                    failedAssociatedTypes += 1
                }
            } catch {
                let context = SwiftIndexEvents.ConformanceContext(typeName: typeName?.name ?? "unknown", protocolName: protocolName?.name ?? "unknown")
                eventDispatcher.dispatch(.associatedTypeProcessingFailed(context: context, error: error))
                failedAssociatedTypes += 1
            }
        }
        var associatedTypesByTypeNameCopy = associatedTypesByTypeName

        var conformanceExtensionDefinitions: OrderedDictionary<ExtensionName, [ExtensionDefinition]> = [:]
        var extensionCount = 0
        var failedExtensions = 0

        for (typeName, protocolConformances) in protocolConformancesByTypeName {
            for (protocolName, protocolConformance) in protocolConformances {
                do {
                    let associatedType = associatedTypesByTypeNameCopy[typeName]?[protocolName]
                    if associatedType != nil {
                        associatedTypesByTypeNameCopy[typeName]?.removeValue(forKey: protocolName)
                        if associatedTypesByTypeNameCopy[typeName]?.isEmpty == true {
                            associatedTypesByTypeNameCopy.removeValue(forKey: typeName)
                        }
                    }

                    let conformanceAssociatedTypes = associatedType.map { [$0] } ?? []
                    let extensionDefinition = try ExtensionDefinition(extensionName: typeName.extensionName, genericSignature: SymbolicDemangler.buildGenericSignature(for: protocolConformance.conditionalRequirements, in: machO.context).map { InternedNodeReferenceCache.shared.reference(interning: $0, in: machO) }, protocolConformance: protocolConformance, conformingProtocolName: protocolName, associatedTypes: conformanceAssociatedTypes, resolvedAssociatedTypeWitnesses: resolvedAssociatedTypeWitnesses(of: conformanceAssociatedTypes))
                    extensionDefinition.isRetroactive = protocolConformance.flags.isRetroactive
                    extensionDefinition.generatingMacro = generatingMacro(ofConformanceOf: typeName, to: protocolName)
                    conformanceExtensionDefinitions[extensionDefinition.extensionName, default: []].append(extensionDefinition)
                    extensionCount += 1
                    eventDispatcher.dispatch(.conformanceExtensionCreated(context: SwiftIndexEvents.ConformanceContext(typeName: typeName.name, protocolName: protocolName.name)))
                } catch {
                    let context = SwiftIndexEvents.ConformanceContext(typeName: typeName.name, protocolName: protocolName.name)
                    eventDispatcher.dispatch(.conformanceExtensionCreationFailed(context: context, error: error))
                    failedExtensions += 1
                }
            }
        }
        for (remainingTypeName, remainingAssociatedTypeByProtocolName) in associatedTypesByTypeNameCopy {
            for (_, remainingAssociatedType) in remainingAssociatedTypeByProtocolName {
                let extensionDefinition = ExtensionDefinition(extensionName: remainingTypeName.extensionName, genericSignature: nil, protocolConformance: nil, associatedTypes: [remainingAssociatedType], resolvedAssociatedTypeWitnesses: resolvedAssociatedTypeWitnesses(of: [remainingAssociatedType]))
                conformanceExtensionDefinitions[extensionDefinition.extensionName, default: []].append(extensionDefinition)
            }
        }

        // P1-9: Merge typealias-only conformance extensions that share the same extended
        // type. The binary emits one AssociatedType descriptor per protocol requirement,
        // so a type conforming to multiple related protocols (e.g. Sequence + Collection
        // + BidirectionalCollection) ends up with several bare `extension X { typealias
        // ... }` blocks whose entries overlap. A typealias-only extension has no
        // `protocolConformance`, no `genericSignature`, no nested types or protocols — we
        // can safely union their `associatedTypes` into one representative block. Order is
        // preserved by folding successors into the first occurrence.
        var mergedConformanceExtensionDefinitions: OrderedDictionary<ExtensionName, [ExtensionDefinition]> = [:]
        for (extensionName, extensions) in conformanceExtensionDefinitions {
            var primaryTypealiasOnly: ExtensionDefinition? = nil
            var preservedExtensions: [ExtensionDefinition] = []
            for extensionDefinition in extensions {
                let isTypealiasOnly = extensionDefinition.protocolConformanceDescriptor == nil
                    && extensionDefinition.genericSignature == nil
                    && extensionDefinition.types.isEmpty
                    && extensionDefinition.protocols.isEmpty
                if isTypealiasOnly {
                    if let existing = primaryTypealiasOnly {
                        existing.absorbAssociatedTypes(of: extensionDefinition)
                    } else {
                        primaryTypealiasOnly = extensionDefinition
                        preservedExtensions.append(extensionDefinition)
                    }
                } else {
                    preservedExtensions.append(extensionDefinition)
                }
            }
            mergedConformanceExtensionDefinitions[extensionName] = preservedExtensions
        }

        currentStorage.conformanceExtensionDefinitions = mergedConformanceExtensionDefinitions

        // Populate conforming protocol names on each TypeDefinition for attribute inference
        for (typeName, conformances) in protocolConformancesByTypeName {
            if let typeDefinition = currentStorage.allTypeDefinitions[typeName] {
                typeDefinition.conformingProtocolNames = Set(conformances.keys.map(\.name))
            }
        }

        eventDispatcher.dispatch(.conformanceIndexingCompleted(result: SwiftIndexEvents.ConformanceIndexingResult(conformedTypes: protocolConformancesByTypeName.count, associatedTypeCount: associatedTypesByTypeName.count, extensionCount: extensionCount, failedConformances: failedConformances, failedAssociatedTypes: failedAssociatedTypes, failedExtensions: failedExtensions)))
    }

    /// The macro attached to the extended type that generated this
    /// conformance, or `nil` (evolution proposal `observable-macro-folding`):
    /// `@Observable` writes `extension Model: Observation.Observable {}` for
    /// the class it expands. Every type definition exists by now, so the
    /// extended class's `attachedMacros` already says whether it was
    /// expanded; a hand-written conformance of a class the macro did not
    /// expand is left alone.
    private func generatingMacro(ofConformanceOf typeName: TypeName, to protocolName: ProtocolName) -> SwiftAttachedMacro? {
        guard currentStorage.allTypeDefinitions[typeName]?.attachedMacros.contains(.observable) == true,
              ObservableMacroRecognition.isObservableProtocol(protocolName.node.materialize())
        else { return nil }
        return .observable
    }

    /// Freezes associated-type witness records into Mach-O-free values
    /// while the Mach-O is still in hand — the record accessors cannot be
    /// resolved later by the snapshot layer. An unresolvable record is skipped
    /// (same tolerance as the printers' record collection).
    ///
    /// Opaque types are expanded before printing, the same as the printers
    /// do. Printing the raw `opaqueType` node froze `opaque type symbolic
    /// reference 0x<descriptor offset>.0` into every `some View` witness, and
    /// since the diff layer folds this text into the `assocwitness:` payload
    /// key and the offset moves with every build, two OS versions reported
    /// every `Body` as modified. An availability-conditional thunk's other
    /// branches ride along as `conditionalCandidates` (evolution proposal
    /// `offline-opaque-accessor-thunk-resolution`).
    private func resolvedAssociatedTypeWitnesses(of associatedTypes: [AssociatedType]) -> [ResolvedAssociatedTypeWitness] {
        var seenNames: Set<String> = []
        var witnesses: [ResolvedAssociatedTypeWitness] = []
        for associatedType in associatedTypes {
            for record in associatedType.records {
                guard let recordName = try? record.name(in: machO.context),
                      let mangledTypeName = try? record.substitutedTypeName(in: machO.context),
                      let typeNode = try? SymbolicDemangler.demangleType(for: mangledTypeName, in: machO.context)
                else { continue }
                guard seenNames.insert(recordName).inserted else { continue }
                let resolution = typeNode.resolveOpaqueTypeCollectingConditionalCandidates(
                    witnessMangledName: mangledTypeName,
                    conformingTypeName: associatedType.conformingTypeName,
                    in: machO
                )
                let conditionalCandidates = resolution.conditionalCandidates.map { candidate in
                    ResolvedAssociatedTypeWitness.ConditionalCandidate(
                        availability: candidate.availability,
                        candidateTypeText: candidate.candidateTypeNode.print(using: .default),
                        substitutedTypeText: candidate.substitutedNode.print(using: .default)
                    )
                }
                witnesses.append(ResolvedAssociatedTypeWitness(
                    name: recordName,
                    substitutedTypeText: resolution.node.print(using: .default),
                    conditionalCandidates: conditionalCandidates
                ))
            }
        }
        return witnesses
    }

    private func indexExtensions() async throws {
        eventDispatcher.dispatch(.extensionIndexingStarted)

        @Dependency(\.swiftSymbolIndexStore)
        var symbolIndexStore

        var extensionMemberSymbolsByName = await symbolIndexStore.memberSymbols(
            of: .allocator(inExtension: true),
            .variable(inExtension: true, isStatic: false, isStorage: false),
            .variable(inExtension: true, isStatic: true, isStorage: false),
            .variable(inExtension: true, isStatic: true, isStorage: true),
            .function(inExtension: true, isStatic: false),
            .function(inExtension: true, isStatic: true),
            .subscript(inExtension: true, isStatic: false),
            .subscript(inExtension: true, isStatic: true),
            excluding: [],
            in: machO
        )

        // The members this image declares on a type another image defines,
        // with no extension context in their mangling (evolution proposal
        // `image-group-evolution`): SwiftUI's members of the types SwiftUICore
        // defines under `@_originallyDefinedIn(module: "SwiftUI", …)` mangle
        // like members of the type's own body. Only a definition of this image
        // gathers such members, so these belonged to none; they join the
        // extension members of their type instead.
        //
        // Only a struct, class or enum of one of this image's own Swift
        // modules qualifies, reached from its module through other nominal
        // types, and none this image defines or names as a protocol. The
        // image also carries other modules' members it never declared — the
        // standard library's inlinable code emitted into it, the importer's
        // `init?(rawValue:)` for a C enum — and the symbols of its own types
        // and protocols can carry a context their definitions do not gather by
        // name, a protocol's requirements for one. A stored instance property
        // cannot be declared outside its type's body, so none is taken.
        let namesDefinedInThisImage = Set(currentStorage.allTypeDefinitions.keys.map(\.name))
            .union(currentStorage.allProtocolDefinitions.keys.map(\.name))
        let swiftModuleNamesOfThisImage = Set(
            (currentStorage.allTypeDefinitions.keys.map(\.node) + currentStorage.allProtocolDefinitions.keys.map(\.node))
                .compactMap(Self.moduleName(of:))
        ).subtracting([CImportedModuleNames.objectiveC, CImportedModuleNames.cSynthesized])
        let membersOfOtherImagesTypes = await symbolIndexStore.memberSymbols(
            of: .allocator(inExtension: false),
            .variable(inExtension: false, isStatic: false, isStorage: false),
            .variable(inExtension: false, isStatic: true, isStorage: false),
            .variable(inExtension: false, isStatic: true, isStorage: true),
            .function(inExtension: false, isStatic: false),
            .function(inExtension: false, isStatic: true),
            .subscript(inExtension: false, isStatic: false),
            .subscript(inExtension: false, isStatic: true),
            excluding: namesDefinedInThisImage,
            in: machO
        )
        for (typeNodeKey, memberSymbolsByKind) in membersOfOtherImagesTypes {
            guard let moduleName = Self.moduleNameOfNominalTypeReachedThroughNominalTypes(typeNodeKey.reference),
                  swiftModuleNamesOfThisImage.contains(moduleName)
            else { continue }
            for (kind, memberSymbols) in memberSymbolsByKind {
                extensionMemberSymbolsByName[typeNodeKey, default: [:]][Self.extensionMemberKind(of: kind), default: []].append(contentsOf: memberSymbols)
            }
        }

        // The members an optimized image kept only another entry point of —
        // their `@objc` thunk, an initializer's initializing entry point —
        // join the real symbols as stand-ins (evolution proposal
        // `thunk-only-objc-members`).
        let memberSymbolsByName = StandInMemberSymbolBuilder.supplementingExtensionMembers(
            extensionMemberSymbolsByName,
            symbolIndexStore: symbolIndexStore,
            in: machO
        )

        var typeExtensionDefinitions: OrderedDictionary<ExtensionName, [ExtensionDefinition]> = [:]
        var protocolExtensionDefinitions: OrderedDictionary<ExtensionName, [ExtensionDefinition]> = [:]
        var typeAliasExtensionDefinitions: OrderedDictionary<ExtensionName, [ExtensionDefinition]> = [:]
        var typeExtensionCount = 0
        var protocolExtensionCount = 0
        var typeAliasExtensionCount = 0
        var failedExtensions = 0

        for (typeNodeKey, memberSymbols) in memberSymbolsByName {
            let node = typeNodeKey.reference
            // The async overload (upstream `DemanglingNode.print(using:) async`,
            // present since 0.5.1) suspends the task instead of blocking a
            // cooperative worker when the walk moves to a large-stack thread —
            // restoring the pre-migration `await node.print` semantics.
            let name = await node.print(using: .interfaceTypeBuilderOnly)
            // Node-matched: same-named private types collide on the stripped
            // printed name, and a name-only lookup could answer with the
            // sibling's kind (issue #115's family).
            guard let typeInfo = symbolIndexStore.typeInfo(for: name, node: node, in: machO) else {
                eventDispatcher.dispatch(.extensionTargetNotFound(targetName: name))
                continue
            }

            func extensionDefinition(of kind: ExtensionKind, for memberSymbolsByKind: OrderedDictionary<SwiftSymbolIndexStore.MemberKind, [DemangledSymbol]>, genericSignature: NodeReference?) throws -> ExtensionDefinition {
                let extensionDefinition = ExtensionDefinition(extensionName: .init(node: node, kind: kind), genericSignature: genericSignature, protocolConformance: nil)
                var memberCount = 0

                for (kind, memberSymbols) in memberSymbolsByKind {
                    switch kind {
                    case .allocator(inExtension: true):
                        let allocators = MemberDefinitionBuilder.allocators(for: memberSymbols.mapToAnnotatedSymbols())
                        extensionDefinition.allocators.append(contentsOf: allocators)
                        memberCount += allocators.count
                    case .variable(inExtension: true, isStatic: false, isStorage: false):
                        let variables = MemberDefinitionBuilder.variables(for: memberSymbols.mapToAnnotatedSymbols(), isGlobalOrStatic: false)
                        extensionDefinition.variables.append(contentsOf: variables)
                        memberCount += variables.count
                    case .function(inExtension: true, isStatic: false):
                        let functions = MemberDefinitionBuilder.functions(for: memberSymbols.mapToAnnotatedSymbols(), isGlobalOrStatic: false)
                        extensionDefinition.functions.append(contentsOf: functions)
                        memberCount += functions.count
                    case .variable(inExtension: true, isStatic: true, _):
                        let staticVariables = MemberDefinitionBuilder.variables(for: memberSymbols.mapToAnnotatedSymbols(), isGlobalOrStatic: true)
                        extensionDefinition.staticVariables.append(contentsOf: staticVariables)
                        memberCount += staticVariables.count
                    case .function(inExtension: true, isStatic: true):
                        let staticFunctions = MemberDefinitionBuilder.functions(for: memberSymbols.mapToAnnotatedSymbols(), isGlobalOrStatic: true)
                        extensionDefinition.staticFunctions.append(contentsOf: staticFunctions)
                        memberCount += staticFunctions.count
                    case .subscript(inExtension: true, isStatic: false):
                        let subscripts = MemberDefinitionBuilder.subscripts(for: memberSymbols.mapToAnnotatedSymbols(), isStatic: false)
                        extensionDefinition.subscripts.append(contentsOf: subscripts)
                        memberCount += subscripts.count
                    case .subscript(inExtension: true, isStatic: true):
                        let staticSubscripts = MemberDefinitionBuilder.subscripts(for: memberSymbols.mapToAnnotatedSymbols(), isStatic: true)
                        extensionDefinition.staticSubscripts.append(contentsOf: staticSubscripts)
                        memberCount += staticSubscripts.count
                    default:
                        break
                    }
                }

                // `@objc` / `@nonobjc` / `distributed` from the members' thunk
                // symbols — the same evidence `TypeDefinition.index` applies to
                // a type's own members; extension members never got it before.
                extensionDefinition.applyThunkAttributes(symbolIndexStore: symbolIndexStore, typeName: name, typeNode: node, in: machO)

                // `@objc @implementation` recognition (evolution proposal
                // `objc-implementation-class-recognition`): an extension of a
                // `__C` class that this image defines as a pure ObjC class object
                // with Swift evidence behind it IS the class body.
                if case .type(.class) = kind, let className = ObjCImplementationClasses.cImportedClassName(of: node) {
                    if let facts = ObjCImplementationClasses.facts(forClassNamed: className, in: machO) {
                        extensionDefinition.attachObjCImplementation(facts)
                        eventDispatcher.dispatch(.objcImplementationClassRecognized(context: SwiftIndexEvents.ObjCImplementationClassContext(className: className, evidence: facts.evidence.description, isInferred: facts.evidence.isInferred, instanceVariableCount: facts.instanceVariables.count, memberCount: memberCount)))
                    }
                    // The class's ObjC method table (evolution proposals
                    // `objc-ancestor-override-recovery` and
                    // `objc-member-selector-recovery`): an `@implementation`
                    // class has no Swift vtable, so the table is the only
                    // evidence of `@objc`, `override` and explicit selectors —
                    // and for a class this image does not define, the table
                    // holds the image's categories on it (a Swift `extension
                    // NSView` with `@objc` members). Nil when there is neither.
                    if let table = ObjCMembers.table(forObjCClassNamed: className, in: machO) {
                        extensionDefinition.applyObjCMembers(table)
                    }
                } else if case .type(.class) = kind, let qualifiedName = NodeTypeNaming.nominalQualifiedName(of: node.materialize()) {
                    // A Swift class's own extension: its `@objc` members
                    // compiled to a category on the class, which the table
                    // folds in — `@objc` (stripped thunks or not), an
                    // `override` of an ObjC-inherited member declared in the
                    // extension, an explicit selector.
                    if let table = ObjCMembers.table(forSwiftClassQualifiedName: qualifiedName, in: machO), !table.isEmpty {
                        extensionDefinition.applyObjCMembers(table)
                    }
                }

                extensionDefinition.recoverAccessLevels(in: machO)

                extensionDefinition.orderedMembers = OrderedMember.offsetOrdered(OrderedMember.allMembers(from: extensionDefinition))

                eventDispatcher.dispatch(.extensionCreated(context: SwiftIndexEvents.ExtensionContext(targetName: name, memberCount: memberCount)))
                return extensionDefinition
            }

            var memberSymbolsByGenericSignature: OrderedDictionary<NodeReference, OrderedDictionary<SwiftSymbolIndexStore.MemberKind, [DemangledSymbol]>> = [:]
            var memberSymbolsByKind: OrderedDictionary<SwiftSymbolIndexStore.MemberKind, [DemangledSymbol]> = [:]

            for (kind, memberSymbols) in memberSymbols {
                for memberSymbol in memberSymbols {
                    // Variables cannot carry a member-level `where` clause the
                    // way functions and subscripts can, so a constrained
                    // extension variable needs its own `extension … where …`
                    // block, keyed by signature. A signature none of whose
                    // children are requirement kinds would render a bare
                    // header visually identical to the catch-all block
                    // (evolution proposal 0007) — those fold into the
                    // catch-all instead of fragmenting.
                    if case .variable = kind, let genericSignature = Self.genericSignature(ofExtensionDeclaring: memberSymbol.demangledNode), !genericSignature.all(of: .requirementKinds).isEmpty {
                        memberSymbolsByGenericSignature[genericSignature, default: [:]][kind, default: []].append(memberSymbol)
                    } else {
                        memberSymbolsByKind[kind, default: []].append(memberSymbol)
                    }
                }
            }

            do {
                if let typeKind = typeInfo.kind.typeKind {
                    let extensionName = ExtensionName(node: node, kind: .type(typeKind))

                    for (node, memberSymbolsByKind) in memberSymbolsByGenericSignature {
                        try typeExtensionDefinitions[extensionName, default: []].append(extensionDefinition(of: .type(typeKind), for: memberSymbolsByKind, genericSignature: node))
                        typeExtensionCount += 1
                    }
                    if !memberSymbolsByKind.isEmpty {
                        try typeExtensionDefinitions[extensionName, default: []].append(extensionDefinition(of: .type(typeKind), for: memberSymbolsByKind, genericSignature: nil))
                        typeExtensionCount += 1
                    }

                } else if typeInfo.kind == .protocol {
                    let extensionName = ExtensionName(node: node, kind: .protocol)

                    for (node, memberSymbolsByKind) in memberSymbolsByGenericSignature {
                        try protocolExtensionDefinitions[extensionName, default: []].append(extensionDefinition(of: .protocol, for: memberSymbolsByKind, genericSignature: node))
                        protocolExtensionCount += 1
                    }
                    if !memberSymbolsByKind.isEmpty {
                        try protocolExtensionDefinitions[extensionName, default: []].append(extensionDefinition(of: .protocol, for: memberSymbolsByKind, genericSignature: nil))
                        protocolExtensionCount += 1
                    }
                } else {
                    let extensionName = ExtensionName(node: node, kind: .typeAlias)

                    for (node, memberSymbolsByKind) in memberSymbolsByGenericSignature {
                        try typeAliasExtensionDefinitions[extensionName, default: []].append(extensionDefinition(of: .typeAlias, for: memberSymbolsByKind, genericSignature: node))
                        typeAliasExtensionCount += 1
                    }
                    if !memberSymbolsByKind.isEmpty {
                        try typeAliasExtensionDefinitions[extensionName, default: []].append(extensionDefinition(of: .typeAlias, for: memberSymbolsByKind, genericSignature: nil))
                        typeAliasExtensionCount += 1
                    }
                }
            } catch {
                eventDispatcher.dispatch(.extensionCreationFailed(targetName: name, error: error))
                failedExtensions += 1
            }
        }

        // An `@objc @implementation` class none of whose members left a symbol
        // (a fully stripped image — the inferred tier's home turf) has no
        // extension for the loop above to recognize, yet the ObjC side still
        // knows it: give it an empty extension carrying the facts, so the
        // interface shows the class body and its stored properties instead of
        // nothing. Same-name definitions from the other producers merge into
        // it in `unifyExtensionContainers`.
        for facts in ObjCImplementationClasses.all(in: machO) {
            let classNode = Node.createTransient(kind: .class, children: [
                Node.createTransient(kind: .module, contents: .text(CImportedModuleNames.objectiveC)),
                Node.createTransient(kind: .identifier, contents: .text(facts.className)),
            ])
            let typeNode = InternedNodeReferenceCache.shared.reference(interning: Node.createTransient(kind: .type, child: classNode), in: machO)
            let extensionName = ExtensionName(node: typeNode, kind: .type(.class))
            guard typeExtensionDefinitions[extensionName] == nil else { continue }
            let extensionDefinition = ExtensionDefinition(extensionName: extensionName, genericSignature: nil, protocolConformance: nil)
            extensionDefinition.attachObjCImplementation(facts)
            typeExtensionDefinitions[extensionName] = [extensionDefinition]
            typeExtensionCount += 1
            eventDispatcher.dispatch(.objcImplementationClassRecognized(context: SwiftIndexEvents.ObjCImplementationClassContext(className: facts.className, evidence: facts.evidence.description, isInferred: facts.evidence.isInferred, instanceVariableCount: facts.instanceVariables.count, memberCount: 0)))
        }

        for (extensionName, typeExtensionDefinition) in typeExtensionDefinitions {
            currentStorage.typeExtensionDefinitions[extensionName, default: []].append(contentsOf: typeExtensionDefinition)
        }

        for (extensionName, protocolExtensionDefinition) in protocolExtensionDefinitions {
            currentStorage.protocolExtensionDefinitions[extensionName, default: []].append(contentsOf: protocolExtensionDefinition)
        }

        currentStorage.typeAliasExtensionDefinitions = typeAliasExtensionDefinitions

        // Surfaced here rather than logged where they happened: the index is
        // built in SwiftObjCInterop, below the event layer.
        for skippedClass in ObjCImplementationClasses.skipped(in: machO) {
            eventDispatcher.dispatch(.objcImplementationClassSkipped(className: skippedClass.className, reason: skippedClass.reason))
        }

        eventDispatcher.dispatch(.extensionIndexingCompleted(result: SwiftIndexEvents.ExtensionIndexingResult(typeExtensions: typeExtensionCount, protocolExtensions: protocolExtensionCount, typeAliasExtensions: typeAliasExtensionCount, failed: failedExtensions)))
    }

    /// The generic signature of the extension a variable is declared in, or
    /// `nil` when that extension carries none.
    ///
    /// Read off the variable's own context. A search of the whole tree meets
    /// the OUTERMOST signature first, and a type declared in a constrained
    /// extension brings one of its own: `extension Holder.Slot where Element:
    /// Comparable` was filed under the `Equatable` that `Slot`'s own
    /// extension asks for.
    private static func genericSignature(ofExtensionDeclaring variableSymbolNode: NodeReference) -> NodeReference? {
        guard let contextNode = variableSymbolNode.memberSubtree.first(of: .variable)?.children.first, contextNode.kind == .extension else { return nil }
        return contextNode.children.first(of: .dependentGenericSignature)
    }

    /// The module of the struct, class or enum `typeNode` names when its
    /// context is that module, possibly through other structs, classes and
    /// enums — no extension, protocol or function context on the way — and
    /// `nil` for any other shape. That is the only shape a member of a type
    /// another image defines can carry without an extension context of its
    /// own.
    private static func moduleNameOfNominalTypeReachedThroughNominalTypes(_ typeNode: NodeReference) -> String? {
        var currentNode: NodeReference? = typeNode.kind == .type ? typeNode.children.first : typeNode
        guard let nominalNode = currentNode, [.structure, .class, .enum].contains(nominalNode.kind) else { return nil }
        currentNode = nominalNode.children.first
        while let contextNode = currentNode {
            switch contextNode.kind {
            case .module:
                return contextNode.text
            case .structure, .class, .enum:
                currentNode = contextNode.children.first
            default:
                return nil
            }
        }
        return nil
    }

    /// The module a type or protocol name's node is declared in: the module
    /// at the root of its context chain, whatever contexts lie on the way.
    private static func moduleName(of nameNode: NodeReference) -> String? {
        var currentNode: NodeReference? = nameNode
        while let node = currentNode {
            if node.kind == .module {
                return node.text
            }
            currentNode = node.children.first
        }
        return nil
    }

    /// The extension-member counterpart of `kind`, under which a member of a
    /// type another image defines joins the extension members of that type.
    private static func extensionMemberKind(of kind: SwiftSymbolIndexStore.MemberKind) -> SwiftSymbolIndexStore.MemberKind {
        switch kind {
        case .allocator:
            .allocator(inExtension: true)
        case .constructor:
            .constructor(inExtension: true)
        case .subscript(_, let isStatic):
            .subscript(inExtension: true, isStatic: isStatic)
        case .variable(_, let isStatic, let isStorage):
            .variable(inExtension: true, isStatic: isStatic, isStorage: isStorage)
        case .function(_, let isStatic):
            .function(inExtension: true, isStatic: isStatic)
        case .deallocator, .destructor:
            kind
        }
    }

    private func indexGlobals() async throws {
        @Dependency(\.swiftSymbolIndexStore)
        var symbolIndexStore

        currentStorage.globalVariableDefinitions = MemberDefinitionBuilder.variables(for: symbolIndexStore.globalSymbols(of: .variable(isStorage: false), .variable(isStorage: true), in: machO).mapToAnnotatedSymbols(), isGlobalOrStatic: true)
        currentStorage.globalFunctionDefinitions = MemberDefinitionBuilder.functions(for: symbolIndexStore.globalSymbols(of: .function, in: machO).mapToAnnotatedSymbols(), isGlobalOrStatic: true)
        if let recovery = AccessLevelRecovery(in: machO) {
            recovery.fillAccessLevels(ofVariables: &currentStorage.globalVariableDefinitions)
            recovery.fillAccessLevels(ofFunctions: &currentStorage.globalFunctionDefinitions)
        }
    }

    // MARK: - Extension container unification (evolution proposal 0007)

    /// The (protocol, where-clause, retroactive) identity that decides whether
    /// two definitions filed under one `ExtensionName` are the same source
    /// container. Structurally keyed: the definitions' nodes may come from
    /// different stores (the interned image store vs `SymbolicDemangler` minis),
    /// where store-identity equality never matches.
    private struct ExtensionContainerIdentity: Hashable {
        let protocolNodeKey: StructuralNodeReferenceKey?
        let genericSignatureKey: StructuralNodeReferenceKey?
        let isRetroactive: Bool
    }

    /// Container unification, in two moves:
    ///
    /// 1. **Same-identity merge.** Within each bucket entry, definitions
    ///    sharing one `ExtensionContainerIdentity` are one source container
    ///    that different producers discovered separately (the nested-type
    ///    discovery and the member-symbol scan both file signature-less
    ///    blocks under the same name) — they merge into the first. Eager
    ///    definitions only: a conformance-backed definition resolves its
    ///    members lazily at print time, so merging one away here would lose
    ///    them silently.
    /// 2. **Protocol attachment.** A protocol's symbol-scan extension blocks
    ///    attach to `ProtocolDefinition.defaultImplementationExtensions`, so
    ///    the interface renders them trailing the protocol declaration — the
    ///    symbol scan is a superset of what the descriptor's per-requirement
    ///    default-implementation walk resolves (identical-code-folded
    ///    addresses lose members there), which is why the trailing copy used
    ///    to render FEWER members than the extensions-block copy of the same
    ///    block. The double emission collapses because the top-level printer
    ///    skips attached definitions; the definitions deliberately STAY in
    ///    the bucket — the ABI-diff layer snapshots containers from the
    ///    buckets, and removing them would drop the containers from
    ///    snapshots (the differ already groups same-key containers, so the
    ///    in-bucket merge does not change snapshot content either).
    private func unifyExtensionContainers() {
        currentStorage.typeExtensionDefinitions = mergingSameIdentityContainers(currentStorage.typeExtensionDefinitions)
        currentStorage.protocolExtensionDefinitions = mergingSameIdentityContainers(currentStorage.protocolExtensionDefinitions)
        currentStorage.typeAliasExtensionDefinitions = mergingSameIdentityContainers(currentStorage.typeAliasExtensionDefinitions)
        currentStorage.conformanceExtensionDefinitions = mergingSameIdentityContainers(currentStorage.conformanceExtensionDefinitions)

        // Keyed on `ExtensionName` — whose `Hashable` is STRUCTURAL over the
        // name node — not on the printed `.name` string: `.name` is printed
        // with `interfaceTypeBuilderOnly`, which strips private
        // discriminators, so two same-named `private protocol`s collapse onto
        // one key. Under a string key the map was last-wins and the
        // attachment below is an ASSIGNMENT, so the loser's whole bucket was
        // first flagged `isAttachedToProtocolDefinition` (which removes it
        // from the top-level extensions block) and then overwritten out of
        // `defaultImplementationExtensions` — its members vanished from the
        // output entirely, and which bucket lost depended on iteration order
        // (issue #115's family). `allProtocolDefinitions` already keys on the
        // structurally-hashed `ProtocolName`, so the two declarations are
        // distinct there; only this lookup table flattened them.
        var protocolDefinitionsByName: [ExtensionName: ProtocolDefinition] = [:]
        for (protocolName, protocolDefinition) in currentStorage.allProtocolDefinitions {
            protocolDefinitionsByName[protocolName.extensionName] = protocolDefinition
        }
        for (extensionName, definitions) in currentStorage.protocolExtensionDefinitions {
            guard let protocolDefinition = protocolDefinitionsByName[extensionName] else { continue }
            for definition in definitions {
                definition.isAttachedToProtocolDefinition = true
            }
            protocolDefinition.defaultImplementationExtensions = definitions
        }

        // The same for the `@objc` protocols declared in Swift, whose names
        // take a Swift protocol's `Type > Protocol` shape for this lookup.
        var objcProtocolDefinitionsByName: [ExtensionName: ObjCProtocolDefinition] = [:]
        for (protocolName, objcProtocolDefinition) in currentStorage.objcProtocolDefinitions {
            objcProtocolDefinitionsByName[protocolName.extensionName] = objcProtocolDefinition
        }
        for (extensionName, definitions) in currentStorage.protocolExtensionDefinitions {
            guard let objcProtocolDefinition = objcProtocolDefinitionsByName[extensionName] else { continue }
            for definition in definitions {
                definition.isAttachedToProtocolDefinition = true
            }
            objcProtocolDefinition.defaultImplementationExtensions = definitions
        }
    }

    private func mergingSameIdentityContainers(_ buckets: OrderedDictionary<ExtensionName, [ExtensionDefinition]>) -> OrderedDictionary<ExtensionName, [ExtensionDefinition]> {
        var result: OrderedDictionary<ExtensionName, [ExtensionDefinition]> = [:]
        for (extensionName, definitions) in buckets {
            var primaryByIdentity: [ExtensionContainerIdentity: ExtensionDefinition] = [:]
            var preservedDefinitions: [ExtensionDefinition] = []
            for definition in definitions {
                // Conformance-backed definitions resolve members lazily at
                // print time — merging one away here would lose them. Same-
                // identity conformance duplicates would mean duplicated
                // conformance records, which do not occur in practice.
                guard definition.protocolConformanceDescriptor == nil else {
                    preservedDefinitions.append(definition)
                    continue
                }
                let identity = ExtensionContainerIdentity(
                    protocolNodeKey: definition.conformingProtocolName.map { StructuralNodeReferenceKey($0.node) },
                    genericSignatureKey: definition.genericSignature.map { StructuralNodeReferenceKey($0) },
                    isRetroactive: definition.isRetroactive
                )
                if let primaryDefinition = primaryByIdentity[identity] {
                    primaryDefinition.absorbMembers(of: definition)
                } else {
                    primaryByIdentity[identity] = definition
                    preservedDefinitions.append(definition)
                }
            }
            result[extensionName] = preservedDefinitions
        }
        return result
    }
}

// MARK: - Current Storage Property Mappings

extension SwiftDeclarationIndexer {
    // The section-wrapper populations (`types` / `protocols` /
    // `protocolConformances` / `associatedTypes`) and the parsed-value keyed
    // maps that used to be projected here are indexing transients since
    // evolution proposal 0002 — released when `prepare()` finishes, so they
    // no longer have a public projection. The name-level maps below are the
    // retained conformance facts.

    @inlinable
    public var conformingProtocolNamesByTypeName: OrderedDictionary<TypeName, OrderedSet<ProtocolName>> { currentStorage.conformingProtocolNamesByTypeName }

    @inlinable
    public var conformingTypesByProtocolName: OrderedDictionary<ProtocolName, OrderedSet<TypeName>> { currentStorage.conformingTypesByProtocolName }

    @inlinable
    public var rootTypeDefinitions: OrderedDictionary<TypeName, TypeDefinition> { currentStorage.rootTypeDefinitions }

    @inlinable
    public var allTypeDefinitions: OrderedDictionary<TypeName, TypeDefinition> { currentStorage.allTypeDefinitions }

    @inlinable
    public var rootProtocolDefinitions: OrderedDictionary<ProtocolName, ProtocolDefinition> { currentStorage.rootProtocolDefinitions }

    @inlinable
    public var allProtocolDefinitions: OrderedDictionary<ProtocolName, ProtocolDefinition> { currentStorage.allProtocolDefinitions }

    /// The image's `@objc` protocols declared in Swift (evolution proposal
    /// `swift-declared-objc-protocols`), in field-descriptor order.
    @inlinable
    public var objcProtocolDefinitions: OrderedDictionary<ProtocolName, ObjCProtocolDefinition> { currentStorage.objcProtocolDefinitions }

    @inlinable
    public var typeExtensionDefinitions: OrderedDictionary<ExtensionName, [ExtensionDefinition]> { currentStorage.typeExtensionDefinitions }

    @inlinable
    public var protocolExtensionDefinitions: OrderedDictionary<ExtensionName, [ExtensionDefinition]> { currentStorage.protocolExtensionDefinitions }

    @inlinable
    public var typeAliasExtensionDefinitions: OrderedDictionary<ExtensionName, [ExtensionDefinition]> { currentStorage.typeAliasExtensionDefinitions }

    @inlinable
    public var conformanceExtensionDefinitions: OrderedDictionary<ExtensionName, [ExtensionDefinition]> { currentStorage.conformanceExtensionDefinitions }

    /// The Objective-C protocols the image's extensions of other modules'
    /// classes adopt (evolution proposal `swift-declared-objc-protocols`),
    /// in category-list order: no conformance record names them, so no
    /// conformance extension carries them.
    @inlinable
    public var objcCategoryConformances: [ObjCCategoryConformance] { currentStorage.objcCategoryConformances }

    @inlinable
    public var globalVariableDefinitions: [VariableDefinition] { currentStorage.globalVariableDefinitions }

    @inlinable
    public var globalFunctionDefinitions: [FunctionDefinition] { currentStorage.globalFunctionDefinitions }
}

// MARK: - All Storage Property Mappings (Current + SubIndexers)

// The merged "all*" aggregates fan out across the entire sub-indexer tree, which
// makes them expensive to recompute. They were the dominant O(n²) hotspot in
// callers that read these properties inside per-type loops. We memoize them on
// the indexer; the cache is invalidated whenever `prepare()`, `addSubIndexer`,
// or `removeSubIndexer` runs. After `prepare()` the indexer is treated as
// effectively read-only — modifying a sub-indexer in place after a parent has
// populated its cache will not propagate, so reorganize hierarchies before the
// first read.
extension SwiftDeclarationIndexer {
    public var allConformingProtocolNamesByTypeName: OrderedDictionary<TypeName, OrderedSet<ProtocolName>> {
        if let cached = allStorageCache.allConformingProtocolNamesByTypeName { return cached }
        var result = currentStorage.conformingProtocolNamesByTypeName
        for subIndexer in subIndexers {
            for (typeName, protocolNames) in subIndexer.allConformingProtocolNamesByTypeName {
                result[typeName, default: []].formUnion(protocolNames)
            }
        }
        allStorageCache.allConformingProtocolNamesByTypeName = result
        return result
    }

    public var allConformingTypesByProtocolName: OrderedDictionary<ProtocolName, OrderedSet<MachOIndexedValue<MachO, TypeName>>> {
        if let cached = allStorageCache.allConformingTypesByProtocolName { return cached }
        var result: OrderedDictionary<ProtocolName, OrderedSet<MachOIndexedValue<MachO, TypeName>>> = [:]
        for (protocolName, typeNames) in currentStorage.conformingTypesByProtocolName {
            result[protocolName] = OrderedSet(typeNames.map { .init(machO: machO, value: $0) })
        }
        for subIndexer in subIndexers {
            for (protocolName, typeNames) in subIndexer.allConformingTypesByProtocolName {
                result[protocolName, default: []].formUnion(typeNames)
            }
        }
        allStorageCache.allConformingTypesByProtocolName = result
        return result
    }

    public var allRootTypeDefinitions: OrderedDictionary<TypeName, MachOIndexedValue<MachO, TypeDefinition>> {
        if let cached = allStorageCache.allRootTypeDefinitions { return cached }
        var result = currentStorage.rootTypeDefinitions.mapValues { MachOIndexedValue(machO: machO, value: $0) }
        for subIndexer in subIndexers {
            result.merge(subIndexer.allRootTypeDefinitions) { current, _ in current }
        }
        allStorageCache.allRootTypeDefinitions = result
        return result
    }

    public var allAllTypeDefinitions: OrderedDictionary<TypeName, MachOIndexedValue<MachO, TypeDefinition>> {
        if let cached = allStorageCache.allAllTypeDefinitions { return cached }
        var result = currentStorage.allTypeDefinitions.mapValues { MachOIndexedValue(machO: machO, value: $0) }
        for subIndexer in subIndexers {
            result.merge(subIndexer.allAllTypeDefinitions) { current, _ in current }
        }
        allStorageCache.allAllTypeDefinitions = result
        return result
    }

    public var allRootProtocolDefinitions: OrderedDictionary<ProtocolName, MachOIndexedValue<MachO, ProtocolDefinition>> {
        if let cached = allStorageCache.allRootProtocolDefinitions { return cached }
        var result = currentStorage.rootProtocolDefinitions.mapValues { MachOIndexedValue(machO: machO, value: $0) }
        for subIndexer in subIndexers {
            result.merge(subIndexer.allRootProtocolDefinitions) { current, _ in current }
        }
        allStorageCache.allRootProtocolDefinitions = result
        return result
    }

    public var allAllProtocolDefinitions: OrderedDictionary<ProtocolName, MachOIndexedValue<MachO, ProtocolDefinition>> {
        if let cached = allStorageCache.allAllProtocolDefinitions { return cached }
        var result = currentStorage.allProtocolDefinitions.mapValues { MachOIndexedValue(machO: machO, value: $0) }
        for subIndexer in subIndexers {
            result.merge(subIndexer.allAllProtocolDefinitions) { prevValue, nextValue in prevValue }
        }
        allStorageCache.allAllProtocolDefinitions = result
        return result
    }

    public var allObjCProtocolDefinitions: OrderedDictionary<ProtocolName, MachOIndexedValue<MachO, ObjCProtocolDefinition>> {
        if let cached = allStorageCache.allObjCProtocolDefinitions { return cached }
        var result = currentStorage.objcProtocolDefinitions.mapValues { MachOIndexedValue(machO: machO, value: $0) }
        for subIndexer in subIndexers {
            result.merge(subIndexer.allObjCProtocolDefinitions) { current, _ in current }
        }
        allStorageCache.allObjCProtocolDefinitions = result
        return result
    }

    public var allTypeExtensionDefinitions: OrderedDictionary<ExtensionName, [MachOIndexedValue<MachO, ExtensionDefinition>]> {
        if let cached = allStorageCache.allTypeExtensionDefinitions { return cached }
        var result: OrderedDictionary<ExtensionName, [MachOIndexedValue<MachO, ExtensionDefinition>]> = currentStorage.typeExtensionDefinitions.mapValues { $0.map { .init(machO: machO, value: $0) } }
        for subIndexer in subIndexers {
            for (extensionName, definitions) in subIndexer.allTypeExtensionDefinitions {
                result[extensionName, default: []].append(contentsOf: definitions)
            }
        }
        allStorageCache.allTypeExtensionDefinitions = result
        return result
    }

    public var allProtocolExtensionDefinitions: OrderedDictionary<ExtensionName, [MachOIndexedValue<MachO, ExtensionDefinition>]> {
        if let cached = allStorageCache.allProtocolExtensionDefinitions { return cached }
        var result: OrderedDictionary<ExtensionName, [MachOIndexedValue<MachO, ExtensionDefinition>]> = currentStorage.protocolExtensionDefinitions.mapValues { $0.map { .init(machO: machO, value: $0) } }
        for subIndexer in subIndexers {
            for (extensionName, definitions) in subIndexer.allProtocolExtensionDefinitions {
                result[extensionName, default: []].append(contentsOf: definitions)
            }
        }
        allStorageCache.allProtocolExtensionDefinitions = result
        return result
    }

    public var allTypeAliasExtensionDefinitions: OrderedDictionary<ExtensionName, [MachOIndexedValue<MachO, ExtensionDefinition>]> {
        if let cached = allStorageCache.allTypeAliasExtensionDefinitions { return cached }
        var result: OrderedDictionary<ExtensionName, [MachOIndexedValue<MachO, ExtensionDefinition>]> = currentStorage.typeAliasExtensionDefinitions.mapValues { $0.map { .init(machO: machO, value: $0) } }
        for subIndexer in subIndexers {
            for (extensionName, definitions) in subIndexer.allTypeAliasExtensionDefinitions {
                result[extensionName, default: []].append(contentsOf: definitions)
            }
        }
        allStorageCache.allTypeAliasExtensionDefinitions = result
        return result
    }

    public var allConformanceExtensionDefinitions: OrderedDictionary<ExtensionName, [MachOIndexedValue<MachO, ExtensionDefinition>]> {
        if let cached = allStorageCache.allConformanceExtensionDefinitions { return cached }
        var result: OrderedDictionary<ExtensionName, [MachOIndexedValue<MachO, ExtensionDefinition>]> = currentStorage.conformanceExtensionDefinitions.mapValues { $0.map { .init(machO: machO, value: $0) } }
        for subIndexer in subIndexers {
            for (extensionName, definitions) in subIndexer.allConformanceExtensionDefinitions {
                result[extensionName, default: []].append(contentsOf: definitions)
            }
        }
        allStorageCache.allConformanceExtensionDefinitions = result
        return result
    }

    public var allGlobalVariableDefinitions: [MachOIndexedValue<MachO, VariableDefinition>] {
        if let cached = allStorageCache.allGlobalVariableDefinitions { return cached }
        let result = currentStorage.globalVariableDefinitions.map { MachOIndexedValue(machO: machO, value: $0) } + subIndexers.flatMap { $0.allGlobalVariableDefinitions }
        allStorageCache.allGlobalVariableDefinitions = result
        return result
    }

    public var allGlobalFunctionDefinitions: [MachOIndexedValue<MachO, FunctionDefinition>] {
        if let cached = allStorageCache.allGlobalFunctionDefinitions { return cached }
        let result = currentStorage.globalFunctionDefinitions.map { MachOIndexedValue(machO: machO, value: $0) } + subIndexers.flatMap { $0.allGlobalFunctionDefinitions }
        allStorageCache.allGlobalFunctionDefinitions = result
        return result
    }
}

// MARK: - Statistics

// Answered from the `PreparationStatistics` snapshot frozen at the end of
// `prepare()` — the backing arrays are indexing transients released there
// (evolution proposal 0002), so reading them directly would return 0 for
// the accessors' whole useful lifetime.
extension SwiftDeclarationIndexer {
    @inlinable
    public var numberOfTypes: Int { currentStorage.preparationStatistics.numberOfTypes }

    @inlinable
    public var numberOfEnums: Int { currentStorage.preparationStatistics.numberOfEnums }

    @inlinable
    public var numberOfStructs: Int { currentStorage.preparationStatistics.numberOfStructs }

    @inlinable
    public var numberOfClasses: Int { currentStorage.preparationStatistics.numberOfClasses }

    @inlinable
    public var numberOfProtocols: Int { currentStorage.preparationStatistics.numberOfProtocols }

    @inlinable
    public var numberOfProtocolConformances: Int { currentStorage.preparationStatistics.numberOfProtocolConformances }
}
