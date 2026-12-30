import Foundation
@testable import LegacySwiftMetadata
import MachOBase
import MachOKit
import SwiftSectionFixtureSupport
import Testing

@Suite
struct LegacyImageTests {
    /// A type list of one relative reference, the record it leads to, and a
    /// variable that takes memory and no bytes of the file.
    private static func machOFile() throws -> MachOFile {
        try LegacyMetadataFixture(
            name: "LegacyImageLibrary",
            sections: [
                .init("__TEXT,__swift4_types", """
                .long _legacy_fixture_record - .
                .long 0
                """),
                .init("__TEXT,__swift4_record", """
                _legacy_fixture_record:
                .long 0x11223344
                .asciz "Widget"
                """),
            ],
            compilerABIVersion: 6,
            declarations: LegacyMetadataFixture.defaultDeclarations + "\nchar legacy_fixture_zero_filled[0x100000];\n"
        ).machOFile()
    }

    // MARK: - Reading

    @Test("A record is read by address, through the reference to it")
    func readsRecords() throws {
        let machOFile = try Self.machOFile()
        let image = try LegacyImage(machOFile)
        let recordAddress = try machOFile.symbolAddress("_legacy_fixture_record")
        let references = try Array(image.recordAddresses(inSection: "__swift4_types", stride: 4))
        try #require(references.count == 2)
        #expect(try image.relativeReference(at: references[0]) == LegacyImage.RelativeReference(target: recordAddress, flags: 0))
        #expect(try image.relativeReference(at: references[1]) == nil)
        #expect(try image.uint32(at: recordAddress) == 0x1122_3344)
        #expect(try image.uint16(at: recordAddress) == 0x3344)
        #expect(try image.byte(at: recordAddress + 3) == 0x11)
        #expect(try image.string(at: recordAddress + 4) == "Widget")
        #expect(try Array(image.recordAddresses(inSection: "__swift4_protos", stride: 4)).isEmpty)
    }

    /// The reads of a length only the file tells.
    enum VariableRead: CaseIterable {
        case bytes, records, string, mangledName
    }

