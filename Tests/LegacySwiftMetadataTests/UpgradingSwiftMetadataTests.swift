import Foundation
@testable import LegacySwiftMetadata
import MachOBase
import MachOKit
import SwiftSectionFixtureSupport
import Testing

@Suite
struct UpgradingSwiftMetadataTests {
    private static func swift4_2File() throws -> MachOFile {
        try LegacyMetadataFixture(name: "UpgradedLibrary", sectionName: "__TEXT,__swift4_types", compilerABIVersion: 6).machOFile()
    }

    // MARK: - What is not rewritten

    @Test("A file in the current layout is returned as it is")
    func currentLayoutIsReturned() throws {
        let machOFile = try LegacyMetadataFixture(name: "CurrentLayout", sectionName: "__TEXT,__swift5_types", compilerABIVersion: 7).machOFile()
        #expect(try machOFile.upgradingSwiftMetadata() === machOFile)
        #expect(machOFile.upgradedSwiftMetadataSource == nil)
    }

    @Test("Swift 2.x and 4.1 are reported as unsupported", arguments: [(3, .v1_0), (6, .v4_1)] as [(UInt8, SwiftMetadataLayoutVersion)])
    func unsupportedLayout(compilerABIVersion: UInt8, layoutVersion: SwiftMetadataLayoutVersion) throws {
        let machOFile = try LegacyMetadataFixture(name: "UnsupportedLayout", sectionName: "__TEXT,__swift2_proto", compilerABIVersion: compilerABIVersion).machOFile()
        #expect(throws: SwiftMetadataUpgradeError.unsupportedLayout(layoutVersion)) { try machOFile.upgradingSwiftMetadata() }
    }

    @Test("An old file for another architecture is reported")
    func unsupportedArchitecture() throws {
        let machOFile = try LegacyMetadataFixture(name: "OtherArchitecture", sectionName: "__TEXT,__swift4_types", compilerABIVersion: 6, architecture: .arm64).machOFile()
        #expect(throws: SwiftMetadataUpgradeError.unsupportedArchitecture(.arm64)) { try machOFile.upgradingSwiftMetadata() }
    }

    @Test("An old image inside a dyld shared cache is reported by its path")
    func imageInsideDyldSharedCache() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("UpgradingSwiftMetadataTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        // The least a cache can be: its magic, no mappings, and one image.
        let headerOffset = 0x4000
        var cacheContents = Data("dyld_v1  x86_64".utf8)
        cacheContents.append(Data(count: headerOffset - cacheContents.count))
        let library = LegacyMetadataFixture(name: "CachedLibrary", sectionName: "__TEXT,__swift4_types", compilerABIVersion: 6)
        try cacheContents.append(Data(contentsOf: library.libraryURL()))
        let cacheURL = directory.appendingPathComponent("dyld_shared_cache_x86_64")
        try cacheContents.write(to: cacheURL)

        let imagePath = "/usr/lib/libCachedLibrary.dylib"
        let cache = try DyldCache(url: cacheURL)
        let machOFile = try MachOFile(url: cacheURL, imagePath: imagePath, headerStartOffsetInCache: headerOffset, cache: cache)
        #expect(throws: SwiftMetadataUpgradeError.insideDyldSharedCache(imagePath: imagePath)) { try machOFile.upgradingSwiftMetadata() }
    }

    /// A library of functions alone, as some overlays of the system are.
    private static func libraryWithoutSections(named name: String, function: String, compilerABIVersion: UInt8, architecture: LegacyMetadataFixture.Architecture = .x86_64) throws -> MachOFile {
        try LegacyMetadataFixture(
            name: name,
            sections: [.init("__TEXT,__legacy_code", Swift3Assembly.function(function))],
            compilerABIVersion: compilerABIVersion,
            architecture: architecture
        ).machOFile()
    }

    @Test("A file with Swift 3 or 4.0 symbols and no Swift section gets the names of Swift 5", arguments: [
        ("_TF7Drawing4drawFSiT_", 4),
        ("_T07Drawing4drawySiF", 5),
    ] as [(String, UInt8)])
    func symbolsWithoutSections(symbolName: String, compilerABIVersion: UInt8) throws {
        let machOFile = try Self.libraryWithoutSections(named: "SymbolsWithoutSections", function: symbolName, compilerABIVersion: compilerABIVersion)
        #expect(try machOFile.swiftMetadataLayoutVersion == nil)
        let library = try UpgradedLibrary(originalFile: machOFile, upgradedFile: machOFile.upgradingSwiftMetadata())
        #expect(library.source.layoutVersion == .v3_0)
        #expect(library.source.skippedRecords.isEmpty)
        #expect(library.types.isEmpty)
        #expect(try library.machOFile.symbolAddress("_$s7Drawing4drawyySiF") == machOFile.symbolAddress("_" + symbolName))
    }

