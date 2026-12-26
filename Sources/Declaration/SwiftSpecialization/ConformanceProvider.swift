@_spi(Support) import SwiftIndexing
import SwiftDeclaration
import Foundation
import MachOSwiftSection
import OrderedCollections
@_spi(Internals) import Demangling
@_spi(Internals) import SwiftInspection
import BinaryParseSupport

// MARK: - ConformanceProvider Protocol

/// Protocol for providing type conformance information
public protocol ConformanceProvider: Sendable {
    /// Find all types that conform to a given protocol
    /// - Parameter protocolName: The protocol to search for conformances
    /// - Returns: Array of type names that conform to the protocol
    func types(conformingTo protocolName: ProtocolName) -> [TypeName]

    /// Check if a type conforms to a protocol
    /// - Parameters:
    ///   - typeName: The type to check
    ///   - protocolName: The protocol to check against
    /// - Returns: True if the type conforms to the protocol
    func doesType(_ typeName: TypeName, conformTo protocolName: ProtocolName) -> Bool

    /// Get all protocols that a type conforms to
    /// - Parameter typeName: The type to query
    /// - Returns: Array of protocol names the type conforms to
    func conformances(of typeName: TypeName) -> [ProtocolName]

    /// Get all indexed type names
    var allTypeNames: [TypeName] { get }

    /// Get type definition if available
    func typeDefinition(for typeName: TypeName) -> TypeDefinition?

    /// Get image path for a type
    func imagePath(for typeName: TypeName) -> String?

    /// Returns `baseClassName` together with every direct or transitive
    /// subclass of it that the provider knows about. The base class itself
    /// is always the first element when the provider recognises it (the
    /// `T: T` case trivially satisfies `T: BaseClass`); an empty result
    /// means the provider has no information about this type, not that it
    /// has no subclasses.
    ///
    /// Used by `findCandidates` to narrow `<A: BaseClass>` candidate
    /// lists. Default implementation returns `[]`, so providers that have
    /// no class-hierarchy knowledge degrade to "show every candidate"
    /// without breaking the contract.
    func subclasses(of baseClassName: TypeName) -> [TypeName]

    /// What the provider knows of the class `className` inherits from
    /// directly — the link the offline base-class check walks up (evolution
    /// proposal `offline-generic-specialization`). Default `.unknown`: a
    /// provider without class-hierarchy knowledge proves nothing either way.
    func superclassLink(of className: TypeName) -> SuperclassLink

    /// Whether the conformance of `typeName` to `protocolName` that the
    /// provider records holds only under conditions — `Array: Hashable where
    /// Element: Hashable`. Such a record, kept under the type's unbound name,
    /// proves nothing for one instantiation, so the offline check does not
    /// take it for proof (evolution proposal `offline-generic-specialization`).
    /// Default `false`: the record stands for the conformance, as
    /// `doesType(_:conformTo:)` has always read it.
    func isConditionalConformance(of typeName: TypeName, to protocolName: ProtocolName) -> Bool
}

/// A class's direct superclass, as a `ConformanceProvider` knows it.
public enum SuperclassLink: Sendable, Equatable {
    /// The provider describes the class, and it inherits from this class.
    case inherits(from: TypeName)
    /// The provider describes the class, and it has no superclass.
    case root
    /// The provider holds no description of the class: an Objective-C
    /// class, or a class of an image it does not index.
    case unknown
}

// MARK: - Default Implementations

extension ConformanceProvider {
    /// Find types that conform to all specified protocols
    public func types(conformingToAll protocols: [ProtocolName]) -> [TypeName] {
        guard let first = protocols.first else { return allTypeNames }

        var result = Set(types(conformingTo: first))
        for proto in protocols.dropFirst() {
            result.formIntersection(types(conformingTo: proto))
        }
        return Array(result)
    }

    /// Check if a type conforms to all specified protocols
    public func doesType(_ typeName: TypeName, conformToAll protocols: [ProtocolName]) -> Bool {
        protocols.allSatisfy { doesType(typeName, conformTo: $0) }
    }

