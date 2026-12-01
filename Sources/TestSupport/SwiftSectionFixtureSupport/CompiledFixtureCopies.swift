import Foundation
import MachOKit

/// Copies of a library `FixtureCompiler` compiled, rewritten after linking,
/// each in a directory of its own so that the shared compiled library stays
/// as it was: what `FixtureCompiler` cannot express yet (the
/// shared-macho-testing-support proposal lists stripping after linking). A
/// rewritten copy is for reading as a file; one whose code changed would
/// need signing again before it loads.
///
/// Each copy gets an `LC_UUID` of its own. The library's per-image caches
/// key a file on its UUID (`SharedCacheKey`), and a copy keeping the
/// original's read whichever indexes the other had built first: a stripped
/// copy's type index served the unstripped library in a parallel run.
package enum CompiledFixtureCopies {
    package struct Failure: Error, CustomStringConvertible {
        package let description: String

        package init(description: String) {
            self.description = description
        }
    }

    /// A copy of `library` without its local symbols (`strip -x`) — among
    /// them the names of the mangled-name helpers and the `…MXX` symbols
    /// naming anonymous contexts, which an optimized OS binary does not keep.
    package static func strippedCopy(of library: URL) throws -> URL {
        let copy = try copy(of: library)
        try run("/usr/bin/xcrun", arguments: ["strip", "-x", copy.path])
        var bytes = try Data(contentsOf: copy)
        try replaceUUID(in: &bytes)
        try bytes.write(to: copy)
        return copy
    }

    /// A copy of `library` whose bytes `patch` rewrites, handed the copy as
    /// a file read before the rewrite: a malformed binary a compiler does
    /// not produce.
    package static func patchedCopy(of library: URL, patch: (inout Data, MachOFile) throws -> Void) throws -> URL {
        let copy = try copy(of: library)
        var bytes = try Data(contentsOf: copy)
        try patch(&bytes, try MachOFile(url: copy))
        try replaceUUID(in: &bytes)
        try bytes.write(to: copy)
        return copy
    }

    /// Writes a fresh UUID into the `LC_UUID` command of the thin 64-bit
    /// Mach-O `bytes`.
    private static func replaceUUID(in bytes: inout Data) throws {
        func loadUInt32(at offset: Int) -> UInt32 {
            bytes[offset ..< offset + 4].withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self)) }
        }
        let headerSize = 32
        let uuidCommand: UInt32 = 0x1B
        guard bytes.count >= headerSize, loadUInt32(at: 0) == 0xFEED_FACF else {
            throw Failure(description: "not a thin 64-bit Mach-O file")
        }
        let commandCount = Int(loadUInt32(at: 16))
        var commandOffset = headerSize
        for _ in 0 ..< commandCount {
            guard commandOffset + 8 <= bytes.count else { break }
            let commandSize = Int(loadUInt32(at: commandOffset + 4))
            if loadUInt32(at: commandOffset) == uuidCommand, commandSize >= 24 {
                withUnsafeBytes(of: UUID().uuid) { uuidBytes in
                    bytes.replaceSubrange(commandOffset + 8 ..< commandOffset + 24, with: uuidBytes)
                }
                return
            }
            guard commandSize > 0 else { break }
            commandOffset += commandSize
        }
        throw Failure(description: "no LC_UUID load command")
    }

    /// Writes `value` little-endian over the four bytes at `fileOffset`.
    package static func write(_ value: Int32, at fileOffset: Int, in bytes: inout Data) {
        withUnsafeBytes(of: value.littleEndian) { valueBytes in
            bytes.replaceSubrange(fileOffset ..< fileOffset + 4, with: valueBytes)
        }
    }

    /// Writes `value` little-endian over the four bytes at `fileOffset`.
    package static func write(_ value: UInt32, at fileOffset: Int, in bytes: inout Data) {
        withUnsafeBytes(of: value.littleEndian) { valueBytes in
            bytes.replaceSubrange(fileOffset ..< fileOffset + 4, with: valueBytes)
        }
    }

    private static func copy(of library: URL) throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("CompiledFixtureCopies-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let copy = directory.appendingPathComponent(library.lastPathComponent)
        try FileManager.default.copyItem(at: library, to: copy)
        return copy
    }

    private static func run(_ executablePath: String, arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let printed = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw Failure(description: "\(([executablePath] + arguments).joined(separator: " ")) exited with \(process.terminationStatus): \(String(decoding: printed, as: UTF8.self))")
        }
    }
}
