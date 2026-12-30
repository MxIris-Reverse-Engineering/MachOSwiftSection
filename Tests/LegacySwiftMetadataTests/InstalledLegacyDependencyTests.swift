import Foundation
@testable import LegacySwiftMetadata
import MachOBase
import MachODependencies
import MachOKit
import SwiftSectionFixtureSupport
import Testing

/// Where the images a file links are found, told by the constraint only one of
/// them has the words for: `A.Element: Drawing.Container` takes the name of an
/// associated type of `Other.Sequence`.
@Suite
struct InstalledLegacyDependencyTests {
    private static let frameworkPath = "/System/Library/PrivateFrameworks/News/Drawing.framework"
    private static let dependencyPath = "/usr/lib/libOther.dylib"

    /// The constraints on `Store` in the file at `url`, rewritten as the
    /// public entry point does.
    private static func requirements(ofLibraryAt url: URL, searchPaths: [DependencySearchPath] = []) throws -> [String] {
        let machOFile = try MachOFile(url: url)
        let library = try UpgradedLibrary(originalFile: machOFile, upgradedFile: machOFile.upgradingSwiftMetadata(dependencySearchPaths: searchPaths))
        let requirements = try library.requirements(of: library.type(named: "Drawing.Store"))
        // What is not named is reported.
        #expect(library.source.skippedRecords.isEmpty == (requirements.count == 2))
        return requirements
    }

    private static let completeRequirements = ["A: _$S5Other8SequenceMp", "A.Other.Sequence.Element: Drawing.Container"]

    // MARK: - The system of the file

    @Test("The images a file links are found in the system its own place implies")
    func impliedSystemRoot() throws {
        let systemRoot = try LegacySystemRoot()
        try systemRoot.install(Swift4_2ExampleLibraries.other, at: Self.dependencyPath)
        let libraryURL = try systemRoot.install(Swift4_2ExampleLibraries.drawing(), at: "/usr/lib/libDrawing.dylib")
        #expect(try Self.requirements(ofLibraryAt: libraryURL) == Self.completeRequirements)

        // The dependency is read as it is.
        let dependency = try MachOFile(url: URL(fileURLWithPath: systemRoot.path + Self.dependencyPath))
        #expect(try dependency.swiftMetadataLayoutVersion == .v4_2)
    }

    @Test("Opened through the link at the top of its framework, a file is in the same system")
    func frameworkOpenedThroughItsLink() throws {
        let systemRoot = try LegacySystemRoot()
        try systemRoot.install(Swift4_2ExampleLibraries.other, at: Self.dependencyPath)
        try systemRoot.install(Swift4_2ExampleLibraries.drawing(), at: "\(Self.frameworkPath)/Versions/A/Drawing")
        let linkPath = "\(systemRoot.path)\(Self.frameworkPath)/Drawing"
        try FileManager.default.createSymbolicLink(atPath: linkPath, withDestinationPath: "Versions/A/Drawing")
        #expect(try Self.requirements(ofLibraryAt: URL(fileURLWithPath: linkPath)) == Self.completeRequirements)
    }

    /// The libraries of Mac Catalyst are under `/System/iOSSupport`. Whether
    /// the names they load each other by say so is up to who built them.
    @Test("A library of Mac Catalyst finds the others of its kind and the system's own", arguments: [
        ("", true),
        ("", false),
        ("/System/iOSSupport", true),
        ("/System/iOSSupport", false),
    ] as [(String, Bool)])
    func macCatalyst(dependencyDirectory: String, isInstallNameComplete: Bool) throws {
        let systemRoot = try LegacySystemRoot()
        try systemRoot.install(
            Swift4_2ExampleLibraries.other,
            at: dependencyDirectory + Self.dependencyPath,
            installName: isInstallNameComplete ? nil : Self.dependencyPath
        )
        let installName = "\(Self.frameworkPath)/Versions/A/Drawing"
        let libraryURL = try systemRoot.install(
            Swift4_2ExampleLibraries.drawing(),
            at: "/System/iOSSupport\(installName)",
            installName: isInstallNameComplete ? nil : installName
        )
        #expect(try Self.requirements(ofLibraryAt: libraryURL) == Self.completeRequirements)
    }

    // MARK: - Named search paths

