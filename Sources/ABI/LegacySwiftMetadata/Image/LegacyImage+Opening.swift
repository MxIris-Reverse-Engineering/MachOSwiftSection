import CryptoKit
import Foundation
import MachOBase
@_spi(Support) import MachOKit

extension LegacyImage {
    /// Opens the image as changed here as a file of its own, with a `LC_UUID`
    /// of its own. The last thing done to an image.
    ///
    /// The file is in memory only and has no `url`. It goes by the original's
    /// path, which an executable has nowhere else.
    func makeMachOFile() throws -> MachOFile {
        try writeLinkEditSize()
        try writeDerivedUUID()
        return try MachOFile(data: Data(contents), imagePath: machOFile.imagePath)
    }

    /// Gives the file a UUID that depends on the original's alone.
    ///
    /// Per-image caches know a file by its install path and UUID
    /// (`MachOTargetIdentifier`), so a copy keeping the original's would be
    /// served what was cached for the original. Without any UUID a file is
    /// known by its install path alone; such a file gets one, derived from its
    /// contents.
    private func writeDerivedUUID() throws {
        if let command = loadCommands.first(where: { $0.command == LoadCommand.uuid && $0.size >= Self.uuidCommandSize }) {
            let uuidFileOffset = command.fileOffset + 8
            let originalUUID = contents[uuidFileOffset ..< uuidFileOffset + 16]
            try setBytes(Self.derivedUUID { $0.update(data: Array(originalUUID)) }, atFileOffset: uuidFileOffset)
            return
        }

        let derivedUUID = withExtendedLifetime(machOFile) {
            let originalBytes = UnsafeRawBufferPointer(rebasing: machOFile.fileBytes[machOFile.headerStartOffset...].prefix(originalSize))
            return Self.derivedUUID { $0.update(bufferPointer: originalBytes) }
        }
        let loadCommandsSize: UInt32 = try integer(atFileOffset: 20)
        let commandCount: UInt32 = try integer(atFileOffset: 16)
        let loadCommandsEnd = Self.headerSize + Int(loadCommandsSize)
        guard loadCommandsEnd + Self.uuidCommandSize <= firstContentFileOffset,
              contents[loadCommandsEnd ..< loadCommandsEnd + Self.uuidCommandSize].allSatisfy({ $0 == 0 })
        else {
            throw LegacyImageError(problem: .noRoomForUUID, location: "LC_UUID", address: UInt64(loadCommandsEnd))
        }
        try setUInt32(LoadCommand.uuid, atFileOffset: loadCommandsEnd)
        try setUInt32(UInt32(Self.uuidCommandSize), atFileOffset: loadCommandsEnd + 4)
        try setBytes(derivedUUID, atFileOffset: loadCommandsEnd + 8)
        try setUInt32(commandCount + 1, atFileOffset: 16)
        try setUInt32(loadCommandsSize + UInt32(Self.uuidCommandSize), atFileOffset: 20)
    }

    private static let uuidCommandSize = 24

    /// Where the linker's room for more load commands ends: at the first
    /// contents of a section or of another segment.
    private var firstContentFileOffset: Int {
        let sectionOffsets = sections.map { Int($0.fileOffset) }
        let segmentOffsets = segments.filter { $0.fileSize > 0 }.map(\.fileOffset)
        return (sectionOffsets + segmentOffsets).filter { $0 > 0 }.min() ?? 0
    }

    /// A name-based UUID (version 5): the SHA-1 of a namespace and a name,
    /// which `addName` hashes.
    private static func derivedUUID(_ addName: (inout Insecure.SHA1) -> Void) -> [UInt8] {
        // The namespace of rewritten files, made up for this.
        let namespace = UUID(uuid: (0x5B, 0x0C, 0x6E, 0x1D, 0x3A, 0x47, 0x4F, 0x92, 0x8E, 0x61, 0x2D, 0xB7, 0x90, 0x14, 0xC3, 0xFA))
        var hashFunction = Insecure.SHA1()
        withUnsafeBytes(of: namespace.uuid) { hashFunction.update(bufferPointer: $0) }
        addName(&hashFunction)
        var uuid = Array(hashFunction.finalize().prefix(16))
        uuid[6] = uuid[6] & 0x0F | 0x50
        uuid[8] = uuid[8] & 0x3F | 0x80
        return uuid
    }
}
