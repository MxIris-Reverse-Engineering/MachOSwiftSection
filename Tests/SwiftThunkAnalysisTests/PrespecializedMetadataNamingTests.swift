import Foundation
import Testing
import MachOKit
import MachOFoundation
@_spi(Internals) import MachOAddressResolution
import SwiftSectionFixtureSupport
@testable import SwiftThunkAnalysis

/// A constant metadata address names its type by the record's descriptor
/// when no metadata symbol sits at the address — and a descriptor names a
/// generic type without its arguments.
///
/// The fixture is compiled with `-prespecialize-generic-metadata`, so the
/// compiler emits `Box<Int>`'s metadata as a constant record: under its
/// full-metadata symbol `…ySiGMf` alone, with no `…N` at the address point,
/// so even the image as compiled has nothing but the record to name it by.
/// (A non-generic type's record naming it is
/// `ForeignCacheMetadataNamingTests`' `Swift.Int`.)
@Suite
struct PrespecializedMetadataNamingTests {
    private static let moduleName = "PrespecializedMetadataProbe"

    private static let source = """
    public struct Box<Element> {
        public var element: Element
        public init(element: Element) { self.element = element }
    }

    @inline(never) public func boxOfIntegerMetadata() -> Any.Type { Box<Int>.self }
    """

    private static let libraryResult: Result<URL, any Error> = Result {
        try FixtureCompiler.shared.dynamicLibrary(
            named: moduleName,
            language: .swift,
            source: source,
            arguments: ["-O", "-target", "arm64-apple-macosx15.0", "-Xfrontend", "-prespecialize-generic-metadata"]
        )
    }

    /// The address point of the record the full-metadata symbol
    /// `symbolName` is at: two words in, past the layout string and the
    /// value witness table (`TargetTypeMetadataHeader`, `Metadata.h`).
    private func addressPoint(ofFullMetadataNamed symbolName: String, in machOFile: MachOFile) throws -> UInt64 {
        let symbol = try #require(machOFile.symbols.first { $0.name == symbolName }, "the fixture has no \(symbolName)")
        let fullMetadataAddress = try #require(ImageAddressSpace(of: machOFile).address(forSymbolValue: symbol.offset))
        return fullMetadataAddress + 16
    }

    /// `Box<Int>`'s record reads as `Box` through its descriptor — a real
    /// type, and the wrong one. It names nothing.
    @Test func aGenericTypesSpecializedRecordNamesNoType() throws {
        let machOFile = try HostSlice.machOFile(at: try Self.libraryResult.get())
        let addressSpace = ImageAddressSpace(of: machOFile)
        let boxOfInteger = try addressPoint(ofFullMetadataNamed: "_$s27PrespecializedMetadataProbe3BoxVySiGMf", in: machOFile)
        #expect(!machOFile.symbols.contains { addressSpace.address(forSymbolValue: $0.offset) == boxOfInteger }, "a symbol names the address point")
        // The premise: a struct's record, whose descriptor is `Box`'s.
        let kind: UInt64 = try machOFile.readElement(offset: try #require(addressSpace.offset(forAddress: boxOfInteger)))
        try #require(kind == 0x200, "the word at the address point is no struct kind: \(String(kind, radix: 16))")
        #expect(MetadataNaming.typeNode(forMetadataAt: boxOfInteger, addressSpace: addressSpace, in: machOFile) == nil)
    }
}
