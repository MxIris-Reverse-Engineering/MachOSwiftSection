import Foundation
import Testing
import MachOKit
import MachOFoundation
@_spi(Internals) import MachOCaches
@testable import MachOSwiftSection
@testable import SwiftDeclarationRendering
import Demangling
@_spi(Internals) import SwiftInspection
import SwiftSectionFixtureSupport
import SwiftSectionTestingSupport
import SwiftThunkAnalysis

/// What a loaded image's thunks were read as, kept per asking image
/// (evolution proposal `in-process-accessor-thunks-from-file`).
///
/// Over a library of its own: the tests assert on what the process keeps for
/// the library's file, so nothing else may read it.
@Suite(.serialized, ExclusiveImageAccess(LoadedThunkProbe.moduleName))
struct LoadedImageThunkAnswersTests {
    @Test func readsAThunkOnce() throws {
        let thunks = try LoadedThunkProbe.thunks()
        let answers = LoadedImageThunkAnswers()
        for _ in 0 ..< 3 {
            for thunk in thunks {
                #expect(answers.underlyingTypes(of: thunk).map { $0.typeNode.print(using: .default) } == [thunk.expectedType], "\(thunk.fieldName)")
            }
        }
        #expect(answers.readThunkCount == thunks.count)
    }

    /// A loaded image is printed by any number of tasks at once, each from a
    /// cooperative thread with a small stack, and they all wait on one lock.
    /// CI runs this on a pool of one thread as well.
    @Test func answersManyTasksAtOnce() async throws {
        let thunks = try LoadedThunkProbe.thunks()
        let answers = LoadedImageThunkAnswers()
        let texts = await withTaskGroup(of: [String].self) { group in
            for taskIndex in 0 ..< 64 {
                group.addTask {
                    (0 ..< thunks.count).map { thunkIndex in
                        let thunk = thunks[(thunkIndex + taskIndex) % thunks.count]
                        return "\(thunk.fieldName): " + answers.underlyingTypes(of: thunk).map { $0.typeNode.print(using: .default) }.joined(separator: ", ")
                    }.sorted()
                }
            }
            return await group.reduce(into: Set<[String]>()) { $0.insert($1) }
        }
        #expect(texts == [thunks.map { "\($0.fieldName): \($0.expectedType)" }.sorted()])
        #expect(answers.readThunkCount == thunks.count)
    }

    /// Reading a framework's first thunk takes half a second. A print that
    /// needs only what was read before does not wait for it.
    @Test func aKeptAnswerIsFoundWhileAnotherTableReads() throws {
        let thunk = try #require(try LoadedThunkProbe.thunks().first)
        let answers = LoadedImageThunkAnswers()
        #expect(!answers.underlyingTypes(of: thunk).isEmpty)

        let resolver = HoldingResolver()
        Thread {
            AccessorThunkResolution.$taskResolver.withValue(resolver) {
                _ = LoadedImageThunkAnswers().underlyingTypes(of: thunk)
            }
        }.start()
        defer { resolver.release.signal() }
        try #require(resolver.isReading.wait(timeout: .now() + 30) == .success)

        let hasAnswered = DispatchSemaphore(value: 0)
        Thread {
            _ = answers.underlyingTypes(of: thunk)
            _ = answers.branch(at: 0, ofThunkAtLoadedAddress: thunk.loadedAddress, ownerLayout: LoadedThunkProbe.ownerLayout, rewriteState: Node.OpaqueTypeRewriteState())
            hasAnswered.signal()
        }.start()
        #expect(hasAnswered.wait(timeout: .now() + 5) == .success)
    }