    /// Default conservative implementation — providers that do not index
    /// class hierarchy information return an empty list, signalling
    /// "unknown" rather than "no subclasses". `findCandidates` interprets
    /// the empty result as "do not narrow", keeping the existing
    /// "show every candidate" behaviour for non-indexer providers.
    public func subclasses(of baseClassName: TypeName) -> [TypeName] {
        []
    }

    public func superclassLink(of className: TypeName) -> SuperclassLink {
        .unknown
    }

    public func isConditionalConformance(of typeName: TypeName, to protocolName: ProtocolName) -> Bool {
        false
    }
}

// MARK: - IndexerConformanceProvider

/// ConformanceProvider implementation backed by SwiftDeclarationIndexer.
///
/// **Preparation contract.** The wrapped `SwiftDeclarationIndexer` must have
/// completed `prepare()` before this provider is queried — `findCandidates`
/// reads `allConformingTypesByProtocolName` / `allAllTypeDefinitions`, which
/// the indexer populates lazily during preparation. The class is marked
/// `@unchecked Sendable` to keep the API ergonomic when stored on a long-
/// lived `GenericSpecializer`, but it does *not* protect against concurrent
/// reads while preparation is still mutating the indexer's storage; callers
/// must order `await indexer.prepare()` before passing the indexer here.
///
/// Note: This type is marked as `@_spi(Support)` because it depends on
/// `SwiftDeclarationIndexer`, which is also SPI. Use the factory initializer
/// on `GenericSpecializer` to create instances.
@_spi(Support)
public final class IndexerConformanceProvider<MachO: MachOSwiftSectionRepresentableWithCache>: @unchecked Sendable {
    private let indexer: SwiftDeclarationIndexer<MachO>

    /// Lazy cache: superclass canonical-name string → array of direct
    /// subclass `TypeName`s. Keyed by `TypeName.name` rather than the
    /// `TypeName` itself because demangling the same class through two
    /// different mangled-name sources (parameter constraint RHS vs. a
    /// child class's `superclassType` link) can produce nominally
    /// equivalent `Node` trees that hash differently — e.g. when one
    /// side resolves a symbolic reference and the other doesn't, or
    /// when caches keep distinct `Node` instances. The print string
    /// (`TypeName.name`, "Module.Type") is stable across both paths.
    ///
    /// Merged from the inheritance table of every image the indexer reaches,
    /// and kept together with the storages those tables came from: a
    /// sub-indexer added or removed, or an image prepared again, changes the
    /// storages, and the next query merges anew.
    private final class SubclassCache: @unchecked Sendable {
        private var mergedHierarchy: ClassHierarchy?
        private var mergedTableStorages: [ImageTableStorage<ClassInheritanceTable>] = []
        private let lock = NSLock()

        /// The hierarchy, if it was merged from exactly `tableStorages`.
        func hierarchy(mergedFrom tableStorages: [ImageTableStorage<ClassInheritanceTable>]) -> ClassHierarchy? {
            guard mergedTableStorages.elementsEqual(tableStorages, by: ===) else { return nil }
            return mergedHierarchy
        }

        func store(_ hierarchy: ClassHierarchy, mergedFrom tableStorages: [ImageTableStorage<ClassInheritanceTable>]) {
            mergedHierarchy = hierarchy
            mergedTableStorages = tableStorages
        }

        func withLock<Value>(_ body: (SubclassCache) -> Value) -> Value {
            lock.lock()
            defer { lock.unlock() }
            return body(self)
        }
    }

    /// The direct subclasses of a class by its name, and every indexed class's
    /// direct superclass by the class's name: the same links, read both ways.
    private typealias ClassHierarchy = (directChildrenByParentName: [String: [TypeName]], superclassLinkByClassName: [String: SuperclassLink])

    private let subclassCache = SubclassCache()

    public init(indexer: SwiftDeclarationIndexer<MachO>) {
        self.indexer = indexer
    }
}

@_spi(Support)
extension IndexerConformanceProvider: ConformanceProvider {
    public func types(conformingTo protocolName: ProtocolName) -> [TypeName] {
        (indexer.allConformingTypesByProtocolName[protocolName] ?? []).map(\.value)
    }

    public func doesType(_ typeName: TypeName, conformTo protocolName: ProtocolName) -> Bool {
        indexer.allConformingProtocolNamesByTypeName[typeName]?.contains(protocolName) == true
    }

