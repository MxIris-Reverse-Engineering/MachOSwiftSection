import Foundation
@_spi(Internals) import Demangling
import MachOKit
import MachOFoundation
import SwiftSymbols
@_spi(Internals) import MachOCaches

/// What a wrapper type's `wrappedValue` accessor symbols say about it.
public struct PropertyWrapperEvidence: Sendable {
    /// The `wrappedValue` property's type as declared on the wrapper, generic
    /// parameters unsubstituted (`A` for `State<A>`), or `nil` when the
    /// accessor symbol did not demangle to a variable.
    public let wrappedValueTypeNode: Node?

    /// Whether `wrappedValue` has a `set` or `modify` accessor, which is
    /// what decides whether the wrapped property is settable.
    public let hasSetter: Bool

    public init(wrappedValueTypeNode: Node?, hasSetter: Bool) {
        self.wrappedValueTypeNode = wrappedValueTypeNode
        self.hasSetter = hasSetter
    }
}

/// The accessor forms a `wrappedValue` symbol takes, read off its demangled
/// tree (`global → getter | setter | modifyAccessor → variable → type`;
/// SE-0507's `borrow` reads like a getter, its `mutate` writes like a setter).
public enum WrappedValueAccessorSymbol {
    public struct Shape: Sendable {
        public let isSetter: Bool
        public let typeNode: Node?
    }

    /// `nil` when `symbolNode` is not an accessor of a variable named
    /// `wrappedValue`, or is one another module added to the type.
    ///
    /// `@propertyWrapper` is written on the type's declaration and needs a
    /// `wrappedValue` from the declaring module, so an extension elsewhere
    /// makes no wrapper: SwiftUICore extends `Swift.Optional` with one, and
    /// every stored `_x: T?` of the image read as wrapper storage.
    public static func shape(of symbolNode: Node) -> Shape? {
        var node = symbolNode
        var isSetter = false
        for _ in 0 ..< 4 where node.kind != .variable {
            switch node.kind {
            case .global:
                guard let next = node.firstChild else { return nil }
                node = next
            case .getter, .borrowAccessor, .static:
                guard let next = node.firstChild else { return nil }
                node = next
            case .setter, .modifyAccessor, .mutateAccessor:
                isSetter = true
                guard let next = node.firstChild else { return nil }
                node = next
            default:
                return nil
            }
        }
        guard node.kind == .variable, node.children.first(where: { $0.kind == .identifier })?.text == "wrappedValue",
              !isDeclaredInExtensionOfAnotherModulesType(node)
        else { return nil }
        return Shape(isSetter: isSetter, typeNode: node.children.first(where: { $0.kind == .type }))
    }

    /// Whether the variable's context is an `extension(module, extendedType,
    /// ?genericSignature)` written outside the module declaring the extended
    /// type. A type whose module the tree does not say counts as the
    /// extension's own.
    private static func isDeclaredInExtensionOfAnotherModulesType(_ variableNode: Node) -> Bool {
        guard let extensionNode = variableNode.firstChild, extensionNode.kind == .extension,
              let extendingModuleName = extensionNode.firstChild?.text,
              let extendedTypeNode = extensionNode.children.at(1),
              let extendedTypeModuleName = moduleName(declaring: extendedTypeNode)
        else { return false }
        return extendedTypeModuleName != extendingModuleName
    }

    /// The module a type is declared in, through its enclosing contexts; a
    /// type declared in an extension belongs to the extension's module, which
    /// is that node's first child too.
    private static func moduleName(declaring typeNode: Node) -> String? {
        var context: Node? = typeNode
        while let current = context {
            if current.kind == .module { return current.text }
            context = current.firstChild
        }
        return nil
    }
}

/// Answers "is this nominal type a property wrapper" for one image from the
/// export tries the image can see — its own and its dependency closure's —
/// without demangling anything but the hits: a wrapper exports the accessors
/// of its `wrappedValue` (`$s7SwiftUI5StateV12wrappedValuexvM` and friends),
/// and the export trie is searched by the wrapper's mangled context prefix.
/// This is the cross-image half of wrapped-property recovery; the image's
/// own symbol index (which also knows internal wrappers) is consulted first
/// by `TypeDefinition`, and this catalog is the fallback for a wrapper
/// defined elsewhere (SwiftUI's `@State` used in an app). The dependency
/// closure is built once, on the first cross-image lookup, and every verdict
/// is memoized by prefix.
///
/// A catalog is built per image by `PropertyWrapperTypeCatalogStore` — the
/// indexer registers one with its configured search paths when it prepares,
/// and an image nobody prepared gets one over the system dyld shared cache.
public final class PropertyWrapperTypeCatalog: @unchecked Sendable {
    /// The exported symbol names starting with a prefix, for one image.
    public typealias ExportedSymbolNamesLookup = @Sendable (_ prefix: String) -> [String]

