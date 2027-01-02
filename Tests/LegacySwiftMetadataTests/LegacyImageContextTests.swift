@testable import LegacySwiftMetadata
import MachOBase
import MachOKit
import MachOSwiftSection
import SwiftSectionFixtureSupport
import Testing

@Suite
struct LegacyImageContextTests {
    /// A type list of a reference that is nothing but its flag, and a record of
    /// a number and a name.
    private static func machOFile() throws -> MachOFile {
        try LegacyMetadataFixture(
            name: "LegacyImageContextLibrary",
            sections: [
                .init("__TEXT,__swift4_types", """
                .long _legacy_fixture_record - .
                .long 1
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

    @Test("A record knows its address, where its fields are and where it ends")
    func readsRecords() throws {
        let machOFile = try Self.machOFile()
        let image = try LegacyImage(machOFile)
        let recordAddress = try machOFile.symbolAddress("_legacy_fixture_record")
        let record: ResilientWitnessesHeader = try image.record(at: recordAddress)
        #expect(record.numWitnesses == 0x1122_3344)
        #expect(record.address == recordAddress)
        #expect(record.address(of: \.numWitnesses) == recordAddress)
        #expect(record.end == recordAddress + 4)
        #expect(try image.context.readString(at: Int(record.end)) == "Widget")

        let listAddress = try #require(image.section(named: "__swift4_types")).address
        let records: [ResilientWitnessesHeader] = try image.context.readWrapperElements(at: Int(listAddress), numberOfElements: 2)
        #expect(records.map(\.address) == [listAddress, listAddress + 4])
        #expect(records.last?.numWitnesses == 1)
    }

    enum VariableRead: CaseIterable {
        case elements, records, string
    }

    @Test("Reads of lengths the file tells count towards the image's limit", arguments: VariableRead.allCases)
    func variableReadsAreLimited(read: VariableRead) throws {
        let machOFile = try Self.machOFile()
        let image = try LegacyImage(machOFile)
        let context = image.context
        let recordAddress = try Int(machOFile.symbolAddress("_legacy_fixture_record"))
        let text = try #require(image.segments.first { $0.name == "__TEXT" })
        let error = #expect(throws: LegacyImageError.self) {
            // Enough for reads of one byte.
            for _ in 0 ... 2 * image.originalSize {
                switch read {
                case .elements: _ = try context.readElements(at: Int(text.address), numberOfElements: text.fileSize / 4) as [UInt32]
                case .records: _ = try context.readWrapperElements(at: Int(text.address), numberOfElements: text.fileSize / 4) as [ResilientWitnessesHeader]
                case .string: _ = try context.readString(at: recordAddress + 4)
                }
            }
        }
        #expect(error?.problem == .tooMuchRead)
        // A record by itself does not count.
        #expect(try context.readElement(at: recordAddress) as UInt32 == 0x1122_3344)
    }

    @Test("A read outside the file throws the image's error")
    func readsOutsideTheFileThrow() throws {
        let machOFile = try Self.machOFile()
        let image = try LegacyImage(machOFile)
        let context = image.context
        let data = try #require(image.segments.first { $0.name == "__DATA" })
        let linkEdit = try #require(image.segments.first { $0.name == "__LINKEDIT" })
        let zeroFilledAddress = Int(data.address) + data.fileSize
        let fileEnd = Int(linkEdit.address) + linkEdit.fileSize
        for address in [-1, -8, .min, .max, 1 << 62, zeroFilledAddress, fileEnd, fileEnd - 2] {
            #expect(throws: LegacyImageError.self) { try context.readElement(at: address) as UInt32 }
            #expect(throws: LegacyImageError.self) { try context.readElements(at: address, numberOfElements: 1) as [UInt32] }
            #expect(throws: LegacyImageError.self) { try context.readWrapperElement(at: address) as ResilientWitnessesHeader }
            #expect(throws: LegacyImageError.self) { try context.readWrapperElements(at: address, numberOfElements: 1) as [ResilientWitnessesHeader] }
        }
        for address in [-1, .min, .max, zeroFilledAddress, fileEnd] {
            #expect(throws: LegacyImageError.self) { try context.readString(at: address) }
        }
        let recordAddress = try Int(machOFile.symbolAddress("_legacy_fixture_record"))
        for count in [-1, Int.max] {
            #expect(throws: LegacyImageError.self) { try context.readElements(at: recordAddress, numberOfElements: count) as [UInt32] }
        }
        // The error names the record, whichever of its fields is missing.
        let error = #expect(throws: LegacyImageError.self) { try image.record(ResilientWitnessesHeader.self, at: UInt64(fileEnd - 2)) }
        #expect(error?.address == UInt64(fileEnd - 2))
    }

    @Test("A pointer slot is read as it is now, and a bound one has its symbol")
    func readsPointerSlots() throws {
        let machOFile = try Self.machOFile()
        let image = try LegacyImage(machOFile)
        let rebasedSlot = try machOFile.symbolAddress("_legacy_fixture_rebased_pointer")
        let boundSlot = try machOFile.symbolAddress("_legacy_fixture_bound_pointer")
        let functionAddress = try machOFile.symbolAddress("_legacy_fixture_function")
        let recordAddress = try machOFile.symbolAddress("_legacy_fixture_record")
        func target(ofSlotAt slot: UInt64) throws -> SymbolOrElementPointer<AnyResolvable> {
            try .resolve(at: Int(slot), in: image.context)
        }
        func address(inSlotAt slot: UInt64) throws -> UInt64? {
            if case .address(let address) = try target(ofSlotAt: slot) { address } else { nil }
        }

        guard case .symbol(let symbol) = try target(ofSlotAt: boundSlot) else {
            Issue.record("the bound slot has no symbol")
            return
        }
        #expect(symbol.name == "_free")
        #expect(try address(inSlotAt: rebasedSlot) == functionAddress)
        try image.setUInt64(recordAddress, at: rebasedSlot)
        #expect(try address(inSlotAt: rebasedSlot) == recordAddress)
    }

    @Test("A null pointer is no address of the image")
    func nullPointerHasNoAddress() throws {
        let image = try LegacyImage(Self.machOFile())
        // Where the library is linked, so that the read itself would succeed.
        try #require(image.segments.first { $0.name == "__TEXT" }?.address == 0)
        #expect(throws: LegacyImageError.self) { try image.context.addressFromVirtualAddress(0) }
        #expect(try image.context.addressFromVirtualAddress(0x10) == 0x10)
    }

    @Test("A reference leads to an address of the image, nowhere, or is an error")
    func followsReferences() throws {
        let machOFile = try Self.machOFile()
        let image = try LegacyImage(machOFile)
        let context = image.context
        let slot = try machOFile.symbolAddress("_legacy_fixture_rebased_pointer")
        let field = try image.allocate(4)
        let indirectFlag = LegacyImage.RelativeReference.indirectFlag

        // What was written is what is read.
        try image.setRelativeReference(at: field, to: slot, flags: indirectFlag)
        let pointer: RelativeIndirectableRawPointer = try context.readElement(at: Int(field))
        #expect(pointer.isIndirect)
        #expect(try context.targetAddress(of: pointer, at: field) == slot)

        #expect(try context.targetAddress(of: RelativeIndirectableRawPointer(relativeOffsetPlusIndirect: 0), at: field) == nil)
        #expect(try context.targetAddress(of: RelativeDirectRawPointer(relativeOffset: 0), at: field) == nil)
        #expect(throws: LegacyImageError.self) { try context.targetAddress(of: RelativeDirectRawPointer(relativeOffset: .min), at: field) }

        // Nothing but the flag: neither null nor a reference to itself.
        let listAddress = try #require(image.section(named: "__swift4_types")).address
        let flagAlone: RelativeIndirectableRawPointer = try context.readElement(at: Int(listAddress + 4))
        #expect(throws: UnreadableRecordError.self) { try context.targetAddress(of: flagAlone, at: listAddress + 4) }
    }
}