    public func conformances(of typeName: TypeName) -> [ProtocolName] {
        Array(indexer.allConformingProtocolNamesByTypeName[typeName] ?? [])
    }

    public var allTypeNames: [TypeName] {
        Array(indexer.allAllTypeDefinitions.keys)
    }

    public func typeDefinition(for typeName: TypeName) -> TypeDefinition? {
        indexer.allAllTypeDefinitions[typeName]?.value
    }

    public func imagePath(for typeName: TypeName) -> String? {
        indexer.allAllTypeDefinitions[typeName]?.machO.imagePath
    }

    public func subclasses(of baseClassName: TypeName) -> [TypeName] {
        // baseClass requirement is irrelevant for non-class subjects —
        // return empty so callers can fall back to "do not narrow".
        guard baseClassName.kind == .class else { return [] }

        let directChildren = classHierarchy().directChildrenByParentName

        // BFS over the parent → direct-subclasses graph, keyed by
        // canonical name string. Result list still uses `TypeName`s
        // (preserving the public API) — the string indirection is
        // internal to the cache.
        var result: [TypeName] = [baseClassName]
        var seenNames: Set<String> = [baseClassName.name]
        var queueNames: [String] = [baseClassName.name]
        while !queueNames.isEmpty {
            let current = queueNames.removeFirst()
            for child in directChildren[current] ?? [] {
                if seenNames.insert(child.name).inserted {
                    result.append(child)
                    queueNames.append(child.name)
                }
            }
        }
        return result
    }

    public func superclassLink(of className: TypeName) -> SuperclassLink {
        guard className.kind == .class else { return .unknown }
        return classHierarchy().superclassLinkByClassName[className.name] ?? .unknown
    }

    /// Read off the conformance's own descriptor, which the conformance
    /// extension the indexer built for it keeps: its conditional requirements
    /// are counted in the flags.
    public func isConditionalConformance(of typeName: TypeName, to protocolName: ProtocolName) -> Bool {
        (indexer.allConformanceExtensionDefinitions[typeName.extensionName] ?? []).contains { entry in
            entry.value.conformingProtocolName == protocolName
                && (entry.value.protocolConformanceDescriptor?.flags.numConditionalRequirements ?? 0) > 0
        }
    }

    /// Merge (or fetch from cache) the parent-name → direct-subclasses map,
    /// and the class-name → superclass map that reads the same links the other
    /// way, from the `ClassInheritanceTable` of every image the indexer
    /// reaches. Lock-protected so concurrent first-callers don't both pay for
    /// the merge.
    ///
    /// Building a missing table demangles and prints for every class of its
    /// image, the merge prints every class's name, and a host calls the
    /// specializer synchronously — RuntimeViewer from an actor, on a 512 KB
    /// cooperative thread, where each of those calls would hop to a large-stack
    /// worker on its own with a lock held. So a miss moves to a large stack
    /// first, in one hop, and takes the locks there: the work runs inline under
    /// them and nothing hops while one is held. A hit takes the locks briefly
    /// and never hops.
    private func classHierarchy() -> ClassHierarchy {
        let tableSources = indexer.allClassInheritanceTableSources
        let tableStorages = tableSources.map(\.storage)
        if let cachedHierarchy = subclassCache.withLock({ $0.hierarchy(mergedFrom: tableStorages) }) {
            return cachedHierarchy
        }
        return StackSafeExecutor.withLargeStack {
            let tables = tableSources.map(\.table)
            return self.subclassCache.withLock { cache in
                if let mergedHierarchy = cache.hierarchy(mergedFrom: tableStorages) {
                    return mergedHierarchy
                }
                let mergedHierarchy = Self.mergedHierarchy(of: tables)
                cache.store(mergedHierarchy, mergedFrom: tableStorages)
                return mergedHierarchy
            }
        }
    }

