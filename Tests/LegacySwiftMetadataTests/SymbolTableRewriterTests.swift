import Foundation
@testable import LegacySwiftMetadata
import MachOBase
import MachOKit
import SwiftSectionFixtureSupport
import Testing

@Suite
struct SymbolTableRewriterTests {
    private static let recordName = "_legacy_fixture_record"
    private static let localRecordName = "_legacy_fixture_local_record"
    private static let entrySize = 16

    /// A library with an exported and a local record, opened for changes.
    private struct Library {
        let machOFile: MachOFile
        let image: LegacyImage
        let skippedRecords: SkippedRecordList
        let symbolTableCommand: LegacyImage.LoadCommand
        let dyldInfoCommand: LegacyImage.LoadCommand

        init() throws {
            machOFile = try LegacyMetadataFixture(
                name: "SymbolTableLibrary",
                sections: [
                    .init("__TEXT,__swift4_types", ".long 0"),
                    // The fixture has a label of its own where the section starts.
                    .init("__TEXT,__swift4_records", """
                    .long 0
                    .globl \(recordName)
                    \(recordName):
                    .long 1
                    \(localRecordName):
                    .long 2
                    """),
                ],
                compilerABIVersion: 6
            ).machOFile()
            image = try LegacyImage(machOFile)
            skippedRecords = SkippedRecordList(imagePath: machOFile.imagePath)
            symbolTableCommand = try #require(image.loadCommands.first { $0.command == LegacyImage.LoadCommand.symbolTable })
            dyldInfoCommand = try #require(image.loadCommands.first { $0.command == LegacyImage.LoadCommand.dyldInfoOnly })
        }

        /// Where in the file the entry of the symbol `name` is.
        func entryOffset(ofSymbol name: String) throws -> Int {
            let index = try #require(machOFile.symbols.map(\.name).firstIndex(of: name))
            let entriesOffset: UInt32 = try image.integer(atFileOffset: symbolTableCommand.fileOffset + 8)
            return Int(entriesOffset) + index * entrySize
        }

        func rewriter() -> SymbolTableRewriter {
            SymbolTableRewriter(image: image, skippedRecords: skippedRecords)
        }
    }

    // MARK: - Asking

    @Test("The names at one address come in the order of the table, each once, however many there are")
    func manyNamesAtOneAddress() throws {
        let names = (0 ..< 5000).map { "_legacy_fixture_name_\($0)" }
        let labels = names.map { "\($0):" }.joined(separator: "\n")
        let machOFile = try LegacyMetadataFixture(
            name: "ManyNamesLibrary",
            sections: [
                .init("__TEXT,__swift4_types", ".long 0"),
                .init("__TEXT,__swift4_records", ".long 0\n.globl \(names[0])\n\(labels)\n.long 1"),
            ],
            compilerABIVersion: 6
        ).machOFile()
        let address = try machOFile.symbolAddress(names[0])
        let image = try LegacyImage(machOFile)
        let rewriter = SymbolTableRewriter(image: image, skippedRecords: SkippedRecordList(imagePath: machOFile.imagePath))
        let symbols = try #require(rewriter.symbols(at: [address])[address])
        // The exported one goes first, and is in the table as well.
        #expect(symbols.first == SymbolTableRewriter.Symbol(name: names[0], address: address, isExported: true))
        let localNames = machOFile.symbols.filter { $0.rawValue == address && $0.name != names[0] }.map(\.name)
        #expect(symbols.dropFirst().map(\.name) == localNames)
        #expect(Set(symbols.map(\.name)) == Set(names))
    }

