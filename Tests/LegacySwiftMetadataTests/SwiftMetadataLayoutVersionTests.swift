import Foundation
import LegacySwiftMetadata
import MachOBase
import MachOKit
import SwiftSectionFixtureSupport
import Testing

@Suite
struct SwiftMetadataLayoutVersionTests {
    @Test("A layout is told by its sections, and before Swift 4.2 by the compiler's version byte", arguments: [
        ("__TEXT,__swift5_types", 7, .v5_0),
        ("__TEXT,__swift4_types", 6, .v4_2),
        ("__TEXT,__swift4_types", nil, .v4_2),
        ("__TEXT,__swift3_reflstr", 6, .v4_1),
        ("__TEXT,__swift3_fieldmd", 5, .v3_0),
        ("__TEXT,__swift2_types", 4, .v3_0),
        ("__TEXT,__swift2_proto", 3, .v1_0),
        ("__TEXT,__swift2_proto", 1, .v1_0),
    ] as [(sectionName: String, compilerABIVersion: UInt8?, layoutVersion: SwiftMetadataLayoutVersion)])
    func layoutIsRecognized(sectionName: String, compilerABIVersion: UInt8?, layoutVersion: SwiftMetadataLayoutVersion) throws {
        let machOFile = try LegacyMetadataFixture(name: "RecognizedLayout", sectionName: sectionName, compilerABIVersion: compilerABIVersion).machOFile()
        #expect(try machOFile.swiftMetadataLayoutVersion == layoutVersion)
    }

    @Test("A file without Swift has no layout and is returned as it is", arguments: [nil, 6] as [UInt8?])
    func fileWithoutSwift(compilerABIVersion: UInt8?) throws {
        let machOFile = try LegacyMetadataFixture(name: "WithoutSwift", sections: [], compilerABIVersion: compilerABIVersion).machOFile()
        #expect(try machOFile.swiftMetadataLayoutVersion == nil)
        #expect(try machOFile.upgradingSwiftMetadata() === machOFile)
        #expect(machOFile.upgradedSwiftMetadataSource == nil)
    }

    /// 0 is what clang writes, and 7 belongs with sections named otherwise.
    @Test("An old layout the file does not name is not guessed", arguments: [nil, 0, 7] as [UInt8?])
    func undeterminedLayout(compilerABIVersion: UInt8?) throws {
        let machOFile = try LegacyMetadataFixture(name: "UndeterminedLayout", sectionName: "__TEXT,__swift2_types", compilerABIVersion: compilerABIVersion).machOFile()
        #expect(throws: SwiftMetadataUpgradeError.undeterminedLayout) { try machOFile.swiftMetadataLayoutVersion }
        #expect(throws: SwiftMetadataUpgradeError.undeterminedLayout) { try machOFile.upgradingSwiftMetadata() }
    }
}

/// The standard libraries of real systems, which are only on the Mac that
/// holds the archive.
@Suite(.enabled(if: ArchivedStandardLibraryLayoutTests.isArchiveAvailable, "needs the archived macOS 10.12 to 10.15 files"))
struct ArchivedStandardLibraryLayoutTests {
    private static let layoutVersions: [(systemVersion: String, layoutVersion: SwiftMetadataLayoutVersion)] = [
        ("10.12.6", .v3_0),
        ("10.13.6", .v3_0),
        ("10.14.3", .v4_2),
        ("10.14.4", .v5_0),
        ("10.15.7", .v5_0),
    ]

    static var isArchiveAvailable: Bool {
        layoutVersions.contains { FileManager.default.fileExists(atPath: ExtractedSystemRoot.macOS($0.systemVersion).path) }
    }

    @Test("Each system's standard library is in the layout its compiler wrote", arguments: ArchivedStandardLibraryLayoutTests.layoutVersions)
    func standardLibraryLayout(systemVersion: String, layoutVersion: SwiftMetadataLayoutVersion) throws {
        let rootPath = ExtractedSystemRoot.macOS(systemVersion).path
        // In a private framework until 10.14.4 made it part of the system.
        let candidatePaths = [
            "\(rootPath)/System/Library/PrivateFrameworks/Swift/libswiftCore.dylib",
            "\(rootPath)/usr/lib/swift/libswiftCore.dylib",
        ]
        let path = try #require(
            candidatePaths.first { FileManager.default.fileExists(atPath: $0) },
            "no libswiftCore of macOS \(systemVersion); looked for \(candidatePaths.joined(separator: ", "))"
        )
        let slices: [MachOFile] = switch try File.loadFromFile(url: URL(fileURLWithPath: path)) {
        case .machO(let machOFile): [machOFile]
        case .fat(let fatFile): try fatFile.machOFiles()
        }
        let machOFile = try #require(slices.first { $0.header.cpuType == .x86_64 }, "\(path) has no x86_64 slice")
        #expect(try machOFile.swiftMetadataLayoutVersion == layoutVersion)
    }
}