    /// Both maps over `tables`. A class two images list counts once, as the
    /// first of them describes it — the rule `allAllTypeDefinitions` merges by.
    private static func mergedHierarchy(of tables: [ClassInheritanceTable]) -> ClassHierarchy {
        var directChildrenByParentName: [String: [TypeName]] = [:]
        var superclassLinkByClassName: [String: SuperclassLink] = [:]
        var mergedClassNames: Set<TypeName> = []
        for table in tables {
            for (className, superclass) in table.superclassesByClassName {
                guard mergedClassNames.insert(className).inserted else { continue }
                switch superclass {
                case .root:
                    superclassLinkByClassName[className.name] = .root
                case .unreadable:
                    // No entry: the link stays unknown, proving nothing.
                    continue
                case .inherits(let inheritedClass):
                    directChildrenByParentName[inheritedClass.qualifiedName, default: []].append(className)
                    superclassLinkByClassName[className.name] = .inherits(from: inheritedClass.typeName)
                }
            }
        }
        return (directChildrenByParentName, superclassLinkByClassName)
    }
}

// MARK: - CompositeConformanceProvider

/// ConformanceProvider that combines multiple providers
public struct CompositeConformanceProvider: ConformanceProvider {
    private let providers: [any ConformanceProvider]

    public init(providers: [any ConformanceProvider]) {
        self.providers = providers
    }

    public func types(conformingTo protocolName: ProtocolName) -> [TypeName] {
        var seen = Set<TypeName>()
        var result: [TypeName] = []
        for provider in providers {
            for typeName in provider.types(conformingTo: protocolName) {
                if seen.insert(typeName).inserted {
                    result.append(typeName)
                }
            }
        }
        return result
    }

    public func doesType(_ typeName: TypeName, conformTo protocolName: ProtocolName) -> Bool {
        providers.contains { $0.doesType(typeName, conformTo: protocolName) }
    }

    public func conformances(of typeName: TypeName) -> [ProtocolName] {
        var seen = Set<ProtocolName>()
        var result: [ProtocolName] = []
        for provider in providers {
            for proto in provider.conformances(of: typeName) {
                if seen.insert(proto).inserted {
                    result.append(proto)
                }
            }
        }
        return result
    }

    public var allTypeNames: [TypeName] {
        var seen = Set<TypeName>()
        var result: [TypeName] = []
        for provider in providers {
            for typeName in provider.allTypeNames {
                if seen.insert(typeName).inserted {
                    result.append(typeName)
                }
            }
        }
        return result
    }

    public func typeDefinition(for typeName: TypeName) -> TypeDefinition? {
        for provider in providers {
            if let def = provider.typeDefinition(for: typeName) {
                return def
            }
        }
        return nil
    }

    public func imagePath(for typeName: TypeName) -> String? {
        for provider in providers {
            if let path = provider.imagePath(for: typeName) {
                return path
            }
        }
        return nil
    }

    public func subclasses(of baseClassName: TypeName) -> [TypeName] {
        // Merge subclass lists from every provider; dedupe across them
        // (a class may legitimately surface in multiple sub-indexers when
        // images overlap or conformances are restated).
        var seen = Set<TypeName>()
        var result: [TypeName] = []
        for provider in providers {
            for subclass in provider.subclasses(of: baseClassName) {
                if seen.insert(subclass).inserted {
                    result.append(subclass)
                }
            }
        }
        return result
    }

    /// The first provider that describes the class answers: a class lives in
    /// one image, so at most one sub-indexer knows its superclass link.
    public func superclassLink(of className: TypeName) -> SuperclassLink {
        for provider in providers {
            let link = provider.superclassLink(of: className)
            if link != .unknown { return link }
        }
        return .unknown
    }

    public func isConditionalConformance(of typeName: TypeName, to protocolName: ProtocolName) -> Bool {
        providers.contains { $0.isConditionalConformance(of: typeName, to: protocolName) }
    }
}

// MARK: - EmptyConformanceProvider

/// Empty provider for testing or when no conformance info is available
public struct EmptyConformanceProvider: ConformanceProvider {
    public init() {}

    public func types(conformingTo protocolName: ProtocolName) -> [TypeName] { [] }
    public func doesType(_ typeName: TypeName, conformTo protocolName: ProtocolName) -> Bool { false }
    public func conformances(of typeName: TypeName) -> [ProtocolName] { [] }
    public var allTypeNames: [TypeName] { [] }
    public func typeDefinition(for typeName: TypeName) -> TypeDefinition? { nil }
    public func imagePath(for typeName: TypeName) -> String? { nil }
}
