import Foundation
import Testing
import MachOKit
import MachOFoundation
@_spi(Internals) import SwiftSymbols

/// Where the suite below finds its cache: a type of its own, because a
/// `@Suite(.enabled(if:))` condition that reads a static of the suite it
/// decorates is a circular macro reference.
private enum ArchivedDeviceCache {
    static let path = "/Volumes/DyldSharedCaches/iOS/26.0/dyld_shared_cache_arm64e"
    static var isAvailable: Bool { FileManager.default.fileExists(atPath: path + ".symbols") }
}

/// An iOS device's dyld shared cache names its images' local symbols
/// `<redacted>` and keeps the real names in the `.symbols` file beside it
/// (MachOKitExtensions proposal `device-cache-local-symbols`): the Swift index
/// has the declarations the image does not export.
@Suite(.enabled(if: ArchivedDeviceCache.isAvailable))
struct DeviceCacheLocalSymbolTests {
    /// `ObservationRegistrar.State.cancel(_:)`, private to Observation.
    private static let privateMemberName = "_$s11Observation0A9RegistrarV5State33_5AE0855755CD62D4521FC18D42BC1E4BLLV6cancelyySiF"
    private static let privateMemberAddress = 0x1_DE48_6BA0

    @Test("a private member of an iOS image is indexed, and known not to be exported")
    func privateMemberIsIndexed() throws {
        let cache = try FullDyldCache(url: URL(fileURLWithPath: ArchivedDeviceCache.path))
        let observation = try #require(cache.machOFile(by: .path("/usr/lib/swift/libswiftObservation.dylib")))
        let store = SwiftSymbolIndexStore.shared

        #expect(store.hasLocalSwiftSymbols(in: observation) == true)
        #expect(store.containsSymbol(named: Self.privateMemberName, in: observation))
        #expect(store.isExported(name: Self.privateMemberName, in: observation) == false)
        let offset = Self.privateMemberAddress - Int(cache.header.sharedRegionStart)
        #expect(observation.symbols(offset: offset)?.contains { $0.name == Self.privateMemberName } == true)
    }
}
