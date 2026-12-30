import Foundation
import MachOBase
import MachOKit
import SwiftSectionFixtureSupport
import Testing

/// One of the archived macOS versions whose frameworks are files of their own.
/// Only one Mac has the archive; a suite reading it is enabled by
/// ``isArchiveAvailable``.
///
/// A type apart from the suites: a `@Suite` whose condition names the suite
/// itself does not compile.
struct ArchivedSystem {
    static let isArchiveAvailable = ["10.12.6", "10.13.6", "10.14.3", "10.14.4", "10.15.7"].contains { version in
        FileManager.default.fileExists(atPath: ArchivedSystem(version: version).rootPath)
    }

    let version: String

    var rootPath: String {
        ExtractedSystemRoot.macOS(version).path
    }

    /// The x86_64 slice of the first of `installPaths` that exists.
    func machOFile(installedAt installPaths: String...) throws -> MachOFile {
        let paths = installPaths.map { rootPath + $0 }
        let path = try #require(
            paths.first { FileManager.default.fileExists(atPath: $0) },
            "macOS \(version) has none of \(paths.joined(separator: ", "))"
        )
        let slices: [MachOFile] = switch try File.loadFromFile(url: URL(fileURLWithPath: path)) {
        case .machO(let machOFile): [machOFile]
        case .fat(let fatFile): try fatFile.machOFiles()
        }
        return try #require(slices.first { $0.header.cpuType == .x86_64 }, "\(path) has no x86_64 slice")
    }

    /// In a private framework until 10.14.4 made it part of the system.
    func standardLibrary() throws -> MachOFile {
        try machOFile(installedAt: "/System/Library/PrivateFrameworks/Swift/libswiftCore.dylib", "/usr/lib/swift/libswiftCore.dylib")
    }
}
