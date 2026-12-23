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
/// One image may be printed by any number of tasks at once, and a file's
/// readers are not cleared for that. So everything done with a file — the
/// thunk's reading and the expansion of what it yields — happens under one
/// lock, once per thunk where it can be kept. Demangling needs a large stack
/// and hops to one from a small thread; the hop is taken before the lock, so
/// that no waiter ever waits behind it.
///
/// ## Whose the files' caches are
///
/// Reading a file builds caches under the file's key — its symbol table, its
/// accessor index — and no indexer ever prepares that file. The answers own
/// them instead (``LoadedImageFileCacheOwnership``) and give them up when
/// they go away.
final class LoadedImageThunkAnswers: @unchecked Sendable {
    private struct Question: Hashable {
        let loadedAddress: UInt
        let ownerLayout: AccessorThunkOwnerLayout
    }

    private struct Answer {
        /// As the resolver gave them, references into the file included.
        let fileSideTypes: [ConditionalUnderlyingType]
        /// The same with those references expanded, each opaque type's thunk
        /// taking the current platform's branch.
        let underlyingTypes: [ConditionalUnderlyingType]

        static let unread = Answer(fileSideTypes: [], underlyingTypes: [])
    }

    private struct State {
        /// `nil` for an image without a file, so it is not looked for again.
        var filesByImageHeader: [UnsafeRawPointer: LoadedImageFile?] = [:]
        var fileCacheOwnerships: [LoadedImageFileCacheOwnership] = []
        var answersByQuestion: [Question: Answer] = [:]
        var readThunkCount = 0
    }

    private let state = Mutex(State())

    /// Follows the symbol index so that it is evicted with it: an indexer
    /// claims the groups registered when it prepares the image, and this one
    /// registers when the first thunk is met, which is later.
    private static let cache = SharedCache<LoadedImageThunkAnswers>(evictionGroup: .loadedImageThunkAnswers, follows: [.swiftSymbolStore])

    init() {}

    deinit {
        LoadedImageFileCacheOwnership.relinquish(state.withLockUnchecked { $0.fileCacheOwnerships })
    }

    static func answers(for machOImage: MachOImage) -> LoadedImageThunkAnswers {
        cache.storage(in: machOImage) { _ in LoadedImageThunkAnswers() } ?? LoadedImageThunkAnswers()
    }

    /// How many thunks were read, for the tests that a thunk is read once.
    var readThunkCount: Int {
        state.withLockUnchecked { $0.readThunkCount }
    }

    // MARK: - Asking

    /// The types the thunk loaded at `loadedAddress` yields, or none when its
    /// image has no file, the thunk cannot be read, or what it yields cannot
    /// be told without the file.
    func underlyingTypes(ofThunkAtLoadedAddress loadedAddress: UInt, ownerLayout: AccessorThunkOwnerLayout) -> [ConditionalUnderlyingType] {
        let question = Question(loadedAddress: loadedAddress, ownerLayout: ownerLayout)
        if AccessorThunkResolution.taskResolver == nil, let known = state.withLockUnchecked({ $0.answersByQuestion[question] }) {
            return known.underlyingTypes
        }
        return withFiles { files in
            files.answer(to: question).underlyingTypes
        }
    }

    /// One branch of the thunk as a tree with nothing of the file left in it,
    /// its own opaque types expanded the way `rewriteState` says: the branch
    /// it selects at every thunk met on the way, and the ledgers it keeps.
    func expandedTypeNode(
        ofBranchAt branchIndex: Int,
        ofThunkAtLoadedAddress loadedAddress: UInt,
        ownerLayout: AccessorThunkOwnerLayout,
        rewriteState: Node.OpaqueTypeRewriteState
    ) -> Node? {
        let question = Question(loadedAddress: loadedAddress, ownerLayout: ownerLayout)
        // The rewrite waits for the answer, so its ledgers are in use on one
        // thread at a time.
        nonisolated(unsafe) let rewriteState = rewriteState
        return withFiles { files -> Node? in
            let answer = files.answer(to: question)
            guard answer.underlyingTypes.indices.contains(branchIndex) else { return nil }
            let fileSideTypeNode = answer.fileSideTypes[branchIndex].typeNode
            guard fileSideTypeNode.contains(Node.Kind.opaqueType), let file = files.file(ofImageHolding: loadedAddress) else {
                return answer.underlyingTypes[branchIndex].typeNode
            }
            let typeNode = fileSideTypeNode.expandingNestedOpaqueTypes(in: file.machO, rewriteState: rewriteState)
            // Another branch of a thunk further in may be one that cannot be
            // told without the file; the default branch was checked already.
            return typeNode.holdsPositionInImage ? answer.underlyingTypes[branchIndex].typeNode : typeNode
        }
    }

