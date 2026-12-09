import Foundation
import Testing
import MachOKit
import MachOFoundation
@_spi(Internals) import MachOAddressResolution
import Demangling
import SwiftSectionFixtureSupport
@testable import SwiftThunkAnalysis

/// A constant metadata address a cache image's thunk returns may lie in
/// another image of the cache: the GOT slot holds the address dyld bound,
/// and AppleMediaServicesUIKitInternal's satisfied arm loads SwiftUI's
/// metadata that way. Read from SwiftUI, two of libswiftCore's records:
/// `Swift.Int`'s struct metadata and `Swift.__EmptyArrayStorage`'s class
/// metadata, both exported.
@Suite(.enabled(if: FullDyldCache.cachedHost != nil, "needs the host's dyld shared cache, where SwiftUI and libswiftCore live"))
struct ForeignCacheMetadataNamingTests {
    private struct Images {
        let reading: MachOFile
        let owning: MachOFile
    }

    private func images() throws -> Images {
        let cache = try #require(FullDyldCache.cachedHost, "no host dyld shared cache").mainCache
        let reading = try #require(cache.machOFile(named: .SwiftUI), "the running system's cache has no SwiftUI")
        let owning = try #require(cache.machOFile(by: .name("libswiftCore")), "the running system's cache has no libswiftCore")
        return Images(reading: reading, owning: owning)
    }

    /// The address `image` exports `symbolName` at.
    private func exportedAddress(of symbolName: String, in image: MachOFile) throws -> UInt64 {
        let exported = try #require(image.exportTrie?.search(by: symbolName), "\(image.imagePath) exports no \(symbolName)")
        let exportedOffset = try #require(exported.offset)
        return try #require(ImageAddressSpace(of: image).address(forExportedSymbolOffset: exportedOffset))
    }

    private func printed(_ node: Node?) async -> String? {
        guard let node else { return nil }
        return await node.print(using: DemangleOptions.default)
    }

    @Test func constantMetadataInAnotherCacheImageIsNamed() async throws {
        let images = try images()
        let environment = MachOThunkEnvironment(machO: images.reading)
        let builder = ThunkTypeNodeBuilder(machO: images.reading, environment: environment, ownerLayout: .unknown)
        let intMetadata = try exportedAddress(of: "_$sSiN", in: images.owning)
        let emptyArrayStorageMetadata = try exportedAddress(of: "_$ss19__EmptyArrayStorageCN", in: images.owning)
        #expect(!environment.addressSpace.containsAddress(intMetadata))
        #expect(!environment.addressSpace.containsAddress(emptyArrayStorageMetadata))
        // In a sub-cache file other than the one SwiftUI's header is in, so
        // the read crosses sub-cache files.
        let readingHeaderAddress = try #require(environment.addressSpace.address(forHeaderOffset: 0))
        let readingSubCache = try #require(images.reading.cacheAndFileOffset(for: readingHeaderAddress)?.0.url)
        let owningSubCache = try #require(images.reading.cacheAndFileOffset(for: intMetadata)?.0.url)
        #expect(readingSubCache != owningSubCache, "\(readingSubCache.lastPathComponent)")

        // A metadata record is data, and a cache lays every image's data out
        // apart from its `__TEXT`, so `CacheImageLocator` — which goes by
        // `__TEXT` alone — answers some other image; the image is found
        // among the libraries SwiftUI links, by their segments.
        let locator = try #require(CacheImageLocator(cacheOf: images.reading))
        #expect(locator.image(containing: intMetadata)?.imagePath != images.owning.imagePath)
        #expect(environment.foreignCacheImage(holding: intMetadata)?.imagePath == images.owning.imagePath)
        #expect(environment.foreignCacheImage(holding: emptyArrayStorageMetadata)?.imagePath == images.owning.imagePath)

        // Named in the image the address lies in: by its own metadata
        // symbol first, so a class — whose record carries no descriptor
        // where a value type's does — is named too.
        #expect(await printed(builder.typeNode(for: .constantMetadata(address: intMetadata))) == "Swift.Int")
        #expect(await printed(builder.typeNode(for: .constantMetadata(address: emptyArrayStorageMetadata))) == "Swift.__EmptyArrayStorage")
    }

    /// A root read from an archived cache, its dependency located in the
    /// host's: the two caches lay their images over the same addresses, so
    /// the host's libswiftCore holds an address of the archived cache by
    /// coincidence. Only an image of the root's own cache holds it.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: "/Volumes/DyldSharedCaches/macOS/26.6/dyld_shared_cache_arm64e"), "needs the archived macOS 26.6 cache"))
    func anImageOfAnotherCacheDoesNotHoldTheRootsAddress() throws {
        let archivedCache = try DyldCache(url: URL(fileURLWithPath: Self.archivedCachePath))
        let root = try #require(archivedCache.machOFile(named: .SwiftUI), "the archived cache has no SwiftUI")
        let archivedLibswiftCore = try #require(archivedCache.machOFile(by: .name("libswiftCore")), "the archived cache has no libswiftCore")
        let hostLibswiftCore = try images().owning
        try #require(root.identifier != hostLibswiftCore.identifier && archivedLibswiftCore.imagePath == hostLibswiftCore.imagePath)

        // An address the host's libswiftCore holds: its `Swift.Int` metadata.
        let hostIntMetadata = try exportedAddress(of: "_$sSiN", in: hostLibswiftCore)
        #expect(DependencyImageResolver.image(holding: hostIntMetadata, among: [hostLibswiftCore], sharingDyldCacheOf: root) == nil)

        // The archived cache's own libswiftCore holds its own.
        let archivedIntMetadata = try exportedAddress(of: "_$sSiN", in: archivedLibswiftCore)
        let holding = DependencyImageResolver.image(holding: archivedIntMetadata, among: [hostLibswiftCore, archivedLibswiftCore], sharingDyldCacheOf: root)
        #expect(holding?.identifier == archivedLibswiftCore.identifier)
    }

