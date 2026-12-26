import Foundation
import Testing
import Demangling
import MachOKit
import MachOFoundation
@_spi(Internals) import MachOAddressResolution
import SwiftSectionFixtureSupport
@testable import SwiftThunkAnalysis

/// A metadata record whose descriptor lies behind zero-filled memory, in an image
/// stripped of the symbol naming the record. The record's pointer to the
/// descriptor resolves to a distance from the image's start; taken for a place in
/// the file it led 256 KB past the descriptor, and the type went unnamed.
@Suite
struct LateSegmentMetadataNamingTests {
    enum ImageKind: String, CaseIterable, Sendable {
        case library, executable
    }

    private static let source = """
    struct Hidden { var number: Int }
    @inline(never) public func hiddenMetadata() -> Any.Type { Hidden.self }
    nonisolated(unsafe) public var zeroFilledMemory = InlineArray<0x40000, UInt8>(repeating: 0)

    """

    private static func image(_ kind: ImageKind) throws -> URL {
        let arguments = ["-swift-version", "5", "-target", "arm64-apple-macosx26.0"] + ["__const", "__constg_swiftt"].flatMap { section in
            ["-Xlinker", "-rename_section", "-Xlinker", "__TEXT", "-Xlinker", section, "-Xlinker", "__RODATA", "-Xlinker", section]
        }
        return switch kind {
        case .library:
            try FixtureCompiler.shared.dynamicLibrary(named: "LateMetadataLibrary", language: .swift, source: source, arguments: arguments)
        case .executable:
            try FixtureCompiler.shared.executable(named: "LateMetadataExecutable", language: .swift, source: source + "print(hiddenMetadata())\n", arguments: arguments)
        }
    }

    @Test(arguments: ImageKind.allCases)
    func aRecordNamesItsTypeThroughALateDescriptor(kind: ImageKind) throws {
        let url = try Self.image(kind)
        let original = try MachOFile(url: url)
        let late = try #require(original.segments64.first { $0.segmentName == "__RODATA" })
        let text = try #require(original.segments64.first { $0.segmentName == "__TEXT" })
        try #require(late.virtualMemoryAddress - text.virtualMemoryAddress != late.fileOffset, "the segment is not displaced, so this shows nothing")

        // Stripping moves nothing: the record's address comes from the original.
        let symbol = try #require(original.symbols.first { $0.name.hasSuffix("6HiddenVN") })
        let address = try #require(ImageAddressSpace(of: original).address(forSymbolValue: symbol.offset))
        let stripped = try MachOFile(url: CompiledFixtureCopies.strippedCopy(of: url))
        try #require(!stripped.symbols.contains { $0.name == symbol.name }, "a symbol names the record")

        let node = try #require(MetadataNaming.typeNode(forMetadataAt: address, addressSpace: ImageAddressSpace(of: stripped), in: stripped))
        #expect(node.print(using: .default).hasSuffix(".Hidden"), "\(node.print(using: .default))")
    }

    @Test func anAccessorNamesItsDescriptor() throws {
        let file = try MachOFile(url: Self.image(.library))
        let accessor = try #require(file.symbols.first { $0.name.hasSuffix("6HiddenVMa") })
        let descriptor = try #require(file.symbols.first { $0.name.hasSuffix("6HiddenVMn") })
        #expect(MetadataAccessorIndex.index(for: file).descriptorOffset(forAccessorOffset: accessor.offset) == file.resolveOffset(at: UInt64(descriptor.offset)))
    }
}
