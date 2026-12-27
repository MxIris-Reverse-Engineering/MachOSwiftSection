@_spi(Support) @testable import SwiftIndexing
import Foundation
import Testing
import MachOKit
import Dependencies
@_spi(Internals) import SwiftSymbols
@_spi(Internals) import MachOCaches
@testable import SwiftSectionTestingSupport
import SwiftSectionFixtureSupport
@_spi(Internals) @testable import SwiftInspection
@_spi(Internals) @testable import SwiftObjCInterop
@_spi(Internals) import Demangling
@testable import MachOSwiftSection
@testable import SwiftDeclarationRendering

/// The indexer's `deinit` cleans up three per-image caches (symbol store,
/// interned-name store, demangle memo). Two rules govern that cleanup:
///
/// 1. It is performed by the image's **LAST** live indexer — an earlier
///    indexer deinitializing while a second one still uses the same image must
///    not wipe the caches out from under it (the survivor's already-built names
///    would keep an orphaned store alive while new names land in a fresh one,
///    splitting the `store ===` fast paths for the rest of its lifetime).
///    PR #103 review, finding M6.
/// 2. Each cache is claimed **separately**. The symbol store is the only one an
///    indexer necessarily builds; the interned-name store and the demangle memo
///    are also populated by SwiftLayout, `SwiftDeclarationRendering` and
///    `SwiftSpecialization`. A single combined claim sampled from the symbol
///    store alone evicted caches that non-indexer work had built and was still
///    using — the follow-up round of the same finding.
///
/// Runs against `SwiftFixtureDependency` under `ExclusiveImageAccess`, which
/// serializes every suite declaring that image — including ones in other test
/// targets. The prose this replaces claimed the image was one "no other suite
/// indexes", which was false: `SwiftLayoutTests.DependencyClosureLayoutTests`
/// resolves through the same binary, reaching it by a hand-built path rather
/// than through `MachOFileName`, so searching for the fixture case could not
/// find it. Without the exclusion these assertions race that suite's indexing —
/// in both directions, since clearing the caches here splits an interned store
/// it is reading mid-resolution.
///
/// `.serialized` on top of that is still needed, but for a different reason: it
/// orders tests *within* this suite, so a previous test's residue does not
/// decide the claims under test. It does nothing across suites — its own
/// documentation says it "does not affect the execution of a test relative to
/// its peers or to unrelated tests".
@Suite(.serialized, ExclusiveImageAccess(.SwiftFixtureDependency))
final class PerImageCacheEvictionTests: MachOFileTests, @unchecked Sendable {
    override class var fileName: MachOFileName { .SwiftFixtureDependency }

    private func clearAllPerImageCaches(for machOFile: MachOFile) {
        @Dependency(\.swiftSymbolIndexStore)
        var symbolIndexStore
        symbolIndexStore.remove(for: machOFile)
        SymbolicManglingIndex.shared.remove(for: machOFile)
        InternedNodeReferenceCache.shared.remove(for: machOFile)
        SymbolicDemangler.removeCache(for: machOFile)
    }

    /// Populates the interned-name store and the demangle memo the way a
    /// NON-indexer consumer does (SwiftLayout and the renderers reach
    /// `SymbolicDemangler` directly), deliberately leaving the symbol store
    /// untouched.
    @discardableResult
    private func populateNonIndexerCaches(for machOFile: MachOFile) throws -> Bool {
        let typeDescriptor = try #require(try machOFile.swift.typeContextDescriptors.first)
        let typeNode = try SymbolicDemangler.demangleContext(for: .type(typeDescriptor), in: machOFile.context)
        _ = InternedNodeReferenceCache.shared.reference(interning: typeNode, in: machOFile)
        return true
    }