    private static let archivedCachePath = "/Volumes/DyldSharedCaches/macOS/26.6/dyld_shared_cache_arm64e"

    /// Without a way to find the image holding it — what the reader did
    /// before, and still does when none is found — the struct is named all
    /// the same, and only by a property of the reader: a cache image's
    /// `MachOFile` takes offsets from the shared region's start, and both
    /// `readElement(offset:)` and `resolveRebase(fileOffset:)` map such an
    /// offset into whichever sub-cache file holds it. So SwiftUI's reader
    /// reads libswiftCore's record and the descriptor it points at, while
    /// SwiftUI's symbol table knows none of libswiftCore's names and the
    /// class goes unnamed.
    @Test func withoutTheOwningImageOnlyTheRecordNamesAForeignAddress() async throws {
        let images = try images()
        let addressSpace = ImageAddressSpace(of: images.reading)
        let intMetadata = try exportedAddress(of: "_$sSiN", in: images.owning)
        let emptyArrayStorageMetadata = try exportedAddress(of: "_$ss19__EmptyArrayStorageCN", in: images.owning)
        #expect(await printed(MetadataNaming.typeNode(forMetadataAt: intMetadata, addressSpace: addressSpace, in: images.reading)) == "Swift.Int")
        #expect(MetadataNaming.typeNode(forMetadataAt: emptyArrayStorageMetadata, addressSpace: addressSpace, in: images.reading) == nil)
    }

    /// The environment's answers about data and classes, with the two calls
    /// of an Objective-C class reference named: what an OBJC thunk of a
    /// cache image reads through.
    private struct ObjCClassCallsEnvironment: ThunkEvaluationEnvironment {
        static let objCOptSelf: UInt64 = 0x10
        static let getObjCClassMetadata: UInt64 = 0x20
        let image: MachOThunkEnvironment
        let classReference: UInt64
        let classAddress: UInt64

        func callee(at address: UInt64) -> ThunkCallee {
            switch address {
            case Self.objCOptSelf: .objCClassObject
            case Self.getObjCClassMetadata: .objCClassMetadata
            default: .unknown
            }
        }

        func pointer(at address: UInt64) -> UInt64? { address == classReference ? classAddress : nil }
        func slotSymbolName(at address: UInt64) -> String? { nil }
        func dataSymbol(at address: UInt64) -> ThunkBoundDataSymbol? { image.dataSymbol(at: address) }
        func objCClassRuntimeName(at address: UInt64) -> String? { image.objCClassRuntimeName(at: address) }
    }

    /// A class reference of SwiftUI to libobjc's `NSObject` holds the class
    /// object's address in libobjc — no class SwiftUI's own class list
    /// holds — and libobjc exports it as `_OBJC_CLASS_$_NSObject`: the
    /// class is named by that export, `__C.NSObject`. Before, only the
    /// reading image's classes were asked about, and the reference named
    /// nothing.
    @Test func objCClassInAnotherCacheImageIsNamedByItsExport() async throws {
        let cache = try #require(FullDyldCache.cachedHost, "no host dyld shared cache").mainCache
        let reading = try #require(cache.machOFile(named: .SwiftUI), "the running system's cache has no SwiftUI")
        let owning = try #require(cache.machOFiles().first { $0.imagePath == "/usr/lib/libobjc.A.dylib" }, "the running system's cache has no libobjc")
        let environment = MachOThunkEnvironment(machO: reading)
        let classAddress = try exportedAddress(of: "_OBJC_CLASS_$_NSObject", in: owning)
        #expect(!environment.addressSpace.containsAddress(classAddress))
        #expect(environment.objCClassRuntimeName(at: classAddress) == nil, "no class of SwiftUI's own")

        let classReference: UInt64 = 0x7E00_0010
        let evaluationEnvironment = ObjCClassCallsEnvironment(image: environment, classReference: classReference, classAddress: classAddress)
        let instructions = [
            ThunkOperation.materializePageAddress(destination: ThunkRegister(number: 8), pageBaseAddress: classReference & ~0xFFF),
            .loadFromMemory(destination: ThunkRegister(number: 0), base: ThunkRegister(number: 8), displacement: Int64(classReference & 0xFFF)),
            .call(target: ObjCClassCallsEnvironment.objCOptSelf),
            .call(target: ObjCClassCallsEnvironment.getObjCClassMetadata),
            .returnFromFunction,
        ].enumerated().map { index, operation in
            ThunkInstruction(address: 0x6000 + UInt64(index * 4), operation: operation, mnemonic: "test")
        }
        var evaluator = ThunkTypeEvaluator(environment: evaluationEnvironment, instructions: instructions)
        let expression = try #require(evaluator.run(policy: .assumeConditionFalse).result)
        #expect(expression == .objCClass(runtimeName: "NSObject"))
        let builder = ThunkTypeNodeBuilder(machO: reading, environment: environment, ownerLayout: .unknown)
        #expect(await printed(builder.typeNode(for: expression)) == "__C.NSObject")
    }
}