    /// Read again for every symbol, the name would come to 16 GB, which takes
    /// minutes. Read once per question it takes no time worth mentioning, so
    /// the limit is for the former alone.
    @Test("Thousands of symbols may have one name of megabytes, which is read once", .timeLimit(.minutes(1)))
    func sharedLongName() throws {
        let library = try Library()
        let image = library.image
        let address = try library.machOFile.symbolAddress(Self.recordName)
        let otherAddress = try library.machOFile.symbolAddress(Self.localRecordName)

        let prefix = "__TMn"
        let longName = prefix + String(repeating: "a", count: 1 << 22)
        let shortName = prefix + "Short"
        // The short name is there twice, for a symbol each.
        var strings: [UInt8] = [0]
        var nameOffsets: [UInt32] = []
        for name in [longName, shortName, shortName] {
            nameOffsets.append(UInt32(strings.count))
            strings.append(contentsOf: name.utf8)
            strings.append(0)
        }
        var entries: [UInt8] = []
        func appendDefinition(nameOffset: UInt32, address: UInt64) {
            withUnsafeBytes(of: nameOffset.littleEndian) { entries.append(contentsOf: $0) }
            // `N_SECT`, in the first section.
            entries.append(contentsOf: [0x0E, 1, 0, 0])
            withUnsafeBytes(of: address.littleEndian) { entries.append(contentsOf: $0) }
        }
        let sharingEntryCount = 4000
        for index in 0 ..< sharingEntryCount {
            appendDefinition(nameOffset: nameOffsets[0], address: index.isMultiple(of: 2) ? otherAddress : address)
        }
        appendDefinition(nameOffset: nameOffsets[1], address: address)
        appendDefinition(nameOffset: nameOffsets[2], address: address)

        let command = library.symbolTableCommand.fileOffset
        try image.setUInt32(UInt32(image.fileOffset(of: image.append(entries, alignment: 8))), atFileOffset: command + 8)
        try image.setUInt32(UInt32(sharingEntryCount + 2), atFileOffset: command + 12)
        try image.setUInt32(UInt32(image.fileOffset(of: image.append(strings))), atFileOffset: command + 16)
        try image.setUInt32(UInt32(strings.count), atFileOffset: command + 20)

        // Not the names themselves, which a failure would print.
        func descriptions(of symbols: [SymbolTableRewriter.Symbol]) -> [String] {
            symbols.map { symbol in
                let name = symbol.name == longName ? "long" : symbol.name
                return "\(name) at \(symbol.address == address ? "record" : "other")"
            }
        }
        let rewriter = library.rewriter()
        #expect(library.skippedRecords.records.isEmpty)
        #expect(descriptions(of: rewriter.definedSymbols(withPrefix: prefix)) == ["long at other", "__TMnShort at record"])
        let symbols = rewriter.symbols(at: [address, otherAddress])
        #expect(descriptions(of: symbols[address] ?? []) == ["\(Self.recordName) at record", "long at record", "__TMnShort at record"])
        #expect(descriptions(of: symbols[otherAddress] ?? []) == ["long at other"])
    }

    // MARK: - Changes

