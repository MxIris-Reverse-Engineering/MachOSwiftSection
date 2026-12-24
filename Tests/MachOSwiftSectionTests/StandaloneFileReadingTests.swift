import Foundation
import Testing
import MachOKit
import MachOReading
import SwiftSectionFixtureSupport

/// A read of a standalone file — one not read out of a dyld shared cache —
/// comes from the file's own mapping and never goes back to its path.
///
/// Every read asks the file for the sub-cache an offset lies in, which only
/// an image of a cache has. MachOKit's `cache` answered that by opening the
/// file's path as a dyld cache, and for a standalone file it failed and was
/// asked again on the next read: each read mapped and unmapped the whole file,
/// two thirds of the time spent reading the iOS 18.5 simulator's SwiftUI.
///
/// The test opens a copy of the fixture, then puts a dyld cache header at the
/// copy's path. The file's mapping keeps the original bytes, so a read that
/// went back to the path would come from the header instead.
@Suite
struct StandaloneFileReadingTests {
    private static var isHostDyldCacheAvailable: Bool {
        FileManager.default.fileExists(atPath: DyldSharedCachePath.current.path)
    }

    @Test(.enabled(if: isHostDyldCacheAvailable))
    func readsComeFromTheFileEvenAfterItsPathNamesADyldCache() throws {
        let temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("StandaloneFileReadingTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        guard case .machO(let fixture) = try loadFromFile(named: .SwiftFixture) else {
            Issue.record("the fixture is expected to be a thin file")
            return
        }
        let copyURL = temporaryDirectory.appendingPathComponent("SwiftFixture")
        try FileManager.default.copyItem(at: fixture.url, to: copyURL)
        guard case .machO(let machOFile) = try MachOKit.loadFromFile(url: copyURL) else {
            Issue.record("the copy is expected to be a thin file")
            return
        }
        let magic: UInt32 = try machOFile.context.readElement(at: 0)
        let headerBytes: [UInt8] = try machOFile.context.readElements(at: 0, numberOfElements: 64)
        #expect(!machOFile.isLoadedFromDyldCache)

        // Replace, not overwrite: the mapping `machOFile` reads keeps the
        // fixture's bytes.
        let cacheHeaderBytes = try Self.hostCacheHeaderBytes()
        try cacheHeaderBytes.write(to: copyURL, options: .atomic)
        // The reads below rule a trip to the path out only while one would come
        // back with the header: the path opens as a cache, and that cache maps
        // offset 0 to its first byte.
        let cacheAtPath = try DyldCache(url: copyURL)
        #expect(cacheAtPath.fileOffset(of: cacheAtPath.mainCacheHeader.sharedRegionStart) == 0)

        #expect(try machOFile.context.readElement(at: 0) as UInt32 == magic)
        #expect(try machOFile.context.readElements(at: 0, numberOfElements: 64) as [UInt8] == headerBytes)
    }

    /// The first bytes of the host's dyld cache, made to name no mapping and no
    /// sub-cache: enough for MachOKit to accept a file as a cache.
    private static func hostCacheHeaderBytes() throws -> Data {
        let fileHandle = try FileHandle(forReadingFrom: URL(fileURLWithPath: DyldSharedCachePath.current.path))
        defer { try? fileHandle.close() }
        var headerBytes = try #require(try fileHandle.read(upToCount: 0x10000))
        // These bytes end before what the header leads to, and MachOKit opens
        // no cache that was cut off, so the header says there is nothing:
        // `mappingCount`, `mappingWithSlideCount` and `subCacheArrayCount` of
        // `dyld_cache_header`.
        for countOffset in [0x14, 0x13C, 0x18C] {
            headerBytes.replaceSubrange(countOffset ..< countOffset + 4, with: Data(count: 4))
        }
        return headerBytes
    }
}