    /// Records of a damaged file can share their bytes.
    @Test("Reads of lengths the file tells end in an error once they come to more than the file", arguments: VariableRead.allCases)
    func readsOfMoreThanTheFile(read: VariableRead) throws {
        let machOFile = try Self.machOFile()
        let image = try LegacyImage(machOFile)
        let recordAddress = try machOFile.symbolAddress("_legacy_fixture_record")
        let text = try #require(image.segments.first { $0.name == "__TEXT" })
        #expect(throws: LegacyImageError.self) {
            // Enough for reads of one byte.
            for _ in 0 ... 2 * image.originalSize {
                switch read {
                case .bytes: _ = try image.bytes(at: text.address, count: text.fileSize)
                case .records: _ = try image.recordAddresses(at: text.address, count: text.fileSize / 4, stride: 4)
                case .string: _ = try image.string(at: recordAddress + 4)
                case .mangledName: _ = try image.byte(at: recordAddress + 4)
                }
            }
        }
        // The lists in sections and what is of one size are still read.
        #expect(try Array(image.recordAddresses(inSection: "__swift4_types", stride: 4)).count == 2)
        #expect(try image.uint32(at: recordAddress) == 0x1122_3344)
        // And so is what a rewriter wrote itself.
        let appendedAddress = try image.append("Widget")
        #expect(try image.string(at: appendedAddress) == "Widget")
    }

    @Test("A read outside the file throws")
    func readsOutsideTheFileThrow() throws {
        let machOFile = try Self.machOFile()
        let image = try LegacyImage(machOFile)
        let linkEdit = try #require(image.segments.first { $0.name == "__LINKEDIT" })
        let end = linkEdit.address + UInt64(linkEdit.fileSize)
        // The variable starts in the last page `__DATA` has in the file, whose
        // padding can be read; its rest is in memory only.
        let zeroFilledVariable = try machOFile.symbolAddress("_legacy_fixture_zero_filled")
        let data = try #require(image.segments.first { $0.name == "__DATA" })
        let zeroFilledAddress = data.address + UInt64(data.fileSize)
        try #require((zeroFilledVariable ..< zeroFilledVariable + 0x100000).contains(zeroFilledAddress))
        let unreadableAddresses: [UInt64] = [end - 2, end, zeroFilledAddress, 1 << 63, UInt64.max - 1, UInt64.max]
        for address in unreadableAddresses {
            #expect(throws: LegacyImageError.self) { try image.uint32(at: address) }
            #expect(throws: LegacyImageError.self) { try image.setUInt32(0, at: address) }
            #expect(throws: LegacyImageError.self) { try image.bytes(at: address, count: .max) }
        }
        #expect(image.contains(zeroFilledAddress))
        #expect(!image.contains(UInt64.max))

        let recordAddress = try machOFile.symbolAddress("_legacy_fixture_record")
        #expect(throws: LegacyImageError.self) { try image.recordAddresses(at: recordAddress, count: .max, stride: 12) }
        #expect(throws: LegacyImageError.self) { try image.recordAddresses(at: recordAddress, count: -1, stride: 12) }
        #expect(throws: LegacyImageError.self) { try image.recordAddresses(at: recordAddress, count: 0x1000_0000, stride: 12) }

        // A reference leading out of the image, and the record it is in.
        try image.setInt32(.min, at: recordAddress)
        #expect(throws: LegacyImageError.self) { try image.relativeReference(at: recordAddress) }
        #expect(throws: SwiftMetadataUpgradeError.malformedRecord(section: "__swift4_types", address: recordAddress)) {
            try image.readingRecord(at: recordAddress, of: "__swift4_types") { try image.relativeTarget(at: recordAddress) }
        }
    }

    @Test("A pointer slot holds an address, a symbol of another library, or nothing")
    func readsPointerSlots() throws {
        let machOFile = try Self.machOFile()
        // What the frameworks of the time have, and what a slot is read by.
        try #require(machOFile.dyldChainedFixups == nil)
        let image = try LegacyImage(machOFile)
        let functionAddress = try machOFile.symbolAddress("_legacy_fixture_function")
        let recordAddress = try machOFile.symbolAddress("_legacy_fixture_record")
        let rebasedSlot = try machOFile.symbolAddress("_legacy_fixture_rebased_pointer")
        let boundSlot = try machOFile.symbolAddress("_legacy_fixture_bound_pointer")

        #expect(try image.pointerSlot(at: rebasedSlot) == .address(functionAddress))
        #expect(image.isRebased(at: rebasedSlot))
        #expect(image.boundSymbolName(at: rebasedSlot) == nil)
        #expect(try image.pointerSlot(at: boundSlot) == .symbol("_free"))
        #expect(image.boundSymbolName(at: boundSlot) == "_free")
        #expect(!image.isRebased(at: boundSlot))

        try image.setUInt64(recordAddress, at: rebasedSlot)
        #expect(try image.pointerSlot(at: rebasedSlot) == .address(recordAddress))
        try image.setUInt64(0, at: rebasedSlot)
        #expect(try image.pointerSlot(at: rebasedSlot) == .null)
        try image.setUInt64(.max, at: rebasedSlot)
        #expect(throws: LegacyImageError.self) { try image.pointerSlot(at: rebasedSlot) }
    }

    // MARK: - Writing

    @Test("A relative reference keeps its flags apart from its distance")
    func writesRelativeReferences() throws {
        let machOFile = try Self.machOFile()
        let image = try LegacyImage(machOFile)
        let slot = try machOFile.symbolAddress("_legacy_fixture_rebased_pointer")
        let field = try image.allocate(4)
        let indirectFlag = LegacyImage.RelativeReference.indirectFlag

        try image.setRelativeReference(at: field, to: slot, flags: indirectFlag)
        let reference = try #require(try image.relativeReference(at: field, flagMask: indirectFlag))
        #expect(reference.target == slot)
        #expect(reference.isIndirect)
        try image.setRelativeReference(at: field, to: nil)
        #expect(try image.relativeReference(at: field, flagMask: indirectFlag) == nil)

        // An odd distance cannot carry a flag in its low bit.
        #expect(throws: LegacyImageError.self) { try image.setRelativeReference(at: field, to: slot + 1, flags: indirectFlag) }
        #expect(throws: LegacyImageError.self) { try image.setRelativeReference(at: field, to: slot + 1, flagMask: indirectFlag) }
        #expect(throws: LegacyImageError.self) { try image.setRelativeReference(at: field, to: field + 1 << 32) }
    }

    @Test("Appended data is aligned, and read by its address once the file is open", arguments: [1, 4, 8, 16, 64])
    func appendedDataIsAligned(alignment: Int) throws {
        let machOFile = try Self.machOFile()
        let image = try LegacyImage(machOFile)
        let recordAddress = try machOFile.symbolAddress("_legacy_fixture_record")
        let oddAddress = try image.append([0xFF], alignment: 1)
        let address = try image.append([1, 2, 3, 4, 5], alignment: alignment)
        let nameAddress = try image.append("Gadget")
        #expect(address % UInt64(alignment) == 0)
        #expect(address > oddAddress)
        #expect(image.isAppended(oddAddress))
        #expect(!image.isAppended(recordAddress))
        #expect(try image.bytes(at: address, count: 5) == [1, 2, 3, 4, 5])

        let reopenedFile = try image.makeMachOFile()
        let appendedOffset = try #require(reopenedFile.fileOffset(of: address))
        let appendedBytes: [UInt8] = try reopenedFile.readElements(offset: Int(appendedOffset), numberOfElements: 5)
        #expect(appendedBytes == [1, 2, 3, 4, 5])
        #expect(try reopenedFile.readString(offset: reopenedFile.resolveOffset(at: nameAddress)) == "Gadget")
    }

    /// `__LINKEDIT` lies in the file at the offsets that are the addresses of
    /// `__DATA`'s zero-filled part, and a reader takes such an offset for the
    /// variable there: a relative reference in a record at one would be counted
    /// from the wrong address.
    @Test("The offset of appended data is no zero-filled variable's address")
    func appendedOffsetsAreNotZeroFilledAddresses() throws {
        let image = try LegacyImage(Self.machOFile())
        let data = try #require(image.segments.first { $0.name == "__DATA" })
        let zeroFilledAddresses = data.address + UInt64(data.fileSize) ..< data.address + data.size
        try #require(zeroFilledAddresses.contains(UInt64(image.originalSize)), "the file ends clear of them, so this shows nothing")

        let address = try image.append([1, 2, 3, 4])
        let reopenedFile = try image.makeMachOFile()
        #expect(reopenedFile.address(forOffset: reopenedFile.resolveOffset(at: address)) == address)
    }

    @Test("A growing __LINKEDIT keeps the symbol table and the exports readable")
    func grownLinkEditIsReadable() throws {
        let machOFile = try Self.machOFile()
        let image = try LegacyImage(machOFile)
        _ = try image.allocate(0x3000)
        let reopenedFile = try image.makeMachOFile()
        #expect(!machOFile.exportedSymbols.isEmpty)
        #expect(reopenedFile.symbols.map(\.name) == machOFile.symbols.map(\.name))
        #expect(reopenedFile.symbols.map(\.rawValue) == machOFile.symbols.map(\.rawValue))
        #expect(reopenedFile.exportedSymbols.map(\.name) == machOFile.exportedSymbols.map(\.name))
        #expect(reopenedFile.exportedSymbols.map(\.offset) == machOFile.exportedSymbols.map(\.offset))

        let linkEdit = try #require(reopenedFile.segments64.first { $0.segmentName == "__LINKEDIT" })
        #expect(linkEdit.unsignedFileSize == UInt64(image.contents.count) - linkEdit.unsignedFileOffset)
        #expect(linkEdit.unsignedVirtualMemorySize >= linkEdit.unsignedFileSize)
        #expect(linkEdit.unsignedVirtualMemorySize % 0x1000 == 0)
    }

    @Test("More than any metadata comes to cannot be appended")
    func appendedSizeIsLimited() throws {
        let image = try LegacyImage(Self.machOFile())
        #expect(throws: LegacyImageError.self) { try image.allocate(LegacyImage.largestAppendedSize + 1) }
        #expect(throws: LegacyImageError.self) { try image.allocate(-1) }
    }

    // MARK: - Sections

    /// What a rewrite can name depends on the images it was given, so one file
    /// can have several copies. Caches know a file by its path and UUID.
    @Test("Copies of one file share a UUID only when they are the same")
    func identityFollowsContents() throws {
        let machOFile = try Self.machOFile()
        func copy(appending bytes: [UInt8]) throws -> MachOFile {
            let image = try LegacyImage(machOFile)
            _ = try image.append(bytes)
            return try image.makeMachOFile()
        }
        let firstCopy = try copy(appending: [1])
        #expect(try firstCopy.identifier == copy(appending: [1]).identifier)
        #expect(try firstCopy.identifier != copy(appending: [2]).identifier)
        #expect(firstCopy.identifier != machOFile.identifier)
    }

    @Test("A renamed and moved section is there once the file is open")
    func changedSectionsAreVisible() throws {
        let image = try LegacyImage(Self.machOFile())
        let listAddress = try image.append([7, 0, 0, 0, 8, 0, 0, 0])
        try image.moveSection("__swift4_types", to: listAddress, size: 8)
        try image.renameSection("__swift4_types", to: "__swift5_types")
        // Sixteen characters fill the name field to the end.
        try image.renameSection("__swift4_record", to: "__swift5_fieldmd")
        #expect(try Array(image.recordAddresses(inSection: "__swift5_types", stride: 4)) == [listAddress, listAddress + 4])

        let reopenedFile = try image.makeMachOFile()
        let section = try #require(reopenedFile.sections64.first { $0.sectionName == "__swift5_types" })
        #expect(section.unsignedAddress == listAddress)
        #expect(section.size == 8)
        #expect(section.align == 2)
        let list: [UInt32] = try reopenedFile.readElements(offset: section.offset, numberOfElements: 2)
        #expect(list == [7, 8])
        #expect(reopenedFile.sections64.contains { $0.sectionName == "__swift5_fieldmd" })
        #expect(!reopenedFile.sections64.contains { $0.sectionName.hasPrefix("__swift4_") })
        #expect(try reopenedFile.swiftMetadataLayoutVersion == .v5_0)
    }

    @Test("A section that is not there, or a name that does not fit, throws")
    func impossibleSectionChangesThrow() throws {
        let image = try LegacyImage(Self.machOFile())
        #expect(throws: LegacyImageError.self) { try image.renameSection("__swift4_missing", to: "__swift5_types") }
        #expect(throws: LegacyImageError.self) { try image.renameSection("__swift4_types", to: "__swift5_seventeen") }
        #expect(throws: LegacyImageError.self) { try image.moveSection("__swift4_types", to: .max, size: 4) }
    }

    // MARK: - Identity

    @Test("Without a UUID and without room for one, the copy is refused")
    func noRoomForUUID() throws {
        var library = LegacyMetadataFixture(name: "LibraryWithoutUUID", sectionName: "__TEXT,__swift4_types", compilerABIVersion: 6)
        library.linkerArguments = ["-Wl,-no_uuid", "-Wl,-headerpad,0x200"]
        let image = try LegacyImage(library.machOFile())
        let loadCommandsEnd = try #require(image.loadCommands.last.map { $0.fileOffset + $0.size })
        try image.setBytes([1], atFileOffset: loadCommandsEnd)
        let expectedError = LegacyImageError(problem: .noRoomForUUID, location: "LC_UUID", address: UInt64(loadCommandsEnd))
        #expect(throws: expectedError) { try image.makeMachOFile() }
    }

    /// A header and its load commands, and nothing behind them. The one section
    /// claims to be further on.
    @Test("A file that ends with its load commands has no room for a UUID")
    func noRoomForUUIDInTheFile() throws {
        func bytes(_ values: [UInt32]) -> Data { values.reduce(into: Data()) { data, value in withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } } }
        func bytes(_ values: [UInt64]) -> Data { values.reduce(into: Data()) { data, value in withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } } }
        func name(_ name: String) -> Data { Data(name.utf8) + Data(count: 16 - name.utf8.count) }
        let loadCommandsSize: UInt32 = 152 + 72
        let fileSize = 32 + Int(loadCommandsSize)
        var contents = bytes([0xFEED_FACF, 0x0100_0007, 3, 6, 2, loadCommandsSize, 0, 0] as [UInt32])
        contents += bytes([LegacyImage.LoadCommand.segment64, 152] as [UInt32]) + name("__TEXT")
        contents += bytes([0, 0x1000, 0, UInt64(fileSize)] as [UInt64]) + bytes([5, 5, 1, 0] as [UInt32])
        contents += name("__swift4_types") + name("__TEXT") + bytes([0x800, 0] as [UInt64]) + bytes([0x1000, 0, 0, 0, 0, 0, 0, 0] as [UInt32])
        contents += bytes([LegacyImage.LoadCommand.segment64, 72] as [UInt32]) + name("__LINKEDIT")
        contents += bytes([0x1000, 0x1000, UInt64(fileSize), 0] as [UInt64]) + bytes([1, 1, 0, 0] as [UInt32])
        try #require(contents.count == fileSize)
        let image = try LegacyImage(MachOFile(data: contents, imagePath: "/usr/lib/libTruncated.dylib"))
        let expectedError = LegacyImageError(problem: .noRoomForUUID, location: "LC_UUID", address: UInt64(fileSize))
        #expect(throws: expectedError) { try image.makeMachOFile() }
    }
}
