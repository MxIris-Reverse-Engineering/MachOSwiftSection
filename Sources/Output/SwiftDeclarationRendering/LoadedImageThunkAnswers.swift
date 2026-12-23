import Foundation
import FoundationToolbox
import MachOKit
import MachOFoundation
@_spi(Internals) import MachOCaches
import MachOSwiftSection
@_spi(Internals) import Demangling
@_spi(Internals) import SwiftSymbols
import SwiftThunkAnalysis

/// What the accessor thunks an in-process image's trees refer to yield, read
/// from the files the thunks' images were loaded from (evolution proposal
/// `in-process-accessor-thunks-from-file`).
///
/// One per image that asks, not per image that holds a thunk: SwiftUI's
/// witnesses reach thunks of SwiftUICore, which nobody may have opened, and
/// what was read for SwiftUI goes away with SwiftUI's other caches.
///
/// ## Reading is serial
///
/// Loaded images may be printed by any number of tasks at once, and a file's
/// readers are not cleared for that. So everything done with a file — the
/// thunk's reading and the expansion of what it yields — happens under one
/// lock, once per thunk where it can be kept. One lock for the process, not
/// one per image: SwiftUI and SwiftUICore both read SwiftUICore's file, and
/// reading any file of the dyld cache reaches into its neighbours'. A kept
/// answer is found without it. Demangling needs a large stack and hops to
/// one from a small thread; the hop is taken before the lock, so that no
/// waiter ever waits behind it.
///
/// ## Whose the files' caches are
///
/// Reading a file builds caches under the file's key — its symbol table, its
/// accessor index — and no indexer ever prepares that file. The tables that
/// read it own them instead, together (``SharedLoadedImageFile``), and give
/// them up when the last of them goes away. What the reading builds under
/// the key of yet another file — the names SwiftUICore exports, for a thunk
/// of SwiftUI's — is not owned, here as offline: it stays, once per file,
/// until the host calls `evictImagesWithoutLiveOwners()`.
final class LoadedImageThunkAnswers: @unchecked Sendable {
    private struct Question: Hashable {
        let loadedAddress: UInt
        let ownerLayout: AccessorThunkOwnerLayout
    }

    private struct Answer {
        /// The thunk, and its types with every reference into the file
        /// expanded — an opaque type a thunk decides as on a system that
        /// passes that thunk's version check, which is the branch listed
        /// first everywhere.
        let reading: AccessorThunkReading
        /// The types as the resolver gave them, those references included.
        let fileSideTypes: [ConditionalUnderlyingType]

        static func unread(_ thunk: AccessorThunkIdentity) -> Answer {
            Answer(reading: AccessorThunkReading(thunk: thunk, underlyingTypes: []), fileSideTypes: [])
        }

        /// The branch at `index` when nothing in it refers into the file.
        func branchWithoutOpaqueTypes(at index: Int) -> AccessorThunkBranch? {
            guard fileSideTypes.indices.contains(index), !fileSideTypes[index].typeNode.contains(Node.Kind.opaqueType) else { return nil }
            return AccessorThunkBranch(typeNode: fileSideTypes[index].typeNode, holdsExpansion: false)
        }
    }

    private struct State {
        /// `nil` for an image without a file, so it is not looked for again.
        var filesByImageHeader: [UnsafeRawPointer: SharedLoadedImageFile?] = [:]
        var answersByQuestion: [Question: Answer] = [:]
        var readThunkCount = 0
    }

    /// Locked for a moment at a time. Whoever reads a file holds
    /// ``fileReading`` as well, and takes that one first.
    private let state = Mutex(State())

    /// Held for as long as a file is read, whichever table asks.
    private static let fileReading = Mutex(())

    /// Follows the symbol index so that it is evicted with it: an indexer
    /// claims the groups registered when it prepares the image, and this one
    /// registers when the first thunk is met, which is later.
    private static let cache = SharedCache<LoadedImageThunkAnswers>(evictionGroup: .loadedImageThunkAnswers, follows: [.swiftSymbolStore])

    init() {}

    static func answers(for machOImage: MachOImage) -> LoadedImageThunkAnswers {
        cache.storage(in: machOImage) { _ in LoadedImageThunkAnswers() } ?? LoadedImageThunkAnswers()
    }

    /// How many thunks were read, for the tests that a thunk is read once.
    var readThunkCount: Int {
        state.withLockUnchecked { $0.readThunkCount }
    }

    // MARK: - Asking

    /// The thunk loaded at `loadedAddress` and the types it yields, none when
    /// its image has no file, the thunk cannot be read, or what it yields
    /// cannot be told without the file.
    func reading(ofThunkAtLoadedAddress loadedAddress: UInt, ownerLayout: AccessorThunkOwnerLayout) -> AccessorThunkReading {
        let question = Question(loadedAddress: loadedAddress, ownerLayout: ownerLayout)
        if let known = keptAnswer(to: question) { return known.reading }
        return readingFiles { answers in
            answers.answer(to: question).reading
        }
    }

    /// The answer a reading left, unless the task reads thunks its own way.
    private func keptAnswer(to question: Question) -> Answer? {
        guard AccessorThunkResolution.taskResolver == nil else { return nil }
        return state.withLockUnchecked { $0.answersByQuestion[question] }
    }