    /// Nothing says that it has old symbols, so it is no error either.
    @Test("A file without a Swift section that could not be rewritten is returned as it is")
    func otherFilesWithoutSections() throws {
        let otherArchitecture = try Self.libraryWithoutSections(named: "OtherWithoutSections", function: "_TF7Drawing4drawFSiT_", compilerABIVersion: 4, architecture: .arm64)
        #expect(try otherArchitecture.upgradingSwiftMetadata() === otherArchitecture)
        let olderCompiler = try Self.libraryWithoutSections(named: "OlderWithoutSections", function: "_TF7Drawing4drawFSiT_", compilerABIVersion: 3)
        #expect(try olderCompiler.upgradingSwiftMetadata() === olderCompiler)
        // Cut off before its end, which fails a file with a Swift section.
        let wholeLibrary = try Self.libraryWithoutSections(named: "TruncatedWithoutSections", function: "_TF7Drawing4drawFSiT_", compilerABIVersion: 4)
        let truncatedLibrary = try MachOFile(url: CompiledFixtureCopies.patchedCopy(of: #require(wholeLibrary.url)) { contents, _ in
            contents.removeLast(16)
        })
        #expect(try truncatedLibrary.upgradingSwiftMetadata() === truncatedLibrary)
        // Of the lists that are read for the symbols, one goes on behind the
        // end of the file.
        let libraryWithDamagedList = try MachOFile(url: CompiledFixtureCopies.patchedCopy(of: #require(wholeLibrary.url)) { contents, machOFile in
            let section = try #require(try LegacyImage(machOFile).section(named: "__legacy_code"))
            let name = Array("__objc_classlist".utf8)
            contents.replaceSubrange(section.headerFileOffset ..< section.headerFileOffset + name.count, with: name)
            let sizeOffset = section.headerFileOffset + 40
            let size: UInt64 = 0x1000_0000
            contents.replaceSubrange(sizeOffset ..< sizeOffset + 8, with: withUnsafeBytes(of: size.littleEndian) { Array($0) })
        })
        #expect(try libraryWithDamagedList.upgradingSwiftMetadata() === libraryWithDamagedList)
    }

