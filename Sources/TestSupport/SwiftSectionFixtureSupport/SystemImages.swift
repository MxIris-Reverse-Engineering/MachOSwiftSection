import Foundation
import LegacySwiftMetadata
import MachOKit
import MachOKitExtensions
import MachOFixtureSupport

/// Which of a system's framework directories an image is looked for in.
///
/// Mac Catalyst has frameworks of its own under `/System/iOSSupport`, several
/// of them named like the system's — SwiftUI is both — so a name alone does
/// not say which one is meant.
package struct ImageInstallLocation: Hashable, Sendable {
    /// What an install path in this location starts with; empty for the
    /// system's own frameworks.
    package let rootPath: String

    package static let macOS = ImageInstallLocation(rootPath: "")
    package static let macCatalyst = ImageInstallLocation(rootPath: "/System/iOSSupport")

    /// The bundles a framework of this name can be, public before private.
    package func frameworkBundlePaths(named imageName: MachOImageName) -> [String] {
        ["Frameworks", "PrivateFrameworks"].map { directoryName in
            "\(rootPath)/System/Library/\(directoryName)/\(imageName.name).framework"
        }
    }
}

/// One system's images, opened for reading.
package protocol SystemImages {
    /// The image of this name, or `nil` when the system has none there.
    func machOFile(named imageName: MachOImageName, installedIn location: ImageInstallLocation) throws -> MachOFile?
}

/// Where the images of one version on a version axis come from: an archived
/// dyld shared cache, or the frameworks of an older system as files.
package protocol SystemImagesSource: Sendable {
    /// What a version axis calls this system.
    var versionLabel: String { get }

    /// Opens the system. Throws when there is none at this place.
    func openImages() throws -> any SystemImages
}

// MARK: - A dyld shared cache

extension DyldSharedCachePath: SystemImagesSource {
    package func openImages() throws -> any SystemImages {
        try FullDyldCache(path: self)
    }
}

extension FullDyldCache: SystemImages {
    package func machOFile(named imageName: MachOImageName, installedIn location: ImageInstallLocation) throws -> MachOFile? {
        // The lookup by name ranks the system's own image first and finds
        // libraries too, which have no framework path.
        guard location != .macOS else { return machOFile(named: imageName) }
        return location.frameworkBundlePaths(named: imageName).lazy
            .compactMap { bundlePath in self.machOFile(by: .path("\(bundlePath)/Versions/A/\(imageName.name)")) }
            .first
    }
}

// MARK: - Frameworks as files

/// The frameworks of a system from before macOS 11, extracted from its
/// installer under one directory at their install paths.
///
/// Until macOS 11 the frameworks were files on disk besides their copies in
/// the cache, and these files are what the archive keeps of those systems.
///
/// An image with metadata of Swift 4.2, as macOS 10.14 to 10.14.3 have, is
/// handed out as the rewritten copy the Swift commands read. One of Swift 3.0
/// to 4.0 is handed out as it is, without anything a reader of the current
/// layout finds, until its records are rewritten as well.
package struct ExtractedSystemRoot: SystemImagesSource, SystemImages {
    /// The directory standing for `/`.
    package let path: String
    package let versionLabel: String

    package init(path: String, versionLabel: String) {
        self.path = path
        self.versionLabel = versionLabel
    }

    /// The archived files of macOS `version`, labeled `version`:
    /// `/Volumes/DyldSharedCaches/macOS/<version>/DyldCacheRoot`.
    package static func macOS(_ version: String) -> ExtractedSystemRoot {
        ExtractedSystemRoot(path: "\(DyldSharedCachePath.archiveRootPath)/macOS/\(version)/DyldCacheRoot", versionLabel: version)
    }

    package func openImages() throws -> any SystemImages {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw ExtractedSystemRootError.noDirectory(path: path)
        }
        return self
    }

    package func machOFile(named imageName: MachOImageName, installedIn location: ImageInstallLocation) throws -> MachOFile? {
        // Through the bundle's own link rather than `Versions/A`: AppKit's
        // only version is C.
        let imagePath = location.frameworkBundlePaths(named: imageName).lazy
            .map { bundlePath in "\(path)\(bundlePath)/\(imageName.name)" }
            .first { FileManager.default.fileExists(atPath: $0) }
        guard let imagePath else { return nil }

        // Not `HostSlice`: these systems ran on Intel only, so a fat file has
        // an i386 slice beside the x86_64 one and none for an arm64 process.
        let openedFile: MachOFile
        switch try File.loadFromFile(url: URL(fileURLWithPath: imagePath)) {
        case .machO(let machOFile):
            openedFile = machOFile
        case .fat(let fatFile):
            guard let machOFile = try fatFile.machOFiles().first(where: { $0.header.cpuType == .x86_64 }) else {
                throw ExtractedSystemRootError.noIntelSlice(path: imagePath)
            }
            openedFile = machOFile
        }
        guard (try? openedFile.swiftMetadataLayoutVersion) == .v4_2 else { return openedFile }
        return try openedFile.upgradingSwiftMetadata()
    }
}

package enum ExtractedSystemRootError: Error, Equatable, CustomStringConvertible {
    case noDirectory(path: String)
    case noIntelSlice(path: String)

    package var description: String {
        switch self {
        case .noDirectory(let path):
            "no extracted system at \(path)"
        case .noIntelSlice(let path):
            "\(path) has no x86_64 slice"
        }
    }
}