    /// One branch of the thunk as a tree with nothing of the file left in it,
    /// its own opaque types expanded the way `rewriteState` says: the branch
    /// it selects at every thunk met on the way, and the ledgers it keeps.
    /// `nil` when something of the file is left, which a selected branch
    /// further in can leave where the default one did not: it cannot be told,
    /// and the default one's type in its place would be another branch's.
    func branch(
        at branchIndex: Int,
        ofThunkAtLoadedAddress loadedAddress: UInt,
        ownerLayout: AccessorThunkOwnerLayout,
        rewriteState: Node.OpaqueTypeRewriteState
    ) -> AccessorThunkBranch? {
        let question = Question(loadedAddress: loadedAddress, ownerLayout: ownerLayout)
        if let branch = keptAnswer(to: question)?.branchWithoutOpaqueTypes(at: branchIndex) { return branch }
        // The rewrite waits for the answer, so its ledgers are in use on one
        // thread at a time.
        nonisolated(unsafe) let rewriteState = rewriteState
        return readingFiles { answers -> AccessorThunkBranch? in
            let answer = answers.answer(to: question)
            if let branch = answer.branchWithoutOpaqueTypes(at: branchIndex) { return branch }
            guard answer.fileSideTypes.indices.contains(branchIndex), let file = answers.file(ofImageHolding: loadedAddress) else { return nil }
            let typeNode = answer.fileSideTypes[branchIndex].typeNode.expandingNestedOpaqueTypes(in: file.machO, rewriteState: rewriteState)
            return typeNode.holdsPositionInImage ? nil : AccessorThunkBranch(typeNode: typeNode, holdsExpansion: true)
        }
    }

    // MARK: - Reading, with `fileReading` held

    private func readingFiles<Value: Sendable>(_ body: @escaping @Sendable (LoadedImageThunkAnswers) -> Value) -> Value {
        // Read here: the large stack is another thread's, where the task's
        // local values are not found.
        let taskResolver = AccessorThunkResolution.taskResolver
        return StackSafeExecutor.withLargeStack { [self] in
            AccessorThunkResolution.$taskResolver.withValue(taskResolver) {
                Self.fileReading.withLockUnchecked { _ in body(self) }
            }
        }
    }

    private func file(ofImageHolding loadedAddress: UInt) -> LoadedImageFile? {
        guard let machOImage = LoadedImageFile.loadedImage(containing: loadedAddress) else { return nil }
        if let known = state.withLockUnchecked({ $0.filesByImageHeader[machOImage.ptr] }) { return known?.file }
        let sharedFile = SharedLoadedImageFile.file(of: machOImage)
        state.withLockUnchecked { _ = $0.filesByImageHeader.updateValue(sharedFile, forKey: machOImage.ptr) }
        return sharedFile?.file
    }

    /// The kept answer, or a new one, kept unless the task reads thunks its
    /// own way: a stand-in's answer is for that task alone.
    private func answer(to question: Question) -> Answer {
        if let known = keptAnswer(to: question) { return known }
        let answer = read(question)
        if AccessorThunkResolution.taskResolver == nil { state.withLockUnchecked { $0.answersByQuestion[question] = answer } }
        return answer
    }

    private func read(_ question: Question) -> Answer {
        guard let file = file(ofImageHolding: question.loadedAddress),
              let offset = file.offset(forLoadedAddress: question.loadedAddress)
        else { return .unread(AccessorThunkIdentity(ofThunkAtLoadedAddress: question.loadedAddress)) }
        let thunk = AccessorThunkIdentity(ofThunkAt: offset, in: file.machO)
        state.withLockUnchecked { $0.readThunkCount += 1 }
        let fileSideTypes = AccessorThunkResolution.effectiveResolver.underlyingTypes(forAccessorThunkAt: offset, in: file.machO, ownerLayout: question.ownerLayout)
        let underlyingTypes = fileSideTypes.map { fileSideType in
            ConditionalUnderlyingType(
                availability: fileSideType.availability,
                typeNode: fileSideType.typeNode.expandingNestedOpaqueTypes(in: file.machO, rewriteState: Node.OpaqueTypeRewriteState())
            )
        }
        // All or nothing, as the reader itself decides for a thunk with one
        // arm unread: the arm that is left would print as the thunk's only
        // type.
        guard !underlyingTypes.contains(where: { $0.typeNode.holdsPositionInImage }) else { return .unread(thunk) }
        return Answer(reading: AccessorThunkReading(thunk: thunk, underlyingTypes: underlyingTypes), fileSideTypes: fileSideTypes)
    }
}

extension Node {
    /// The kinds whose index is a position in the image the tree was read
    /// from.
    private static let imagePositionKinds: Set<Node.Kind> = [
        .accessorFunctionReference,
        .opaqueTypeDescriptorSymbolicReference,
        .typeSymbolicReference,
        .protocolSymbolicReference,
        .objectiveCProtocolSymbolicReference,
    ]

