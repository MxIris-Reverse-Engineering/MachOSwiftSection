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
/// records it, in the image declaring the struct only.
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
            """,
            arguments: [
                "-swift-version", "5", "-target", "arm64-apple-macosx15.0", "-enable-experimental-feature", "RawLayout",
                "-emit-module", "-emit-module-path", modulesDirectory.appendingPathComponent("DeclaringFixture.swiftmodule").path,
            ]
        )
        let user = try FixtureCompiler.shared.dynamicLibrary(
            named: "UserFixture",
            language: .swift,
            source: """
            import DeclaringFixture
            public struct HoldsAligned { public var flag: Int8; public var aligned: Aligned; public var text: String }
            @_cdecl("userFixtureStoreNone") public func storeNone(_ destination: UnsafeMutableRawPointer) {
                destination.assumingMemoryBound(to: HoldsAligned?.self).initialize(to: nil)
            }
            @_cdecl("userFixtureOptionalSize") public func optionalSize(_ index: Int) -> Int {
                [MemoryLayout<HoldsAligned?>.size, MemoryLayout<FixedStorage?>.size][index]
            }
            """,
            arguments: [
                "-swift-version", "5", "-O", "-target", "arm64-apple-macosx15.0", "-I", modulesDirectory.path, declaring.path,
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

    @Test func aFieldBehindAnAlignedStructIsWhereTheCompilerPutsIt() throws {
        let optionalLayout = try Self.calculator().optionalLayout(forWrappedTypeNode: demangleAsNode("11UserFixture12HoldsAlignedV", isType: true))
        let size = try Self.function("userFixtureOptionalSize", as: (@convention(c) (Int) -> Int).self)(0)
        #expect(optionalLayout.layout.size == size)

        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: size, alignment: 16)
        defer { buffer.deallocate() }
        buffer.initializeMemory(as: UInt8.self, repeating: 0xAA)
        try Self.function("userFixtureStoreNone", as: (@convention(c) (UnsafeMutableRawPointer) -> Void).self)(#require(buffer.baseAddress))
        let tested = try #require(optionalLayout.testedNonePattern)
        #expect(tested.bytes.allSatisfy { buffer[$0.offset] == $0.value }, "tests \(tested), the compiler stores \(Array(buffer))")
    }

    @Test func rawStorageHasTheSizeItsDeclarationGives() throws {
        let optionalLayout = try Self.calculator().optionalLayout(forWrappedTypeNode: demangleAsNode("16DeclaringFixture12FixedStorageV", isType: true))
        #expect(optionalLayout.noneEncoding == .tagByte(offset: 12))
        #expect(try optionalLayout.layout.size == Self.function("userFixtureOptionalSize", as: (@convention(c) (Int) -> Int).self)(1))
    }
}