    /// A file may be given up while the next reader already asks for it anew.
    /// Whichever way the two fall, nothing of the file is left in the end.
    @Test func aFileGivenUpWhileItIsOpenedAnewLeavesNothingBehind() throws {
        let machOImage = try LoadedThunkProbe.loadedImage()
        let machOFile = try #require(LoadedImageFile(of: machOImage)).machO
        let fileKey = SharedCacheKey(machOFile)
        LoadedImageFileCacheOwnership.waitUntilRelinquished()
        try #require(!SharedCacheRegistry.shared.hasLiveOwners(for: fileKey))

        let releasing = DispatchQueue(label: "LoadedImageThunkAnswersTests.releasing")
        for round in 0 ..< 200 {
            var file = try #require(SharedLoadedImageFile.file(of: machOImage)) as SharedLoadedImageFile?
            // Registered while the file is read, like a cache first used then.
            let lateCache = SharedCache<NSObject>(evictionGroup: SharedCacheEvictionGroup("LoadedImageThunkAnswersTests.round\(round % 4)"))
            _ = lateCache.storage(in: machOFile) { _ in NSObject() }
            let handedOver = Unmanaged.passRetained(try #require(file))
            file = nil
            nonisolated(unsafe) let released = handedOver
            releasing.async { released.release() }
        }
        releasing.sync {}
        LoadedImageFileCacheOwnership.waitUntilRelinquished()
        #expect(!SharedLoadedImageFile.lists(machOImage))
        #expect(!SharedCacheRegistry.shared.hasLiveOwners(for: fileKey))
        #expect(SharedCacheRegistry.shared.presentGroups(for: fileKey).isEmpty, "\(SharedCacheRegistry.shared.presentGroups(for: fileKey))")
    }

    /// A stand-in resolver belongs to the task that set it: its answers are
    /// not left for others, and it is not handed theirs.
    @Test func aTasksOwnResolverNeitherReadsNorFillsTheTable() throws {
        let thunk = try #require(try LoadedThunkProbe.thunks().first)
        let answers = LoadedImageThunkAnswers()
        let standIn = ConstantAccessorThunkResolver(typeName: "StandIn")
        func text() -> [String] { answers.underlyingTypes(of: thunk).map { $0.typeNode.print(using: .default) } }

        #expect(AccessorThunkResolution.$taskResolver.withValue(standIn) { text() } == ["Swift.StandIn"])
        #expect(text() == [thunk.expectedType])
        #expect(AccessorThunkResolution.$taskResolver.withValue(standIn) { text() } == ["Swift.StandIn"])
        #expect(text() == [thunk.expectedType])
    }

    /// The file is nobody's image: no indexer prepares it, so no indexer
    /// would ever evict what reading it built.
    @Test func theFilesCachesGoWithTheImages() throws {
        let machOImage = try LoadedThunkProbe.loadedImage()
        let thunk = try #require(try LoadedThunkProbe.thunks().first)
        let fileKey = SharedCacheKey(try #require(LoadedImageFile(of: machOImage)).machO)
        let registry = SharedCacheRegistry.shared
        // What the suite's other tests left behind.
        LoadedImageFileCacheOwnership.waitUntilRelinquished()
        try #require(!registry.hasLiveOwners(for: fileKey))
        registry.evict(groups: registry.registeredGroups, for: fileKey)
        registry.evict(groups: registry.registeredGroups, for: SharedCacheKey(machOImage))

        // An owner of the image, as an indexer is one.
        let owner = NSObject()
        registry.registerLiveOwner(ObjectIdentifier(owner), for: SharedCacheKey(machOImage))
        weak let answers = LoadedImageThunkAnswers.answers(for: machOImage)
        try #require(answers != nil, "the cache keeps the answers")
        #expect(answers?.underlyingTypes(of: thunk).isEmpty == false)
        #expect(!registry.presentGroups(for: fileKey).isEmpty)
        #expect(registry.hasLiveOwners(for: fileKey))

        registry.deregisterLiveOwner(ObjectIdentifier(owner), for: SharedCacheKey(machOImage))
        #expect(answers == nil)
        LoadedImageFileCacheOwnership.waitUntilRelinquished()
        #expect(!registry.hasLiveOwners(for: fileKey))
        #expect(registry.presentGroups(for: fileKey).isEmpty, "\(registry.presentGroups(for: fileKey))")
        withExtendedLifetime(owner) {}
    }

    /// Two images may refer to thunks of a third: SwiftUI and SwiftUICore
    /// both to SwiftUICore's. A cache first used while one of them reads
    /// registers after the other's table knows the file, and whichever goes
    /// last has to take it along.
    @Test func aFileTwoTablesReadLosesItsCachesWithTheLastOfThem() throws {
        let machOImage = try LoadedThunkProbe.loadedImage()
        let thunk = try #require(try LoadedThunkProbe.thunks().first)
        let machOFile = try #require(LoadedImageFile(of: machOImage)).machO
        let fileKey = SharedCacheKey(machOFile)
        LoadedImageFileCacheOwnership.waitUntilRelinquished()
        try #require(!SharedCacheRegistry.shared.hasLiveOwners(for: fileKey))

        var first: LoadedImageThunkAnswers? = LoadedImageThunkAnswers()
        #expect(first?.underlyingTypes(of: thunk).isEmpty == false)
        let lateCache = SharedCache<NSObject>(evictionGroup: SharedCacheEvictionGroup("LoadedImageThunkAnswersTests.late"))
        _ = lateCache.storage(in: machOFile) { _ in NSObject() }
        var second: LoadedImageThunkAnswers? = LoadedImageThunkAnswers()
        #expect(second?.underlyingTypes(of: thunk).isEmpty == false)

        first = nil
        LoadedImageFileCacheOwnership.waitUntilRelinquished()
        #expect(lateCache.contains(in: machOFile), "the second table still reads the file")
        #expect(SharedLoadedImageFile.lists(machOImage))
        second = nil
        #expect(!SharedLoadedImageFile.lists(machOImage))
        LoadedImageFileCacheOwnership.waitUntilRelinquished()
        #expect(!lateCache.contains(in: machOFile))
        #expect(!SharedCacheRegistry.shared.hasLiveOwners(for: fileKey))
    }

    /// A file's readers are not cleared for concurrent use, and two images'
    /// tables may read the same file, or files whose caches they share.
    @Test func noTwoTablesReadAtOnce() async throws {
        let thunks = try LoadedThunkProbe.thunks()
        let resolver = OverlapCountingResolver()
        await AccessorThunkResolution.$taskResolver.withValue(resolver) {
            await withTaskGroup(of: Void.self) { group in
                for _ in 0 ..< 8 {
                    let answers = LoadedImageThunkAnswers()
                    for thunk in thunks {
                        group.addTask { _ = answers.underlyingTypes(of: thunk) }
                    }
                }
            }
        }
        #expect(resolver.readCount == 8 * thunks.count)
        #expect(resolver.greatestOverlap == 1)
    }
}

/// Counts how many of its readings run at once, each kept up long enough for
/// another to start.
private final class OverlapCountingResolver: AccessorThunkResolving, @unchecked Sendable {
    private let lock = NSLock()
    private var runningCount = 0
    private(set) var readCount = 0
    private(set) var greatestOverlap = 0

    func underlyingTypes(forAccessorThunkAt offset: Int, in machO: MachOFile, ownerLayout: AccessorThunkOwnerLayout) -> [ConditionalUnderlyingType] {
        lock.withLock {
            runningCount += 1
            readCount += 1
            greatestOverlap = max(greatestOverlap, runningCount)
        }
        Thread.sleep(forTimeInterval: 0.002)
        lock.withLock { runningCount -= 1 }
        return []
    }
}

/// Goes on reading until it is told to stop.
private final class HoldingResolver: AccessorThunkResolving {
    let isReading = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)

    func underlyingTypes(forAccessorThunkAt offset: Int, in machO: MachOFile, ownerLayout: AccessorThunkOwnerLayout) -> [ConditionalUnderlyingType] {
        isReading.signal()
        _ = release.wait(timeout: .now() + 60)
        return []
    }
}

private struct ConstantAccessorThunkResolver: AccessorThunkResolving {
    let typeName: String