    /// Whether the tree still refers into the image it was read from, by a
    /// number that means nothing — or something else — to a reader of
    /// another image or of the process.
    var holdsPositionInImage: Bool {
        contains { $0.index != nil && Self.imagePositionKinds.contains($0.kind) }
    }
}

/// One loaded image's file, the same one for every table that reads it, and
/// with it the caches read from the file.
///
/// One owner for all of them: two would each know only the caches that
/// registered while they were the one reading, and whichever went last could
/// leave the other's behind.
///
/// The files are found through a table of weak references, not through a
/// `SharedCache`: that one keeps its entries until the image they are filed
/// under is evicted, and an image whose thunks another refers to — SwiftUI's
/// to SwiftUICore's — need never have an owner to evict it for.
final class SharedLoadedImageFile: @unchecked Sendable {
    let file: LoadedImageFile
    private let imageHeader: UnsafeRawPointer
    private let ownership: LoadedImageFileCacheOwnership

    /// An open file, known by its ownership: nothing asks for the file itself
    /// under the lock, where giving it back could be what releases it, and
    /// its `deinit` takes the same lock.
    private struct Entry {
        weak var file: SharedLoadedImageFile?
        let ownership: LoadedImageFileCacheOwnership
    }

    private static let entriesByImageHeader = Mutex<[UnsafeRawPointer: Entry]>([:])

    private init(file: LoadedImageFile, imageHeader: UnsafeRawPointer) {
        self.file = file
        self.imageHeader = imageHeader
        self.ownership = LoadedImageFileCacheOwnership(of: file.machO)
    }

    deinit {
        ownership.relinquishLater()
        // Unless the image's file was opened anew in the meantime.
        Self.entriesByImageHeader.withLockUnchecked { entriesByImageHeader in
            if entriesByImageHeader[imageHeader]?.ownership === ownership { entriesByImageHeader[imageHeader] = nil }
        }
    }

    /// Whether the table still lists the image, for the test that an entry
    /// goes with its file.
    static func lists(_ machOImage: MachOImage) -> Bool {
        entriesByImageHeader.withLockUnchecked { $0[machOImage.ptr] != nil }
    }

    /// Called while a file may be read, so by one caller at a time. `nil`
    /// when the image has no file to read.
    static func file(of machOImage: MachOImage) -> SharedLoadedImageFile? {
        let entry = entriesByImageHeader.withLockUnchecked { $0[machOImage.ptr] }
        if let known = entry?.file { return known }
        guard let file = LoadedImageFile(of: machOImage) else { return nil }
        // An owner that is on its way out would still count as one, and the
        // caches it is about to drop would look like somebody else's. One
        // still listed may not have come to giving them up yet.
        entry?.ownership.relinquishLater()
        LoadedImageFileCacheOwnership.waitUntilRelinquished()
        let sharedFile = SharedLoadedImageFile(file: file, imageHeader: machOImage.ptr)
        entriesByImageHeader.withLockUnchecked { $0[machOImage.ptr] = Entry(file: sharedFile, ownership: sharedFile.ownership) }
        return sharedFile
    }
}

/// Keeps the caches read from one file alive for as long as the file is read,
/// and drops them afterwards.
///
/// `SharedCacheRegistry` evicts an image's caches when the last of its owners
/// goes. It evicts under its own lock, and a table of answers is itself such
/// a cache: it goes away inside an eviction, and its files with it, where
/// asking the registry for another eviction would never return. So giving a
/// file up is left to a queue.
final class LoadedImageFileCacheOwnership: Sendable {
    private static let relinquishingQueue = DispatchQueue(label: "com.machoswiftsection.swift-declaration-rendering.loaded-image-file-caches")

    private let key: SharedCacheKey
    private let registeredGroups: Set<SharedCacheEvictionGroup>
    private let isRelinquished = Mutex(false)

    init(of machOFile: MachOFile) {
        self.key = SharedCacheKey(machOFile)
        self.registeredGroups = SharedCacheRegistry.shared.registeredGroups
        SharedCacheRegistry.shared.registerLiveOwner(ObjectIdentifier(self), for: key)
    }

    /// Gives the file up once whatever is evicting its reader is done. The
    /// ownership lives until then, so that no other object takes over its
    /// identity in the registry. Asked again, it does nothing.
    func relinquishLater() {
        Self.relinquishingQueue.async { self.relinquish() }
    }

    /// Returns when every file given up before the call has lost its caches.
    static func waitUntilRelinquished() {
        relinquishingQueue.sync {}
    }

    private func relinquish() {
        let isFirstTime = isRelinquished.withLock { isRelinquished in
            defer { isRelinquished = true }
            return !isRelinquished
        }
        guard isFirstTime else { return }
        let registry = SharedCacheRegistry.shared
        registry.deregisterLiveOwner(ObjectIdentifier(self), for: key)
        // The registry has an owner claim the groups registered by the time
        // it registers. A cache first used while the file was read registered
        // later, and nobody else would ever evict it.
        let lateGroups = registry.registeredGroups.subtracting(registeredGroups)
        if !lateGroups.isEmpty, !registry.hasLiveOwners(for: key) {
            registry.evict(groups: lateGroups, for: key)
        }
    }
}