    // MARK: - Reading, under the lock

    /// The files and answers, to code holding the lock.
    private struct Files {
        let state: UnsafeMutablePointer<State>

        func file(ofImageHolding loadedAddress: UInt) -> LoadedImageFile? {
            guard let machOImage = LoadedImageFile.loadedImage(containing: loadedAddress) else { return nil }
            if let known = state.pointee.filesByImageHeader[machOImage.ptr] { return known }
            let file = LoadedImageFile(of: machOImage)
            state.pointee.filesByImageHeader.updateValue(file, forKey: machOImage.ptr)
            if let file {
                // Before anything is read: what the file has in the caches by
                // now is somebody else's.
                state.pointee.fileCacheOwnerships.append(LoadedImageFileCacheOwnership(of: file.machO))
            }
            return file
        }

        /// The kept answer, or a new one, kept unless the task reads thunks
        /// its own way: a stand-in's answer is for that task alone.
        func answer(to question: Question) -> Answer {
            let isTaskScoped = AccessorThunkResolution.taskResolver != nil
            if !isTaskScoped, let known = state.pointee.answersByQuestion[question] { return known }
            let answer = read(question)
            if !isTaskScoped { state.pointee.answersByQuestion[question] = answer }
            return answer
        }

        private func read(_ question: Question) -> Answer {
            guard let file = file(ofImageHolding: question.loadedAddress),
                  let offset = file.offset(forLoadedAddress: question.loadedAddress)
            else { return .unread }
            state.pointee.readThunkCount += 1
            let fileSideTypes = AccessorThunkResolution.effectiveResolver.underlyingTypes(forAccessorThunkAt: offset, in: file.machO, ownerLayout: question.ownerLayout)
            let underlyingTypes = fileSideTypes.map { fileSideType in
                ConditionalUnderlyingType(
                    availability: fileSideType.availability,
                    typeNode: fileSideType.typeNode.expandingNestedOpaqueTypes(in: file.machO, rewriteState: Node.OpaqueTypeRewriteState())
                )
            }
            // All or nothing, as the reader itself decides for a thunk with
            // one arm unread: the arm that is left would print as the
            // thunk's only type.
            guard !underlyingTypes.contains(where: { $0.typeNode.holdsPositionInImage }) else { return .unread }
            return Answer(fileSideTypes: fileSideTypes, underlyingTypes: underlyingTypes)
        }
    }

    private func withFiles<Value: Sendable>(_ body: @escaping @Sendable (Files) -> Value) -> Value {
        // Read here: the large stack is another thread's, where the task's
        // local values are not found.
        let taskResolver = AccessorThunkResolution.taskResolver
        return StackSafeExecutor.withLargeStack { [self] in
            AccessorThunkResolution.$taskResolver.withValue(taskResolver) {
                state.withLockUnchecked { state in
                    withUnsafeMutablePointer(to: &state) { body(Files(state: $0)) }
                }
            }
        }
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

/// Keeps the caches read from one file alive for as long as the answers read
/// from it, and drops them afterwards.
///
/// `SharedCacheRegistry` evicts an image's caches when the last of its owners
/// goes. It evicts under its own lock, and the answers are themselves such a
/// cache: they go away inside an eviction, where asking the registry for
/// another one would never return. So giving a file up is left to a queue.
final class LoadedImageFileCacheOwnership: Sendable {
    private static let relinquishingQueue = DispatchQueue(label: "com.machoswiftsection.swift-declaration-rendering.loaded-image-file-caches")

    private let key: SharedCacheKey
    private let registeredGroups: Set<SharedCacheEvictionGroup>

    init(of machOFile: MachOFile) {
        self.key = SharedCacheKey(machOFile)
        self.registeredGroups = SharedCacheRegistry.shared.registeredGroups
        SharedCacheRegistry.shared.registerLiveOwner(ObjectIdentifier(self), for: key)
    }

    /// Gives the files up once whatever is evicting the answers is done. The
    /// ownerships live until then, so that no other object takes over their
    /// identity in the registry.
    static func relinquish(_ ownerships: [LoadedImageFileCacheOwnership]) {
        guard !ownerships.isEmpty else { return }
        relinquishingQueue.async {
            for ownership in ownerships { ownership.relinquish() }
        }
    }

    /// Returns when every file given up before the call has lost its caches.
    static func waitUntilRelinquished() {
        relinquishingQueue.sync {}
    }

    private func relinquish() {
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
