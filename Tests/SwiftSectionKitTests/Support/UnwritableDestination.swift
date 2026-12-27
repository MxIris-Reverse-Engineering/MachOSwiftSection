#if os(macOS)

import Foundation

/// The ways a path given for a report cannot be written to.
enum UnwritableDestination: CaseIterable {
    case inMissingDirectory
    case inUnwritableDirectory
    /// A writable file, which is replaced rather than written to.
    case existingFileInUnwritableDirectory
    case directory

    /// Hands `body` a path of this kind, in a temporary directory that is gone
    /// afterwards.
    func withPath(_ body: (String) async throws -> Void) async throws {
        let directoryURL = try FixtureFiles.makeTemporaryDirectory()
        defer {
            // The contents of a directory without write permission stay.
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directoryURL.path)
            try? FileManager.default.removeItem(at: directoryURL)
        }
        switch self {
        case .inMissingDirectory:
            try await body(directoryURL.appendingPathComponent("missing/report.json").path)
        case .existingFileInUnwritableDirectory:
            let fileURL = directoryURL.appendingPathComponent("report.json")
            try "earlier report".write(to: fileURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: directoryURL.path)
            try await body(fileURL.path)
        case .inUnwritableDirectory:
            try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: directoryURL.path)
            try await body(directoryURL.appendingPathComponent("report.json").path)
        case .directory:
            try await body(directoryURL.path)
        }
    }

    /// The error of writing a report to `path`, which a request has to fail
    /// with whenever it finds out.
    static func writeError(at path: String) -> CocoaError? {
        do {
            try "report".write(to: URL(fileURLWithPath: path), atomically: true, encoding: .utf8)
            return nil
        } catch {
            return error as? CocoaError
        }
    }
}

#endif