    private let rootLookup: ExportedSymbolNamesLookup?
    private let makeDependencyLookups: @Sendable () -> [ExportedSymbolNamesLookup]

    /// Guards `memoizedEvidenceByPrefix` only, and is held only to read or
    /// insert a verdict: the export-trie searches and the demangling of their
    /// hits run outside it, so a verdict already known is never kept waiting
    /// behind someone else's search (evolution proposal
    /// `faster-lazy-definition-indexing` — printing an image four ways at
    /// once spent 8% of its time queued here).
    private let memoizedEvidenceLock = NSLock()
    private var memoizedEvidenceByPrefix: [String: PropertyWrapperEvidence?] = [:]

    /// Guards the one-time resolution of the dependency closure. Held across
    /// it on purpose: a caller that needs the dependency lookups has nothing
    /// to do until they exist, and resolving the closure twice would load
    /// every dependency twice.
    private let dependencyLookupsLock = NSLock()
    private var dependencyLookups: [ExportedSymbolNamesLookup]?

    public init(rootLookup: ExportedSymbolNamesLookup?, dependencyLookups: @escaping @Sendable () -> [ExportedSymbolNamesLookup]) {
        self.rootLookup = rootLookup
        self.makeDependencyLookups = dependencyLookups
    }

    /// A catalog over `root`'s export trie and, on demand, its dependency
    /// closure — resolved through `searchPaths` for a file, through the
    /// loaded images for an in-process image — whichever of the two `root`
    /// reads through, wrappers included. Any other reader gets a catalog that
    /// answers nothing.
    public static func make(root: some MachORepresentableWithCache, searchPaths: [DependencySearchPath]) -> PropertyWrapperTypeCatalog {
        if let machOFile = root.asMachOFile {
            return PropertyWrapperTypeCatalog(rootLookup: lookup(for: machOFile)) {
                DependencyClosure(root: machOFile, searchPaths: searchPaths).images.map(lookup(for:))
            }
        }
        if let machOImage = root.asMachOImage {
            return PropertyWrapperTypeCatalog(rootLookup: lookup(for: machOImage)) {
                DependencyClosure(root: machOImage).images.map(lookup(for:))
            }
        }
        return PropertyWrapperTypeCatalog(rootLookup: nil) { [] }
    }

    /// A catalog over a file's export trie and dependency images a caller
    /// resolves itself — once, shared with every other per-image consumer of
    /// the same closure (the ObjC ancestor resolver): resolving it twice
    /// indexes every search-path cache twice.
    public static func make(root machOFile: MachOFile, dependencyImages: @escaping @Sendable () -> [MachOFile]) -> PropertyWrapperTypeCatalog {
        PropertyWrapperTypeCatalog(rootLookup: lookup(for: machOFile)) {
            dependencyImages().map(lookup(for:))
        }
    }

    private static func lookup(for machOFile: MachOFile) -> ExportedSymbolNamesLookup {
        { prefix in machOFile.exportTrie?.search(byKeyPrefix: prefix).map(\.name) ?? [] }
    }

    private static func lookup(for machOImage: MachOImage) -> ExportedSymbolNamesLookup {
        { prefix in machOImage.exportTrie?.search(byKeyPrefix: prefix).map(\.name) ?? [] }
    }

    /// The mangled prefix every `wrappedValue` accessor of `nominalTypeNode`
    /// starts with (`_$s7SwiftUI5StateV12wrappedValue`), or `nil` when the
    /// node does not remangle.
    public static func wrappedValueSymbolPrefix(of nominalTypeNode: Node) -> String? {
        guard var mangled = try? mangleAsString(nominalTypeNode) else { return nil }
        if mangled.hasPrefix("_") { mangled.removeFirst() }
        if mangled.hasPrefix("$s") { mangled.removeFirst(2) }
        return "_$s" + mangled + "12wrappedValue"
    }