    @Test("A file cut off before its end is reported as damaged")
    func truncatedFile() throws {
        let library = LegacyMetadataFixture(name: "TruncatedLibrary", sectionName: "__TEXT,__swift4_types", compilerABIVersion: 6)
        let truncatedLibrary = try CompiledFixtureCopies.patchedCopy(of: library.libraryURL()) { contents, _ in
            contents.removeLast(16)
        }
        let machOFile = try MachOFile(url: truncatedLibrary)
        #expect {
            try machOFile.upgradingSwiftMetadata()
        } throws: { error in
            guard case SwiftMetadataUpgradeError.malformedRecord(section: "__LINKEDIT", _) = error else { return false }
            return true
        }
    }

    // MARK: - The rewritten copy

    @Test("A rewritten file knows the original and its layout, and is not rewritten again", arguments: [
        ("__TEXT,__swift4_types", 6, .v4_2),
        ("__TEXT,__swift3_fieldmd", 5, .v3_0),
    ] as [(String, UInt8, SwiftMetadataLayoutVersion)])
    func sourceOfRewrittenFile(sectionName: String, compilerABIVersion: UInt8, layoutVersion: SwiftMetadataLayoutVersion) throws {
        let machOFile = try LegacyMetadataFixture(name: "RewrittenLibrary", sectionName: sectionName, compilerABIVersion: compilerABIVersion).machOFile()
        let upgradedFile = try machOFile.upgradingSwiftMetadata()
        #expect(upgradedFile !== machOFile)
        let source = try #require(upgradedFile.upgradedSwiftMetadataSource)
        #expect(source.url == machOFile.url)
        #expect(source.layoutVersion == layoutVersion)
        #expect(source.unrecordedFacts.contains(.methodOverrides))
        #expect(source.unrecordedFacts.contains(.virtualMethods) == (layoutVersion == .v3_0))
        #expect(machOFile.upgradedSwiftMetadataSource == nil)
        #expect(try upgradedFile.upgradingSwiftMetadata() === upgradedFile)
    }

    /// An entry of a fileset is the one other value MachOKit makes from the
    /// opening of a file outside a cache.
    @Test("Every value made from one opening knows the original; another opening does not")
    func sourceIsSharedWithinOneOpening() throws {
        let machOFile = try Self.swift4_2File()
        let upgradedFile = try machOFile.upgradingSwiftMetadata()
        let sibling = try MachOFile(url: nil, headerStartOffsetInFileset: 0, fileset: upgradedFile)
        #expect(sibling.upgradedSwiftMetadataSource == upgradedFile.upgradedSwiftMetadataSource)
        #expect(try Self.swift4_2File().upgradedSwiftMetadataSource == nil)
    }

    @Test("A rewritten file has a UUID of its own, the same each time")
    func identityOfRewrittenFile() throws {
        let machOFile = try Self.swift4_2File()
        let originalUUID = try #require(machOFile.uuid)
        let firstCopy = try machOFile.upgradingSwiftMetadata()
        let secondCopy = try machOFile.upgradingSwiftMetadata()
        let derivedUUID = try #require(firstCopy.uuid)
        #expect(derivedUUID != originalUUID)
        #expect(derivedUUID == secondCopy.uuid)
        #expect(derivedUUID.uuid.6 >> 4 == 5, "not a version 5 UUID")
        #expect(derivedUUID.uuid.8 >> 6 == 0b10, "not an RFC 9562 UUID")
        #expect(firstCopy.identifier != machOFile.identifier)
        #expect(firstCopy.identifier == secondCopy.identifier)
    }

    @Test("A file without a UUID gets one, so that no cache takes the copy for the original")
    func fileWithoutUUID() throws {
        var library = LegacyMetadataFixture(name: "LibraryWithoutUUID", sectionName: "__TEXT,__swift4_types", compilerABIVersion: 6)
        library.linkerArguments = ["-Wl,-no_uuid", "-Wl,-headerpad,0x200"]
        let machOFile = try library.machOFile()
        try #require(machOFile.uuid == nil)
        let firstCopy = try machOFile.upgradingSwiftMetadata()
        let secondCopy = try machOFile.upgradingSwiftMetadata()
        #expect(firstCopy.uuid != nil)
        #expect(firstCopy.uuid == secondCopy.uuid)
        #expect(firstCopy.identifier != machOFile.identifier)
        #expect(firstCopy.imagePath == machOFile.imagePath)
        #expect(firstCopy.symbols.map(\.name) == machOFile.symbols.map(\.name))
    }

    @Test("A rewritten file is in memory only, under the original's path")
    func rewrittenFileIsInMemory() throws {
        let machOFile = try Self.swift4_2File()
        let upgradedFile = try machOFile.upgradingSwiftMetadata()
        #expect(upgradedFile.url == nil)
        #expect(upgradedFile.imagePath == machOFile.imagePath)
        #expect(upgradedFile.symbols.map(\.name) == machOFile.symbols.map(\.name))
        #expect(upgradedFile.exportedSymbols.map(\.name) == machOFile.exportedSymbols.map(\.name))
    }

    @Test("Of a fat file, only the slice asked for is rewritten")
    func sliceOfFatFile() throws {
        let library = LegacyMetadataFixture(name: "UniversalLibrary", sectionName: "__TEXT,__swift4_types", compilerABIVersion: 6, architecture: .universal)
        let slice = try library.slice(for: .x86_64)
        try #require(slice.headerStartOffset > 0)
        let upgradedFile = try slice.upgradingSwiftMetadata()
        #expect(upgradedFile.headerStartOffset == 0)
        #expect(upgradedFile.header.cpuType == .x86_64)
        #expect(upgradedFile.symbols.map(\.name) == slice.symbols.map(\.name))
        #expect(upgradedFile.upgradedSwiftMetadataSource?.url == slice.url)

        let otherSlice = try library.slice(for: .arm64)
        #expect(throws: SwiftMetadataUpgradeError.unsupportedArchitecture(.arm64)) { try otherSlice.upgradingSwiftMetadata() }
    }
}
