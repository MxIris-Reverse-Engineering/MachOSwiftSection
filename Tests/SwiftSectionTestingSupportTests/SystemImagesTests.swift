import Foundation
import Testing
import MachOKit
import MachOKitExtensions
import SwiftSectionFixtureSupport

/// Where a version axis finds the images of one system. Only the integration
/// dumps read the archived systems, and nothing runs those automatically, so
/// an image taken from the wrong place would go unnoticed.
@Suite
struct SystemImagesTests {
    // MARK: - Extracted systems

    @Test("A framework is found in the location asked for, public or private")
    func frameworkIsFoundInItsLocation() throws {
        let root = try TemporarySystemRoot()
        try root.install(framework: "Shared", in: "/System/Library/Frameworks", architectures: ["x86_64"])
        try root.install(framework: "Shared", in: "/System/iOSSupport/System/Library/Frameworks", architectures: ["x86_64"])
        try root.install(framework: "CatalystOnly", in: "/System/iOSSupport/System/Library/PrivateFrameworks", architectures: ["x86_64"])
        let images = try ExtractedSystemRoot(path: root.path, versionLabel: "10.15").openImages()

        let systemImage = try #require(try images.machOFile(named: "Shared", installedIn: .macOS))
        #expect(systemImage.url?.path == "\(root.path)/System/Library/Frameworks/Shared.framework/Shared")
        let catalystImage = try #require(try images.machOFile(named: "Shared", installedIn: .macCatalyst))
        #expect(catalystImage.url?.path == "\(root.path)/System/iOSSupport/System/Library/Frameworks/Shared.framework/Shared")

        #expect(try images.machOFile(named: "CatalystOnly", installedIn: .macCatalyst) != nil)
        #expect(try images.machOFile(named: "CatalystOnly", installedIn: .macOS) == nil)
    }

    @Test("A fat file is read through its x86_64 slice", arguments: [["x86_64", "arm64"], ["arm64", "x86_64"]])
    func fatFileIsReadThroughItsIntelSlice(architectures: [String]) throws {
        let root = try TemporarySystemRoot()
        try root.install(framework: "Fat", in: "/System/Library/Frameworks", architectures: architectures)
        let images = try ExtractedSystemRoot(path: root.path, versionLabel: "10.14").openImages()
        let machOFile = try #require(try images.machOFile(named: "Fat", installedIn: .macOS))
        #expect(machOFile.header.cpuType == .x86_64)
    }

    @Test("An image with Swift 3.0 to 4.2 metadata is handed out rewritten", arguments: [
        ("__TEXT,__swift4_types", 6),
        ("__TEXT,__swift2_types", 5),
        ("__TEXT,__swift2_types", 4),
    ] as [(String, UInt8)])
    func oldSwiftMetadata(sectionName: String, compilerABIVersion: UInt8) throws {
        let root = try LegacySystemRoot()
        try root.install(LegacyMetadataFixture(name: "Rewritten", sectionName: sectionName, compilerABIVersion: compilerABIVersion), at: "/System/Library/PrivateFrameworks/Rewritten.framework/Rewritten")
        let images = try ExtractedSystemRoot(path: root.path, versionLabel: "10.14").openImages()
        let image = try #require(try images.machOFile(named: "Rewritten", installedIn: .macOS))
        #expect(image.sections64.contains { $0.sectionName == "__swift5_types" })
        #expect(image.url == nil)
    }

    /// Its Objective-C side can be read all the same.
    @Test("An image whose Swift metadata cannot be rewritten is handed out as it is")
    func unsupportedSwiftMetadata() throws {
        let root = try LegacySystemRoot()
        let url = try root.install(LegacyMetadataFixture(name: "Older", sectionName: "__TEXT,__swift2_types", compilerABIVersion: 3), at: "/System/Library/PrivateFrameworks/Older.framework/Older")
        let images = try ExtractedSystemRoot(path: root.path, versionLabel: "10.14").openImages()
        let image = try #require(try images.machOFile(named: "Older", installedIn: .macOS))
        #expect(image.sections64.contains { $0.sectionName == "__swift2_types" })
        #expect(image.url == url)
    }

    @Test("A system that is not there cannot be opened")
    func missingSystemCannotBeOpened() {
        let source = ExtractedSystemRoot(path: "/nonexistent/DyldCacheRoot", versionLabel: "10.14")
        #expect(throws: ExtractedSystemRootError.noDirectory(path: "/nonexistent/DyldCacheRoot")) {
            try source.openImages()
        }
    }

    @Test("An archived system is named by its version")
    func archivedSystemIsNamedByItsVersion() {
        let source = ExtractedSystemRoot.macOS("10.15.7")
        #expect(source.path == "/Volumes/DyldSharedCaches/macOS/10.15.7/DyldCacheRoot")
        #expect(source.versionLabel == "10.15.7")
    }

    // MARK: - Dyld shared caches

    /// SwiftUI is in the cache twice, the system's and Mac Catalyst's.
    @Test("A cache holding a framework twice answers with the one in the location asked for")
    func cacheAnswersWithTheImageInTheLocation() throws {
        let cache = try #require(FullDyldCache.cachedHost, "this system has no dyld shared cache")
        let systemImage = try #require(try cache.machOFile(named: "SwiftUI", installedIn: .macOS))
        #expect(systemImage.imagePath == "/System/Library/Frameworks/SwiftUI.framework/Versions/A/SwiftUI")
        let catalystImage = try #require(try cache.machOFile(named: "SwiftUI", installedIn: .macCatalyst))
        #expect(catalystImage.imagePath == "/System/iOSSupport/System/Library/Frameworks/SwiftUI.framework/Versions/A/SwiftUI")
        let privateImage = try #require(try cache.machOFile(named: .UIKitCore, installedIn: .macCatalyst))
        #expect(privateImage.imagePath == "/System/iOSSupport/System/Library/PrivateFrameworks/UIKitCore.framework/Versions/A/UIKitCore")
    }
}

/// A directory laid out like the root of an extracted system, removed when
/// the test lets go of it.
private final class TemporarySystemRoot {
    let path: String

    init() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SystemImagesTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        path = directory.path
    }

    deinit {
        try? FileManager.default.removeItem(atPath: path)
    }

    func install(framework name: String, in directoryPath: String, architectures: [String]) throws {
        let library = try FixtureCompiler.shared.dynamicLibrary(
            named: name,
            language: .c,
            source: "int answer(void) { return 42; }",
            arguments: architectures.flatMap { ["-arch", $0] }
        )
        let bundlePath = "\(path)\(directoryPath)/\(name).framework"
        try FileManager.default.createDirectory(atPath: bundlePath, withIntermediateDirectories: true)
        try FileManager.default.copyItem(atPath: library.path, toPath: "\(bundlePath)/\(name)")
    }
}