    @Test("A moved record takes its symbols along; every other symbol stays as it is, at its index")
    func movedAndAddedSymbols() throws {
        let library = try Library()
        let machOFile = library.machOFile
        let image = library.image
        let oldAddress = try machOFile.symbolAddress(Self.recordName)
        let oldLocalAddress = try machOFile.symbolAddress(Self.localRecordName)
        let newAddress = try image.append([1, 0, 0, 0])
        let newLocalAddress = try image.append([2, 0, 0, 0])
        let addedAddress = try image.append([3, 0, 0, 0])

        var rewriter = library.rewriter()
        #expect(rewriter.symbols(at: [oldAddress, oldLocalAddress, newAddress]) == [
            oldAddress: [.init(name: Self.recordName, address: oldAddress, isExported: true)],
            oldLocalAddress: [.init(name: Self.localRecordName, address: oldLocalAddress, isExported: false)],
        ])
        rewriter.move([oldAddress: newAddress, oldLocalAddress: newLocalAddress])
        rewriter.add([
            .init(name: "_added", address: addedAddress, isExported: true),
            .init(name: "_added_and_local", address: addedAddress, isExported: false),
        ])
        try rewriter.write()
        #expect(library.skippedRecords.records.isEmpty)

        let changedFile = try image.makeMachOFile()
        let originalSymbols = Array(machOFile.symbols)
        let changedSymbols = Array(changedFile.symbols)
        #expect(changedSymbols.map(\.name) == originalSymbols.map(\.name) + ["_added", "_added_and_local"])
        for (originalSymbol, changedSymbol) in zip(originalSymbols, changedSymbols) {
            switch originalSymbol.name {
            case Self.recordName, Self.localRecordName:
                #expect(changedSymbol.rawValue == (originalSymbol.name == Self.recordName ? newAddress : newLocalAddress))
                // No section has the new record.
                #expect(changedSymbol.nlist.flags?.type == .abs)
                #expect(changedSymbol.nlist.sectionNumber == nil)
                #expect(changedSymbol.nlist.flags?.contains(.ext) == originalSymbol.nlist.flags?.contains(.ext))
            default:
                #expect(changedSymbol.rawValue == originalSymbol.rawValue)
                #expect(changedSymbol.nlist.flags?.rawValue == originalSymbol.nlist.flags?.rawValue)
                #expect(changedSymbol.nlist.sectionNumber == originalSymbol.nlist.sectionNumber)
            }
        }
        let addedSymbols = changedSymbols.suffix(2)
        #expect(addedSymbols.map(\.rawValue) == [addedAddress, addedAddress])
        #expect(addedSymbols.map { $0.nlist.flags?.contains(.ext) } == [true, false])

        // What counts symbols by their index reads the same.
        let dynamicSymbolTableCommand = try #require(image.loadCommands.first { $0.command == 0xB })
        let changedImage = try LegacyImage(changedFile)
        #expect(
            try changedImage.bytes(atFileOffset: dynamicSymbolTableCommand.fileOffset, count: dynamicSymbolTableCommand.size)
                == LegacyImage(machOFile).bytes(atFileOffset: dynamicSymbolTableCommand.fileOffset, count: dynamicSymbolTableCommand.size)
        )
        #expect(changedFile.indirectSymbols?.map(\.description) == machOFile.indirectSymbols?.map(\.description))

        // This library is linked at zero, where an offset from the header is
        // an address.
        var expectedExports = Set(machOFile.exportedSymbols.map { export in
            var description = ExportDescription(export)
            if description.name == Self.recordName {
                description.offset = Int(newAddress)
            }
            return description
        })
        expectedExports.insert(ExportDescription(ExportedSymbol(name: "_added", offset: Int(addedAddress), flags: [])))
        #expect(Set(changedFile.exportedSymbols.map(ExportDescription.init)) == expectedExports)
        #expect(changedFile.exportedSymbols.count == machOFile.exportedSymbols.count + 1)
    }

    @Test("An entry that describes a symbol to a debugger stays, whatever address it has")
    func debuggingEntry() throws {
        let library = try Library()
        let image = library.image
        let oldAddress = try library.machOFile.symbolAddress(Self.recordName)
        let debuggingName = "_legacy_fixture_bound_pointer"
        let entryOffset = try library.entryOffset(ofSymbol: debuggingName)
        // `N_STSYM`, a static variable.
        try image.setBytes([0x26], atFileOffset: entryOffset + 4)
        try image.setUInt64(oldAddress, atFileOffset: entryOffset + 8)

        var rewriter = library.rewriter()
        #expect(rewriter.symbols(at: [oldAddress])[oldAddress]?.map(\.name) == [Self.recordName])
        let newAddress = try image.append([1, 0, 0, 0])
        rewriter.move([oldAddress: newAddress])
        try rewriter.write()

        let changedFile = try image.makeMachOFile()
        let debuggingSymbol = try #require(changedFile.symbols.first { $0.name == debuggingName })
        #expect(debuggingSymbol.rawValue == oldAddress)
        #expect(debuggingSymbol.nlist.flags?.rawValue == 0x26)
        #expect(try changedFile.symbolAddress(Self.recordName) == newAddress)
    }

    @Test("Without a change, nothing is written")
    func unchangedTables() throws {
        let library = try Library()
        let contents = library.image.contents
        var rewriter = library.rewriter()
        rewriter.move([0xFFFF_FFF0: 0])
        rewriter.add([])
        try rewriter.write()
        #expect(library.image.contents == contents)
    }

    // MARK: - Damaged tables

    @Test("A symbol whose name is outside the string table loses the name, and no other does")
    func misnamedSymbol() throws {
        let library = try Library()
        let image = library.image
        try image.setUInt32(.max, atFileOffset: library.entryOffset(ofSymbol: Self.localRecordName))
        let oldAddress = try library.machOFile.symbolAddress(Self.recordName)
        let newAddress = try image.append([1, 0, 0, 0])
        var rewriter = library.rewriter()
        rewriter.move([oldAddress: newAddress])
        try rewriter.write()

        let changedFile = try image.makeMachOFile()
        #expect(changedFile.symbols.map(\.name) == library.machOFile.symbols.map { $0.name == Self.localRecordName ? "" : $0.name })
        #expect(try changedFile.symbolAddress(Self.recordName) == newAddress)
        #expect(library.skippedRecords.records.map(\.section) == ["LC_SYMTAB"])
    }

    @Test("The last name ends where the string table does")
    func unterminatedStrings() throws {
        let library = try Library()
        let image = library.image
        let symbols = Array(library.machOFile.symbols)
        let nameOffsets: [UInt32] = try symbols.map { try image.integer(atFileOffset: library.entryOffset(ofSymbol: $0.name)) }
        let lastNameOffset = try #require(nameOffsets.max())
        let lastName = try symbols[#require(nameOffsets.firstIndex(of: lastNameOffset))].name
        try image.setUInt32(lastNameOffset + 3, atFileOffset: library.symbolTableCommand.fileOffset + 20)
        try library.rewriter().write()

        let changedFile = try image.makeMachOFile()
        #expect(changedFile.symbols.map(\.name) == symbols.map { $0.name == lastName ? String(lastName.prefix(3)) : $0.name })
        #expect(library.skippedRecords.records.isEmpty)
    }

    @Test("A symbol table outside the file stays as it is, and the exports move without it")
    func unreadableSymbolTable() throws {
        let library = try Library()
        let image = library.image
        let oldAddress = try library.machOFile.symbolAddress(Self.recordName)
        try image.setUInt32(.max, atFileOffset: library.symbolTableCommand.fileOffset + 8)
        let newAddress = try image.append([1, 0, 0, 0])
        var rewriter = library.rewriter()
        rewriter.move([oldAddress: newAddress])
        rewriter.add([.init(name: "_added", address: newAddress, isExported: true)])
        try rewriter.write()

        #expect(library.skippedRecords.records.map(\.section) == ["LC_SYMTAB"])
        #expect(try image.integer(atFileOffset: library.symbolTableCommand.fileOffset + 8, as: UInt32.self) == .max)
        let exportedOffsets = try image.makeMachOFile().exportedSymbols.filter { [Self.recordName, "_added"].contains($0.name) }.map(\.offset)
        #expect(exportedOffsets == [Int(newAddress), Int(newAddress)])
    }

    /// The first is outside the file, the second a branch back to the root.
    @Test("Exports that cannot be read stay as they are, and the symbols move without them", arguments: [true, false])
    func unreadableExports(isOutsideFile: Bool) throws {
        let library = try Library()
        let image = library.image
        let oldAddress = try library.machOFile.symbolAddress(Self.recordName)
        let exportsOffsetField = library.dyldInfoCommand.fileOffset + 40
        if isOutsideFile {
            try image.setUInt32(.max, atFileOffset: exportsOffsetField)
        } else {
            let exportsOffset: UInt32 = try image.integer(atFileOffset: exportsOffsetField)
            try image.setBytes([0, 1, 0x5F, 0, 0], atFileOffset: Int(exportsOffset))
        }
        let exportsFields = try image.bytes(atFileOffset: exportsOffsetField, count: 8)
        let newAddress = try image.append([1, 0, 0, 0])
        var rewriter = library.rewriter()
        rewriter.move([oldAddress: newAddress])
        rewriter.add([.init(name: "_added", address: newAddress, isExported: true)])
        try rewriter.write()

        #expect(library.skippedRecords.records.map(\.section) == ["LC_DYLD_INFO"])
        #expect(try image.bytes(atFileOffset: exportsOffsetField, count: 8) == exportsFields)
        let changedFile = try image.makeMachOFile()
        #expect(try changedFile.symbolAddress(Self.recordName) == newAddress)
        #expect(try changedFile.symbolAddress("_added") == newAddress)
    }
}
