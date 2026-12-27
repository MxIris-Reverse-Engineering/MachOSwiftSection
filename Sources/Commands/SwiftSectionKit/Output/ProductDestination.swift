import Foundation

/// Where a request's product goes.
public enum ProductDestination: Sendable, Hashable {
    /// To the request's ``SwiftSectionOutput``, one piece at a time.
    case output
    /// Into the file at `path`, written once the product is complete. The
    /// output then receives diagnostics only.
    ///
    /// A path rather than a `URL` because the diagnostics that announce the
    /// write repeat it exactly as the caller spelled it; a `URL` normalizes a
    /// trailing slash away and expands a tilde.
    case file(path: String)
}

extension ProductDestination {
    /// Writes `text` to the file, or hands it to `output` as one piece.
    ///
    /// The two differ by a trailing newline — the output's pieces are printed
    /// with one, the file gets `text` as is — which is how every command has
    /// written its reports, kept byte for byte.
    func deliver(
        _ text: String,
        to output: some SwiftSectionOutput,
        announcingFileWith fileWrittenMessage: ((String) -> String)? = nil
    ) throws {
        switch self {
        case .output:
            output.write(.text(text))
        case .file(let path):
            try text.write(to: URL(fileURLWithPath: path), atomically: true, encoding: .utf8)
            if let fileWrittenMessage {
                output.reportProgress(fileWrittenMessage(path))
            }
        }
    }
}

extension ProductDestination {
    /// Throws what ``deliver(_:to:announcingFileWith:)`` would fail with, for a
    /// request to find out before minutes of work rather than after them.
    ///
    /// Nothing is written when the path can be: a request that then fails has
    /// neither emptied a file nor left one.
    func checkCanBeWritten() throws {
        guard case .file(let path) = self else { return }
        let url = URL(fileURLWithPath: path)
        var isDirectory: ObjCBool = false
        _ = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
        // Written atomically, a file is replaced by a new one, so its directory
        // has to take that; whether the file itself is writable does not
        // matter.
        let directoryTakesFiles = access(url.deletingLastPathComponent().path, W_OK | X_OK) == 0
        guard isDirectory.boolValue || !directoryTakesFiles else { return }
        // It fails, and with the very error the report would.
        try "".write(to: url, atomically: true, encoding: .utf8)
    }
}
