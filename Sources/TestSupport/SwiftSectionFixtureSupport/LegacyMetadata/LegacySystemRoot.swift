#if os(macOS)

import Foundation
import MachOFixtureSupport

/// A directory laid out like the root of a system of the time, with fixtures
/// at the paths they are installed at. It stays until the process exits, as
/// the fixtures themselves do: a test may read a path of it at any time.
///
/// Install a library before the ones that link it: a library is linked against
/// where the compiler wrote it, and here gets the path its dependency has in
/// this system instead.
package final class LegacySystemRoot {
    package let path: String

    private var installNamesByOriginalName: [String: String] = [:]

    package init() throws {
        let directory = FixtureCompiler.shared.productsDirectory.appendingPathComponent("LegacySystemRoot-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        path = directory.path
    }

    /// Puts the library at `installPath` and returns where that is on disk.
    ///
    /// `installName` is what the library calls itself and what others load it
    /// by, when that is not where it is.
    @discardableResult
    package func install(_ fixture: LegacyMetadataFixture, at installPath: String, installName: String? = nil) throws -> URL {
        var fixture = fixture
        // Room for the longer names.
        fixture.linkerArguments.append("-Wl,-headerpad,0x1000")
        let fileURL = URL(fileURLWithPath: path + installPath)
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: fixture.libraryURL(), to: fileURL)

        let installName = installName ?? installPath
        // As `FixtureCompiler` names it.
        installNamesByOriginalName["@rpath/lib\(fixture.name).dylib"] = installName
        let changes = installNamesByOriginalName
            .sorted { $0.key < $1.key }
            .flatMap { ["-change", $0.key, $0.value] }
        try Self.runInstallNameTool(["-id", installName] + changes + [fileURL.path])
        return fileURL
    }

    private static func runInstallNameTool(_ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = ["install_name_tool"] + arguments
        let standardErrorPipe = Pipe()
        process.standardError = standardErrorPipe
        try process.run()
        // Drained before waiting, or a long diagnostic leaves both sides
        // waiting for each other.
        let diagnostics = standardErrorPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw LegacyMetadataFixture.Failure(description: "install_name_tool: \(String(decoding: diagnostics, as: UTF8.self))")
        }
    }
}

#endif