    /// The evidence for `nominalTypeNode` being a property wrapper: the
    /// root image's exports first, then the dependency closure's in
    /// resolution order, stopping at the first image exporting a
    /// `wrappedValue` accessor of the type. `nil` when none does.
    ///
    /// A prefix asked for twice at once is searched twice; the first verdict
    /// stored is the one every later caller gets. Both searches read the
    /// same export tries, so both reach the same verdict. Concurrent callers
    /// only ever come from parallel printing, which is supported on
    /// in-process images alone, whose export tries are read from memory.
    public func evidence(forWrapperCandidate nominalTypeNode: Node) -> PropertyWrapperEvidence? {
        guard let prefix = Self.wrappedValueSymbolPrefix(of: nominalTypeNode) else { return nil }
        if let memoized = memoizedEvidenceLock.withLock({ memoizedEvidenceByPrefix[prefix] }) {
            return memoized
        }
        var evidence: PropertyWrapperEvidence?
        if let rootLookup {
            evidence = Self.evidence(fromExportedSymbolNames: rootLookup(prefix))
        }
        if evidence == nil {
            for dependencyLookup in resolvedDependencyLookups() {
                if let found = Self.evidence(fromExportedSymbolNames: dependencyLookup(prefix)) {
                    evidence = found
                    break
                }
            }
        }
        return memoizedEvidenceLock.withLock {
            if let winner = memoizedEvidenceByPrefix[prefix] {
                return winner
            }
            // `updateValue` stores a `nil` verdict unambiguously, as
            // `SwiftSymbolIndexStore`'s late-demangle cache does.
            memoizedEvidenceByPrefix.updateValue(evidence, forKey: prefix)
            return evidence
        }
    }

    /// The dependency closure's lookups, resolved on first use.
    private func resolvedDependencyLookups() -> [ExportedSymbolNamesLookup] {
        dependencyLookupsLock.withLock {
            if let dependencyLookups {
                return dependencyLookups
            }
            let resolvedLookups = makeDependencyLookups()
            dependencyLookups = resolvedLookups
            return resolvedLookups
        }
    }

    /// Whether `prefix` has a verdict yet, and which. Test seam: `.none`
    /// until a search for the prefix has stored one.
    package func memoizedEvidenceForTesting(prefix: String) -> PropertyWrapperEvidence?? {
        memoizedEvidenceLock.withLock { memoizedEvidenceByPrefix[prefix] }
    }

    /// Folds the accessor symbols found under one prefix into evidence:
    /// the getter (or, failing that, any accessor) supplies the declared
    /// type, a setter or modify accessor makes the property settable.
    public static func evidence(fromExportedSymbolNames names: [String]) -> PropertyWrapperEvidence? {
        var wrappedValueTypeNode: Node?
        var hasSetter = false
        var matched = false
        for name in names {
            let mangled = name.hasPrefix("_") ? String(name.dropFirst()) : name
            guard let symbolNode = try? demangleAsNodeTransient(mangled),
                  let shape = WrappedValueAccessorSymbol.shape(of: symbolNode)
            else { continue }
            matched = true
            hasSetter = hasSetter || shape.isSetter
            if wrappedValueTypeNode == nil, let typeNode = shape.typeNode {
                wrappedValueTypeNode = typeNode
            }
        }
        guard matched else { return nil }
        return PropertyWrapperEvidence(wrappedValueTypeNode: wrappedValueTypeNode, hasSetter: hasSetter)
    }
}

/// The per-image registry of catalogs. Keyed by the image's identifier, the
/// same key the symbol index store uses, so an indexer's registration and
/// eviction line up with its other per-image caches.
public final class PropertyWrapperTypeCatalogStore: @unchecked Sendable {
    public static let shared = PropertyWrapperTypeCatalogStore()

    private let cache = SharedCache<PropertyWrapperTypeCatalog>(evictionGroup: .propertyWrapperCatalog)

    private init() {}

    /// Installs the catalog an indexer built with its configured search
    /// paths, replacing any default one a lookup created before it.
    public func register(_ catalog: PropertyWrapperTypeCatalog, for machO: some MachORepresentableWithCache) {
        cache.register(catalog, for: machO)
    }

    /// The image's catalog — the registered one, or a default over the
    /// system dyld shared cache created on first use. The default is built
    /// outside the cache's lock, and concurrent first lookups for one image
    /// share a single build.
    public func catalog(for machO: some MachORepresentableWithCache) -> PropertyWrapperTypeCatalog {
        cache.storage(in: machO) { PropertyWrapperTypeCatalog.make(root: $0, searchPaths: [.systemDyldSharedCache]) }
            ?? PropertyWrapperTypeCatalog.make(root: machO, searchPaths: [.systemDyldSharedCache])
    }

    public func contains(in machO: some MachORepresentableWithCache) -> Bool {
        cache.contains(in: machO)
    }

    public func remove(for machO: some MachORepresentableWithCache) {
        cache.remove(for: machO)
    }
}