    @Test("A file in no system finds what the search paths name, as a file or as a system")
    func namedSearchPaths() throws {
        let systemRoot = try LegacySystemRoot()
        let dependencyURL = try systemRoot.install(Swift4_2ExampleLibraries.other, at: Self.dependencyPath)
        let installedLibraryURL = try systemRoot.install(Swift4_2ExampleLibraries.drawing(), at: "/usr/lib/libDrawing.dylib")
        let otherPlace = try LegacySystemRoot()
        let libraryURL = URL(fileURLWithPath: otherPlace.path).appendingPathComponent("libDrawing.dylib")
        try FileManager.default.copyItem(at: installedLibraryURL, to: libraryURL)

        #expect(try Self.requirements(ofLibraryAt: libraryURL) == ["A: _$S5Other8SequenceMp"])
        #expect(try Self.requirements(ofLibraryAt: libraryURL, searchPaths: [.machOFile(path: dependencyURL.path)]) == Self.completeRequirements)
        #expect(try Self.requirements(ofLibraryAt: libraryURL, searchPaths: [.systemRoot(path: systemRoot.path)]) == Self.completeRequirements)
        // Nothing in a cache can be read, and a path that is not there costs
        // what it would have given.
        #expect(try Self.requirements(ofLibraryAt: libraryURL, searchPaths: [.systemDyldSharedCache, .systemRoot(path: "/nonexistent")]) == ["A: _$S5Other8SequenceMp"])
    }

    @Test("Of the images a file links, only one with old metadata is handed out, and the same one each time")
    func handedOutImages() throws {
        let systemRoot = try LegacySystemRoot()
        try systemRoot.install(Swift4_2ExampleLibraries.other, at: Self.dependencyPath)
        try systemRoot.install(LegacyMetadataFixture(name: "CurrentDependency", sectionName: "__TEXT,__swift5_types", compilerABIVersion: 7), at: "/usr/lib/libCurrent.dylib")
        try systemRoot.install(LegacyMetadataFixture(name: "PlainDependency", sections: []), at: "/usr/lib/libPlain.dylib")
        try Data("no library".utf8).write(to: URL(fileURLWithPath: "\(systemRoot.path)/usr/lib/libText.dylib"))
        let libraryURL = try systemRoot.install(Swift4_2ExampleLibraries.drawing(), at: "/usr/lib/libDrawing.dylib")

        let dependencies = try InstalledLegacyDependencies(of: MachOFile(url: libraryURL), searchPaths: [])
        let image = try #require(dependencies.image(installedAt: Self.dependencyPath))
        #expect(dependencies.image(installedAt: Self.dependencyPath) === image)
        for installPath in ["/usr/lib/libCurrent.dylib", "/usr/lib/libPlain.dylib", "/usr/lib/libText.dylib", "/usr/lib/libMissing.dylib", "@rpath/libOther.dylib"] {
            #expect(dependencies.image(installedAt: installPath) == nil, "\(installPath)")
        }
    }

    // MARK: - The archive

    /// Without the libraries they link, five constraints of `NewsArticles` and
    /// `TeaTemplate` had to be left out: the names of the associated types are
    /// in `TeaUI` and `libswiftCore`.
    @Test("Nothing is left out of any image of macOS 10.14.3 once the images it links are read", .enabled(if: ArchivedSystem.isArchiveAvailable, "needs the archived macOS 10.12 to 10.15 files"))
    func archivedImages() throws {
        let system = ArchivedSystem(version: "10.14.3")
        var machOFiles: [String: MachOFile] = [:]
        for sectionName in ["__swift4_types", "__swift4_proto"] {
            for (installPath, machOFile) in try system.machOFiles(withSection: sectionName) {
                machOFiles[installPath] = machOFile
            }
        }
        #expect(machOFiles.count > 50)
        var skippedRecords: [String] = []
        for (installPath, machOFile) in machOFiles.sorted(by: { $0.key < $1.key }) {
            let source = try #require(try machOFile.upgradingSwiftMetadata().upgradedSwiftMetadataSource)
            skippedRecords += source.skippedRecords.map { "\(installPath): \($0)" }
        }
        #expect(skippedRecords.isEmpty, "\(skippedRecords.joined(separator: "\n"))")
        if !skippedRecords.isEmpty {
            Swift.print(skippedRecords.joined(separator: "\n"))
        }
    }
}