    /// The memo must never outlive the interned store its values point into.
    ///
    /// The memo holds `NodeReference`s into that store, and a surviving
    /// reference keeps the store's buffers alive — `InternedNodeReferenceCache`
    /// says so itself: "Eviction reclaims nothing while external references
    /// survive." So the combination "evict the store, keep the memo" is not a
    /// partial win, it frees **nothing**, which is the exact inverse of what
    /// this eviction exists to do. It became reachable when the three claims
    /// started being sampled and honoured independently.
    ///
    /// Reaching that combination needs `interned: absent, memo: present`, and
    /// the obvious route does not produce it — `SymbolicDemangler.demangleContext`
    /// populates BOTH (verified: a "seed the memo only" helper left the store
    /// present too). This state arises the way it does in production instead:
    /// the cache's memory-pressure eviction drops the interned store without
    /// touching the memo, which is exactly the split modelled here.
    @Test func evictingTheInternedStoreAlsoEvictsTheMemoReferencingIt() async throws {
        let unsafeMachOFile = machOFile
        clearAllPerImageCaches(for: unsafeMachOFile)

        try populateNonIndexerCaches(for: unsafeMachOFile)
        // Model a memory-pressure eviction: the interned store goes, the memo
        // (whose values point into it) stays.
        InternedNodeReferenceCache.shared.remove(for: unsafeMachOFile)
        try #require(
            !InternedNodeReferenceCache.shared.contains(in: unsafeMachOFile),
            "the store must be absent, or the indexer will not claim it and this test stops being about the pairing"
        )
        try #require(
            SymbolicDemangler.cacheExists(for: unsafeMachOFile),
            "the memo must survive that eviction, or there is no unpaired memo to leave behind"
        )

        var indexer: SwiftDeclarationIndexer<MachOFile>? = SwiftDeclarationIndexer(in: unsafeMachOFile)
        try await indexer?.prepare()
        try #require(InternedNodeReferenceCache.shared.contains(in: unsafeMachOFile))

        indexer = nil

        #expect(
            !InternedNodeReferenceCache.shared.contains(in: unsafeMachOFile),
            "the indexer rebuilt the interned store, so it claimed it and its deinit must drop it"
        )
        #expect(
            !SymbolicDemangler.cacheExists(for: unsafeMachOFile),
            "the memo references the interned store just dropped; left behind it pins that store's buffers and the eviction reclaims nothing"
        )
    }

    /// Each index-then-release cycle must clean up after itself, or a
    /// browse-release-browse sequence accumulates one pinned arena per round.
    @Test func repeatedIndexCyclesLeaveNothingBehind() async throws {
        let unsafeMachOFile = machOFile
        clearAllPerImageCaches(for: unsafeMachOFile)

        for cycle in 1 ... 3 {
            var indexer: SwiftDeclarationIndexer<MachOFile>? = SwiftDeclarationIndexer(in: unsafeMachOFile)
            try await indexer?.prepare()
            try #require(SwiftSymbolIndexStore.shared.contains(in: unsafeMachOFile))
            indexer = nil

            #expect(!SwiftSymbolIndexStore.shared.contains(in: unsafeMachOFile), "cycle \(cycle) left the symbol store behind")
            #expect(!InternedNodeReferenceCache.shared.contains(in: unsafeMachOFile), "cycle \(cycle) left the interned store behind")
            #expect(!SymbolicDemangler.cacheExists(for: unsafeMachOFile), "cycle \(cycle) left the demangle memo behind")
        }
    }

    /// `SymbolicManglingIndex` holds the symbol store's symbolic-mangling
    /// table, so the indexer that reclaims the store must reclaim the index
    /// with it: left behind, the index pins the very table the eviction meant
    /// to free (evolution proposal `symbolic-mangling-symbol-index`).
    @Test func symbolicManglingIndexGoesWithTheSymbolStore() async throws {
        let unsafeMachOFile = machOFile
        clearAllPerImageCaches(for: unsafeMachOFile)

        var indexer: SwiftDeclarationIndexer<MachOFile>? = SwiftDeclarationIndexer(in: unsafeMachOFile)
        try await indexer?.prepare()
        _ = SymbolicManglingIndex.shared.references(in: unsafeMachOFile)
        try #require(SymbolicManglingIndex.shared.contains(in: unsafeMachOFile))

        indexer = nil

        #expect(!SwiftSymbolIndexStore.shared.contains(in: unsafeMachOFile), "the indexer built the symbol store, so it must reclaim it")
        #expect(
            !SymbolicManglingIndex.shared.contains(in: unsafeMachOFile),
            "the index outlived the symbol store and pins its symbolic-mangling table"
        )
    }

    /// `SwiftClassObjectIndex` is ObjC-side per-image state of the same
    /// lifetime as the class-method index whose Swift-class lookups fall back
    /// to it (evolution proposal `objc-custom-class-name`): the indexer that
    /// reclaims the one reclaims the other.
    @Test func swiftClassObjectIndexGoesWithTheObjCClassHierarchies() async throws {
        let unsafeMachOFile = machOFile
        clearAllPerImageCaches(for: unsafeMachOFile)

        var indexer: SwiftDeclarationIndexer<MachOFile>? = SwiftDeclarationIndexer(in: unsafeMachOFile)
        try await indexer?.prepare()
        _ = SwiftClassObjectIndex.shared.customObjCClassName(forClassDescriptorOffset: 0, in: unsafeMachOFile)
        try #require(SwiftClassObjectIndex.shared.contains(in: unsafeMachOFile))

        indexer = nil

        #expect(
            !SwiftClassObjectIndex.shared.contains(in: unsafeMachOFile),
            "the renamed-class index outlived the indexer that reclaims the image's ObjC-side state"
        )
    }

    /// The runtime names of every class are a table of their own in the same
    /// index, with the same lifetime.
    @Test func classRuntimeNamesGoWithTheObjCClassHierarchies() async throws {
        let unsafeMachOFile = machOFile
        clearAllPerImageCaches(for: unsafeMachOFile)

        var indexer: SwiftDeclarationIndexer<MachOFile>? = SwiftDeclarationIndexer(in: unsafeMachOFile)
        try await indexer?.prepare()
        _ = SwiftClassObjectIndex.shared.runtimeNamesByClassDescriptorOffset(in: unsafeMachOFile)
        try #require(SwiftClassObjectIndex.shared.containsRuntimeNames(in: unsafeMachOFile))

        indexer = nil

        #expect(
            !SwiftClassObjectIndex.shared.containsRuntimeNames(in: unsafeMachOFile),
            "the runtime names outlived the indexer that reclaims the image's ObjC-side state"
        )
    }

    /// `SwiftClassWithoutClassObjectIndex` is ObjC-side per-image state of the
    /// same lifetime (evolution proposal `objc-classes-without-class-objects`).
    @Test func classesWithoutClassObjectsIndexGoesWithTheObjCClassHierarchies() async throws {
        let unsafeMachOFile = machOFile
        clearAllPerImageCaches(for: unsafeMachOFile)

        var indexer: SwiftDeclarationIndexer<MachOFile>? = SwiftDeclarationIndexer(in: unsafeMachOFile)
        try await indexer?.prepare()
        _ = SwiftClassWithoutClassObjectIndex.shared.classes(in: unsafeMachOFile)
        try #require(SwiftClassWithoutClassObjectIndex.shared.contains(in: unsafeMachOFile))

        indexer = nil

        #expect(
            !SwiftClassWithoutClassObjectIndex.shared.contains(in: unsafeMachOFile),
            "the index of classes without a class object outlived the indexer that reclaims the image's ObjC-side state"
        )
    }

    @Test func survivingIndexerKeepsPerImageCaches() async throws {
        let unsafeMachOFile = machOFile
        clearAllPerImageCaches(for: unsafeMachOFile)

        var firstIndexer: SwiftDeclarationIndexer<MachOFile>? = SwiftDeclarationIndexer(in: unsafeMachOFile)
        try await firstIndexer?.prepare()
        let secondIndexer = SwiftDeclarationIndexer(in: unsafeMachOFile)
        try await secondIndexer.prepare()

        // All three must genuinely be populated, or the survivor assertions
        // below degrade to `false == false` and pin nothing.
        try #require(SwiftSymbolIndexStore.shared.contains(in: unsafeMachOFile))
        try #require(InternedNodeReferenceCache.shared.contains(in: unsafeMachOFile))
        try #require(SymbolicDemangler.cacheExists(for: unsafeMachOFile))

        // The first indexer populated the caches, so under a per-indexer
        // ownership flag its deinit would evict all three out from under
        // the still-live second indexer.
        firstIndexer = nil

        #expect(
            SwiftSymbolIndexStore.shared.contains(in: unsafeMachOFile),
            "the first indexer's deinit evicted the symbol store while a second live indexer was using the image"
        )
        #expect(
            InternedNodeReferenceCache.shared.contains(in: unsafeMachOFile),
            "the first indexer's deinit evicted the interned-name store while a second live indexer was using the image"
        )
        #expect(
            SymbolicDemangler.cacheExists(for: unsafeMachOFile),
            "the first indexer's deinit evicted the demangle memo while a second live indexer was using the image"
        )

        withExtendedLifetime(secondIndexer) {}
    }

    @Test func lastIndexerEvictsPerImageCaches() async throws {
        let unsafeMachOFile = machOFile
        clearAllPerImageCaches(for: unsafeMachOFile)

        var firstIndexer: SwiftDeclarationIndexer<MachOFile>? = SwiftDeclarationIndexer(in: unsafeMachOFile)
        try await firstIndexer?.prepare()
        var secondIndexer: SwiftDeclarationIndexer<MachOFile>? = SwiftDeclarationIndexer(in: unsafeMachOFile)
        try await secondIndexer?.prepare()

        try #require(SwiftSymbolIndexStore.shared.contains(in: unsafeMachOFile))
        try #require(InternedNodeReferenceCache.shared.contains(in: unsafeMachOFile))
        try #require(SymbolicDemangler.cacheExists(for: unsafeMachOFile))

        firstIndexer = nil
        secondIndexer = nil

        #expect(
            !SwiftSymbolIndexStore.shared.contains(in: unsafeMachOFile),
            "the image's LAST live indexer must still perform the eviction — otherwise the per-image caches leak for the rest of the process lifetime"
        )
        #expect(!InternedNodeReferenceCache.shared.contains(in: unsafeMachOFile))
        #expect(!SymbolicDemangler.cacheExists(for: unsafeMachOFile))
    }

    /// Caches an indexer did NOT build must survive its deinit.
    ///
    /// The realistic sequence this reproduces: a host does static layout work
    /// or a dump over an image (populating the interned-name store and the
    /// demangle memo through `SymbolicDemangler`, never touching the symbol
    /// store), then separately creates and destroys an indexer for the same
    /// image. Sampling one combined claim from the symbol store alone answers
    /// "nobody had this, so I claim it" for all three, and the indexer's deinit
    /// then wipes two caches the still-live non-indexer work is using: names
    /// minted before the wipe stay in the dropped arena via their live
    /// `NodeReference`s while later names land in a fresh one, so the
    /// documented `store ===` fast path stops firing permanently.
    @Test func indexerDoesNotEvictCachesItDidNotBuild() async throws {
        let unsafeMachOFile = machOFile
        clearAllPerImageCaches(for: unsafeMachOFile)

        try populateNonIndexerCaches(for: unsafeMachOFile)

        // The precondition that makes this test meaningful: the two caches are
        // populated, the symbol store is not — exactly the state a combined
        // claim reads backwards.
        try #require(InternedNodeReferenceCache.shared.contains(in: unsafeMachOFile))
        try #require(SymbolicDemangler.cacheExists(for: unsafeMachOFile))
        try #require(!SwiftSymbolIndexStore.shared.contains(in: unsafeMachOFile))

        var indexer: SwiftDeclarationIndexer<MachOFile>? = SwiftDeclarationIndexer(in: unsafeMachOFile)
        try await indexer?.prepare()
        indexer = nil

        #expect(
            InternedNodeReferenceCache.shared.contains(in: unsafeMachOFile),
            "the indexer evicted an interned-name store that non-indexer work had built and may still be using"
        )
        #expect(
            SymbolicDemangler.cacheExists(for: unsafeMachOFile),
            "the indexer evicted a demangle memo that non-indexer work had built and may still be using"
        )
        // The symbol store IS the indexer's to reclaim: it built that one.
        #expect(
            !SwiftSymbolIndexStore.shared.contains(in: unsafeMachOFile),
            "the symbol store the indexer built must still be reclaimed"
        )
    }

    /// The renderer-side caches that had no per-image eviction at all before
    /// the registry — the multi-payload enum descriptor map among them — now
    /// belong to an eviction group like every other: an indexer whose
    /// preparation found the group empty claims it, and whatever the image
    /// accumulates there during the indexer's lifetime goes with its last
    /// live indexer.
    @Test func lastIndexerEvictsTheRendererCachesItsImageAccumulated() async throws {
        let unsafeMachOFile = machOFile
        clearAllPerImageCaches(for: unsafeMachOFile)
        MultiPayloadEnumDescriptorCache.shared.remove(for: unsafeMachOFile)

        var indexer: SwiftDeclarationIndexer<MachOFile>? = SwiftDeclarationIndexer(in: unsafeMachOFile)
        try await indexer?.prepare()
        _ = MultiPayloadEnumDescriptorCache.shared.storage(in: unsafeMachOFile)
        try #require(MultiPayloadEnumDescriptorCache.shared.contains(in: unsafeMachOFile))

        indexer = nil

        #expect(
            !MultiPayloadEnumDescriptorCache.shared.contains(in: unsafeMachOFile),
            "the descriptor map was built under the indexer's claim and must go with it"
        )
    }
}