    func underlyingTypes(forAccessorThunkAt offset: Int, in machO: MachOFile, ownerLayout: AccessorThunkOwnerLayout) -> [ConditionalUnderlyingType] {
        let moduleNode = Node.create(kind: .module, contents: .text("Swift"))
        let identifierNode = Node.create(kind: .identifier, contents: .text(typeName))
        return [ConditionalUnderlyingType(availability: nil, typeNode: Node.create(kind: .type, children: [Node.create(kind: .structure, children: [moduleNode, identifierNode])]))]
    }
}

extension LoadedImageThunkAnswers {
    fileprivate func underlyingTypes(of thunk: LoadedThunkProbe.Thunk) -> [ConditionalUnderlyingType] {
        reading(ofThunkAtLoadedAddress: thunk.loadedAddress, ownerLayout: LoadedThunkProbe.ownerLayout).underlyingTypes
    }
}

/// A library with noncopyable stored fields, whose types a deployment target
/// this old makes the compiler hide behind accessor thunks, loaded into the
/// test process.
private enum LoadedThunkProbe {
    static let moduleName = "LoadedThunkProbe"

    /// `Holder`'s, which is not generic.
    static let ownerLayout = AccessorThunkOwnerLayout(genericContext: nil as GenericContext?)

    struct Thunk: Sendable {
        let fieldName: String
        let loadedAddress: UInt
        let expectedType: String
    }

