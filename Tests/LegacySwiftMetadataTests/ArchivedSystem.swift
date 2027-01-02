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
    static let isArchiveAvailable = ["10.12.6", "10.13.6", "10.14.3", "10.14.4", "10.15.7"].allSatisfy { version in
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
        return try Self.machOFile(at: path)
    }

    /// The x86_64 slice of the file.
    static func machOFile(at path: String) throws -> MachOFile {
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

extension ArchivedSystem {
    /// Every Mach-O file of the system with an x86_64 slice that has a section
    /// called `sectionName`, by its install path.
    func machOFiles(withSection sectionName: String) throws -> [(installPath: String, machOFile: MachOFile)] {
        var machOFiles: [(installPath: String, machOFile: MachOFile)] = []
        try forEachMachOFile { installPath, machOFile in
            guard machOFile.sections.contains(where: { $0.sectionName == sectionName }) else { return }
            machOFiles.append((installPath, machOFile))
        }
        return machOFiles.sorted { $0.installPath < $1.installPath }
    }

    /// Calls `body` with every Mach-O file of the system that has an x86_64
    /// slice, in no particular order. There are thousands, each open only as
    /// long as `body` keeps it.
    func forEachMachOFile(_ body: (_ installPath: String, _ machOFile: MachOFile) throws -> Void) throws {
        let rootURL = URL(fileURLWithPath: rootPath, isDirectory: true)
        let enumerator = try #require(FileManager.default.enumerator(at: rootURL, includingPropertiesForKeys: [.isRegularFileKey]))
        // Links are not followed, so each file comes up once.
        while let url = enumerator.nextObject() as? URL {
            guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true,
                  let file = try? File.loadFromFile(url: url)
            else { continue }
            let slices: [MachOFile] = switch file {
            case .machO(let machOFile): [machOFile]
            case .fat(let fatFile): (try? fatFile.machOFiles()) ?? []
            }
            guard let machOFile = slices.first(where: { $0.header.cpuType == .x86_64 }) else { continue }
            try body(String(url.path.dropFirst(rootPath.count)), machOFile)
        }
    }
}
