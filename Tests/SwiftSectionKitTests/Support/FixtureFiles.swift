import Foundation
import MachO
import SwiftSectionFixtureSupport

/// Paths the request tests hand to `MachOSource` / `SnapshotSource`, which take
/// paths rather than loaded images.
enum FixtureFiles {
    private static let packageRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent() // Support
        .deletingLastPathComponent() // SwiftSectionKitTests
        .deletingLastPathComponent() // Tests
        .deletingLastPathComponent() // package root

    /// The SwiftFixture fixture framework binary (thin arm64), built at
    /// test time; see FixtureTestingAndContinuousIntegration.md.
    static let swiftFixture = MachOFileName.SwiftFixture.path

    /// A fresh directory for one test's files.
    static func makeTemporaryDirectory() throws -> URL {
        let directoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("SwiftSectionKitTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        return directoryURL
    }

    /// A fat file whose one slice is the thin arm64 binary at `thinPath`.
    ///
    /// Built by hand rather than taken from the host: whether a system binary
    /// is fat, and with which slices, changes between OS releases.
    static func makeSingleSliceFatFile(wrapping thinPath: String, in directoryURL: URL) throws -> String {
        let thinData = try Data(contentsOf: URL(fileURLWithPath: thinPath))
        let sliceAlignmentPower: UInt32 = 14
        let sliceOffset: UInt32 = 1 << sliceAlignmentPower
        var fatData = Data()
        func appendBigEndian(_ value: UInt32) {
            withUnsafeBytes(of: value.bigEndian) { fatData.append(contentsOf: $0) }
        }
        appendBigEndian(0xCAFE_BABE) // FAT_MAGIC
        appendBigEndian(1) // nfat_arch
        appendBigEndian(0x0100_000C) // CPU_TYPE_ARM64
        appendBigEndian(0) // CPU_SUBTYPE_ARM64_ALL
        appendBigEndian(sliceOffset)
        appendBigEndian(UInt32(thinData.count))
        appendBigEndian(sliceAlignmentPower)
        fatData.append(Data(count: Int(sliceOffset) - fatData.count))
        fatData.append(thinData)
        let fatURL = directoryURL.appendingPathComponent("SingleSliceFat")
        try fatData.write(to: fatURL)
        return fatURL.path
    }

    /// A copy of the thin binary at `thinPath` whose `LC_BUILD_VERSION` names
    /// `buildPlatform`, a `PLATFORM_*` value of `<mach-o/loader.h>`.
    ///
    /// Nothing else changes, the UUID included, so every per-image cache
    /// takes the copy for the original: hand it only to code that stops
    /// before indexing.
    static func makeCopy(of thinPath: String, buildPlatform: Int32, in directoryURL: URL) throws -> String {
        try makeCopy(of: thinPath, named: "SwiftFixture-platform-\(buildPlatform)", in: directoryURL) { bytes, commandOffset in
            let platformOffset = commandOffset + MemoryLayout<build_version_command>.offset(of: \.platform)!
            replaceNumber(at: platformOffset, in: &bytes, with: UInt32(buildPlatform))
        }
    }

    /// A copy of the thin binary at `thinPath` with an `LC_VERSION_MIN_*`
    /// command, the one of number `minimumVersionCommand`, where the
    /// `LC_BUILD_VERSION` was: what a linker wrote before macOS 10.14.
    ///
    /// The command keeps the size it had, which is more than it needs, so
    /// nothing after it moves. As for ``makeCopy(of:buildPlatform:in:)``, only
    /// for code that stops before indexing.
    static func makeCopy(of thinPath: String, minimumVersionCommand: Int32, in directoryURL: URL) throws -> String {
        try makeCopy(of: thinPath, named: "SwiftFixture-minimum-version-\(minimumVersionCommand)", in: directoryURL) { bytes, commandOffset in
            replaceNumber(at: commandOffset, in: &bytes, with: UInt32(minimumVersionCommand))
            // 10.13, of both the system and the SDK.
            replaceNumber(at: commandOffset + MemoryLayout<version_min_command>.offset(of: \.version)!, in: &bytes, with: 0x000A_0D00)
            replaceNumber(at: commandOffset + MemoryLayout<version_min_command>.offset(of: \.sdk)!, in: &bytes, with: 0x000A_0D00)
        }
    }

    private static func replaceNumber(at offset: Int, in bytes: inout Data, with number: UInt32) {
        withUnsafeBytes(of: number.littleEndian) { numberBytes in
            bytes.replaceSubrange(offset ..< offset + numberBytes.count, with: numberBytes)
        }
    }

    /// A copy of the thin binary at `thinPath` in which `change` has rewritten
    /// the `LC_BUILD_VERSION` at the offset it is handed.
    private static func makeCopy(
        of thinPath: String,
        named copyName: String,
        in directoryURL: URL,
        changingBuildVersion change: (_ bytes: inout Data, _ commandOffset: Int) -> Void
    ) throws -> String {
        var bytes = try Data(contentsOf: URL(fileURLWithPath: thinPath))
        let header = bytes.withUnsafeBytes { $0.loadUnaligned(as: mach_header_64.self) }
        var commandOffset = MemoryLayout<mach_header_64>.size
        for _ in 0 ..< header.ncmds {
            let command = bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: commandOffset, as: load_command.self) }
            if command.cmd == UInt32(LC_BUILD_VERSION) {
                change(&bytes, commandOffset)
                let copyURL = directoryURL.appendingPathComponent(copyName)
                try bytes.write(to: copyURL)
                return copyURL.path
            }
            commandOffset += Int(command.cmdsize)
        }
        throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: thinPath])
    }
}
