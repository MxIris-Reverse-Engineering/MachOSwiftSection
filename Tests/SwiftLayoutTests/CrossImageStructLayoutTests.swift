import Foundation
import Testing
import MachOKit
import MachOFoundation
import Demangling
@testable import MachOSwiftSection
@testable import SwiftLayout
import SwiftSectionFixtureSupport

/// A struct whose layout its attributes decide — `@_alignment`, `@_rawLayout` —
/// used from another image. Its fields do not tell the layout; the compiler
/// records it, in the image declaring the struct only, and once for every argument
/// of a generic one. A C struct is recorded the other way around: in the images
/// using it, which a generic type of another image laying it out is not.
@Suite
struct CrossImageStructLayoutTests {
    private struct Libraries {
        let user: URL
        let declaring: URL
    }

    private static let libraries = Result {
        let modulesDirectory = FixtureCompiler.shared.productsDirectory.appendingPathComponent("DeclaringFixtureModule")
        try FileManager.default.createDirectory(at: modulesDirectory, withIntermediateDirectories: true)
        let declaring = try FixtureCompiler.shared.dynamicLibrary(
            named: "DeclaringFixture",
            language: .swift,
            source: """
            @_alignment(16) public struct Aligned { public var value: Int8 }
            @_rawLayout(size: 12, alignment: 4) public struct FixedStorage: ~Copyable { public init() {} }
            @_alignment(16) public struct AlignedGeneric<Tag> { public var value: Int8 }
            @_rawLayout(size: 12, alignment: 4) public struct GenericStorage<Tag>: ~Copyable { public init() {} }
            public struct PairedBox<Value> { public var flag: Int32; public var value: Value }
            """,
            arguments: [
                "-swift-version", "5", "-target", "arm64-apple-macosx15.0", "-enable-experimental-feature", "RawLayout",
                "-emit-module", "-emit-module-path", modulesDirectory.appendingPathComponent("DeclaringFixture.swiftmodule").path,
            ]
        )
        let header = modulesDirectory.appendingPathComponent("UserFixture-Bridging.h")
        try """
        #pragma pack(push, 4)
        typedef struct { long long value; int scale; unsigned flags; long long epoch; } PackedTime;
        #pragma pack(pop)
        """.write(to: header, atomically: true, encoding: .utf8)
        let user = try FixtureCompiler.shared.dynamicLibrary(
            named: "UserFixture",
            language: .swift,
            source: """
            import DeclaringFixture
            public struct HoldsAligned { public var flag: Int8; public var aligned: Aligned; public var text: String }
            public struct HoldsAlignedGeneric { public var flag: Int8; public var aligned: AlignedGeneric<Int>; public var text: String }
            public struct HoldsPackedTime { public var time: PackedTime; public var box: PairedBox<PackedTime> }
            @_cdecl("userFixtureStoreGenericNone") public func storeGenericNone(_ destination: UnsafeMutableRawPointer) {
                destination.assumingMemoryBound(to: HoldsAlignedGeneric?.self).initialize(to: nil)
            }
            public func packedTime() -> Any.Type { PackedTime.self }
            @_cdecl("userFixtureStoreNone") public func storeNone(_ destination: UnsafeMutableRawPointer) {
                destination.assumingMemoryBound(to: HoldsAligned?.self).initialize(to: nil)
            }
            @_cdecl("userFixtureOptionalSize") public func optionalSize(_ index: Int) -> Int {
                [
                    MemoryLayout<HoldsAligned?>.size, MemoryLayout<HoldsAlignedGeneric?>.size, MemoryLayout<FixedStorage?>.size,
                    MemoryLayout<GenericStorage<Int>?>.size, MemoryLayout<PairedBox<PackedTime>?>.size,
                ][index]
            }
            """,
            arguments: [
                "-swift-version", "5", "-O", "-target", "arm64-apple-macosx15.0", "-I", modulesDirectory.path, declaring.path,
                "-import-objc-header", header.path,
                "-Xlinker", "-rpath", "-Xlinker", declaring.deletingLastPathComponent().path,
            ]
        )
        return Libraries(user: user, declaring: declaring)
    }

    private static func calculator() throws -> StaticLayoutCalculator<MachOFile> {
        let libraries = try libraries.get()
        return try StaticLayoutCalculator(imageUniverse: .dependencyClosure(root: MachOFile(url: libraries.user), dependencyImages: [MachOFile(url: libraries.declaring)]))
    }

    private static func function<Function>(_ name: String, as type: Function.Type) throws -> Function {
        let path = try libraries.get().user.path
        let handle = try #require(dlopen(path, RTLD_NOW), "cannot load \(path)")
        return unsafeBitCast(try #require(dlsym(handle, name)), to: type)
    }

    @Test(arguments: [
        ("11UserFixture12HoldsAlignedV", 0, "userFixtureStoreNone"),
        ("11UserFixture19HoldsAlignedGenericV", 1, "userFixtureStoreGenericNone"),
    ])
    func aFieldBehindAnAlignedStructIsWhereTheCompilerPutsIt(mangledTypeName: String, sizeIndex: Int, storeNoneName: String) throws {
        let optionalLayout = try Self.calculator().optionalLayout(forWrappedTypeNode: demangleAsNode(mangledTypeName, isType: true))
        let size = try Self.function("userFixtureOptionalSize", as: (@convention(c) (Int) -> Int).self)(sizeIndex)
        #expect(optionalLayout.layout.size == size)

        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: size, alignment: 16)
        defer { buffer.deallocate() }
        buffer.initializeMemory(as: UInt8.self, repeating: 0xAA)
        try Self.function(storeNoneName, as: (@convention(c) (UnsafeMutableRawPointer) -> Void).self)(#require(buffer.baseAddress))
        let tested = try #require(optionalLayout.testedNonePattern)
        #expect(tested.bytes.allSatisfy { buffer[$0.offset] == $0.value }, "tests \(tested), the compiler stores \(Array(buffer))")
    }

    @Test(arguments: [
        ("16DeclaringFixture12FixedStorageV", 2, 12),
        ("16DeclaringFixture14GenericStorageVySiG", 3, 12),
        ("16DeclaringFixture9PairedBoxVySo10PackedTimeaG", 4, 28),
    ])
    func theTagByteFollowsTheSizeTheRecordGives(mangledTypeName: String, sizeIndex: Int, tagByteOffset: Int) throws {
        let optionalLayout = try Self.calculator().optionalLayout(forWrappedTypeNode: demangleAsNode(mangledTypeName, isType: true))
        #expect(optionalLayout.noneEncoding == .tagByte(offset: tagByteOffset))
        #expect(try optionalLayout.layout.size == Self.function("userFixtureOptionalSize", as: (@convention(c) (Int) -> Int).self)(sizeIndex))
    }
}