    /// `Ordinary` puts something in `__swift5_types`: noncopyable types go to
    /// `__swift5_types2` alone.
    private static let source = """
    public struct Ordinary { public var value: Int }
    public struct Resource: ~Copyable { public var value: Int }
    public struct Box<Wrapped: ~Copyable>: ~Copyable { public var wrapped: Wrapped }
    public struct Holder: ~Copyable {
        public var resource: Resource
        public var boxedInteger: Box<Int>
        public var boxedString: Box<String>
    }
    """

    private static let expectedTypesByFieldName = [
        "resource": "LoadedThunkProbe.Resource",
        "boxedInteger": "LoadedThunkProbe.Box<Swift.Int>",
        "boxedString": "LoadedThunkProbe.Box<Swift.String>",
    ]

    private static let libraryResult: Result<URL, any Error> = Result {
        try FixtureCompiler.shared.dynamicLibrary(named: moduleName, language: .swift, source: source, arguments: ["-target", "arm64-apple-macos15.0"])
    }

    static func loadedImage() throws -> MachOImage {
        let libraryURL = try libraryResult.get()
        _ = libraryURL.path.withCString { dlopen($0, RTLD_NOW) }
        return try #require(MachOImage(name: libraryURL.deletingPathExtension().lastPathComponent), "the probe library did not load in-process")
    }

    static func thunks() throws -> [Thunk] {
        let machOImage = try loadedImage()
        var thunks: [Thunk] = []
        for descriptor in try machOImage.swift.typeContextDescriptors {
            guard let fieldDescriptor = try? descriptor.typeContextDescriptor.fieldDescriptor(in: machOImage.context) else { continue }
            for record in try fieldDescriptor.records(in: machOImage.context) {
                let fieldName = try record.fieldName(in: machOImage.context)
                guard let expectedType = expectedTypesByFieldName[fieldName],
                      let typeNode = try? SymbolicDemangler.demangleType(for: record.mangledTypeName(in: machOImage.context), in: machOImage.context),
                      let index: UInt = typeNode.first(of: Node.Kind.accessorFunctionReference)?.index?.cast()
                else { continue }
                thunks.append(Thunk(fieldName: fieldName, loadedAddress: UInt(bitPattern: machOImage.ptr) + index, expectedType: expectedType))
            }
        }
        try #require(thunks.count == expectedTypesByFieldName.count, "\(thunks)")
        return thunks
    }
}
