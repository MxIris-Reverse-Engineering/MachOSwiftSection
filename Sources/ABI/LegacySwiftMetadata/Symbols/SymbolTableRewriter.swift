import MachOKit

/// Rewrites what names the addresses of an image: its symbol table and the
/// trie of its exports.
///
/// Both are read once and changed in memory; ``write()`` then appends what has
/// changed and points the load commands at it, with the old tables left where
/// they are. A table that cannot be read stays as it is and is reported: the
/// records are worth reading without their names.
///
/// `LC_DYSYMTAB` needs no change, because no symbol gets another index.
struct SymbolTableRewriter {
    struct Symbol: Hashable {
        var name: String
        var address: UInt64
        var isExported: Bool
    }

    private static let dyldInfoLocation = "LC_DYLD_INFO"
    private static let symbolTableLocation = "LC_SYMTAB"

    /// A table, and the load command that places it.
    private struct PlacedTable<Contents> {
        let command: LegacyImage.LoadCommand
        var contents: Contents
    }

    private let image: LegacyImage
    private var symbolList: PlacedTable<SymbolList>?
    private var exportTrie: PlacedTable<ExportTrie>?
    /// Exports are counted from the header, which `__TEXT` starts with.
    private let headerAddress: UInt64

    init(image: LegacyImage, skippedRecords: SkippedRecordList) {
        self.image = image
        let headerAddress = image.segments.first { $0.name == "__TEXT" }?.address
        self.headerAddress = headerAddress ?? 0
        symbolList = Self.reading(Self.symbolTableLocation, of: image, reportingTo: skippedRecords) {
            try Self.symbolList(of: image, reportingTo: skippedRecords)
        }
        exportTrie = Self.reading(Self.dyldInfoLocation, of: image, reportingTo: skippedRecords) {
            guard headerAddress != nil else {
                throw UnreadableRecordError(reason: "without a segment __TEXT, there is nothing to count the exports from")
            }
            return try Self.exportTrie(of: image)
        }
    }

    // MARK: - Reading

    private static func reading<Contents>(
        _ location: String,
        of image: LegacyImage,
        reportingTo skippedRecords: SkippedRecordList,
        _ body: () throws -> PlacedTable<Contents>?
    ) -> PlacedTable<Contents>? {
        do {
            return try body()
        } catch {
            let command = loadCommand(at: location, of: image)
            skippedRecords.append(
                section: location,
                address: command.flatMap { image.address(atFileOffset: $0.fileOffset) } ?? 0,
                reason: "its names stay as they are, at the addresses they had: \(SkippedRecordList.reason(of: error))"
            )
            return nil
        }
    }

    /// The load command MachOKit goes by.
    private static func loadCommand(at location: String, of image: LegacyImage) -> LegacyImage.LoadCommand? {
        let commands: [UInt32] = location == symbolTableLocation
            ? [LegacyImage.LoadCommand.symbolTable]
            : [LegacyImage.LoadCommand.dyldInfo, LegacyImage.LoadCommand.dyldInfoOnly]
        return commands.lazy.compactMap { command in image.loadCommands.first { $0.command == command } }.first
    }

    private static func symbolList(of image: LegacyImage, reportingTo skippedRecords: SkippedRecordList) throws -> PlacedTable<SymbolList>? {
        guard let command = loadCommand(at: symbolTableLocation, of: image) else { return nil }
        try checkSize(of: command, isAtLeast: SymbolTableField.end)
        let entryCount: UInt32 = try image.integer(atFileOffset: command.fileOffset + SymbolTableField.entryCount)
        guard entryCount > 0 else { return PlacedTable(command: command, contents: SymbolList(entryBytes: [], strings: [0])) }
        let entriesOffset: UInt32 = try image.integer(atFileOffset: command.fileOffset + SymbolTableField.entriesOffset)
        let stringsOffset: UInt32 = try image.integer(atFileOffset: command.fileOffset + SymbolTableField.stringsOffset)
        let stringsSize: UInt32 = try image.integer(atFileOffset: command.fileOffset + SymbolTableField.stringsSize)
        let symbolList = try SymbolList(
            entryBytes: image.bytes(atFileOffset: Int(entriesOffset), count: Int(entryCount) * MemoryLayout<SymbolList.Entry>.stride),
            strings: image.bytes(atFileOffset: Int(stringsOffset), count: Int(stringsSize))
        )
        if symbolList.misnamedEntryCount > 0 {
            skippedRecords.append(
                section: symbolTableLocation,
                address: image.address(atFileOffset: Int(entriesOffset)) ?? 0,
                reason: "\(symbolList.misnamedEntryCount) of its symbols are kept without a name, which is not in the string table"
            )
        }
        return PlacedTable(command: command, contents: symbolList)
    }

    private static func exportTrie(of image: LegacyImage) throws -> PlacedTable<ExportTrie>? {
        guard let command = loadCommand(at: dyldInfoLocation, of: image) else { return nil }
        try checkSize(of: command, isAtLeast: DyldInfoField.end)
        let offset: UInt32 = try image.integer(atFileOffset: command.fileOffset + DyldInfoField.exportsOffset)
        let size: UInt32 = try image.integer(atFileOffset: command.fileOffset + DyldInfoField.exportsSize)
        guard size > 0 else { return try PlacedTable(command: command, contents: ExportTrie([])) }
        return try PlacedTable(command: command, contents: ExportTrie(image.bytes(atFileOffset: Int(offset), count: Int(size))))
    }

    private static func checkSize(of command: LegacyImage.LoadCommand, isAtLeast size: Int) throws {
        guard command.size >= size else {
            throw UnreadableRecordError(reason: "its load command is too short")
        }
    }

    /// Where `symtab_command` has its fields.
    private enum SymbolTableField {
        static let entriesOffset = 8
        static let entryCount = 12
        static let stringsOffset = 16
        static let stringsSize = 20
        static let end = 24
    }

    /// Where `dyld_info_command` has its fields.
    private enum DyldInfoField {
        static let exportsOffset = 40
        static let exportsSize = 44
        static let end = 48
    }

    // MARK: - Asking

    var imagePath: String {
        image.machOFile.imagePath
    }

    /// The symbols the image defines at the addresses, each name once.
    func symbols(at addresses: Set<UInt64>) -> [UInt64: [Symbol]] {
        var symbolsByAddress: [UInt64: [Symbol]] = [:]
        // A damaged table can have all its names at one address, which is too
        // many to look through the list for each.
        var knownNames: [UInt64: Set<String>] = [:]
        for export in exportTrie?.contents.exports ?? [] {
            guard let address = export.imageOffset.map({ headerAddress &+ $0 }), addresses.contains(address) else { continue }
            let name = String(decoding: export.name, as: UTF8.self)
            guard knownNames[address, default: []].insert(name).inserted else { continue }
            symbolsByAddress[address, default: []].append(Symbol(name: name, address: address, isExported: true))
        }
        guard let symbolList = symbolList?.contents else { return symbolsByAddress }
        // Nor may a name be read again for each symbol that has it: it can be
        // as long as the file.
        var knownNameOffsets: [UInt64: Set<UInt32>] = [:]
        for entry in symbolList.entries where entry.isDefinition && addresses.contains(entry.value) {
            guard knownNameOffsets[entry.value, default: []].insert(entry.nameOffset).inserted else { continue }
            let name = symbolList.name(of: entry)
            guard knownNames[entry.value, default: []].insert(name).inserted else { continue }
            symbolsByAddress[entry.value, default: []].append(Symbol(name: name, address: entry.value, isExported: false))
        }
        return symbolsByAddress
    }

    /// The symbols the image defines whose names begin with `prefix`, each
    /// name once: the exported ones first, otherwise in the order of the
    /// tables.
    func definedSymbols(withPrefix prefix: String) -> [Symbol] {
        let prefixBytes = Array(prefix.utf8)
        var symbols: [Symbol] = []
        var knownNames: Set<String> = []
        for export in exportTrie?.contents.exports ?? [] where export.name.starts(with: prefixBytes) {
            guard let address = export.imageOffset.map({ headerAddress &+ $0 }) else { continue }
            let name = String(decoding: export.name, as: UTF8.self)
            guard knownNames.insert(name).inserted else { continue }
            symbols.append(Symbol(name: name, address: address, isExported: true))
        }
        guard let symbolList = symbolList?.contents else { return symbols }
        // As in ``symbols(at:)``.
        var knownNameOffsets: Set<UInt32> = []
        for entry in symbolList.entries where entry.isDefinition && symbolList.hasName(of: entry, prefix: prefixBytes) {
            guard knownNameOffsets.insert(entry.nameOffset).inserted else { continue }
            let name = symbolList.name(of: entry)
            guard knownNames.insert(name).inserted else { continue }
            symbols.append(Symbol(name: name, address: entry.value, isExported: false))
        }
        return symbols
    }

    // MARK: - Changing

    /// Moves the symbols of records to where those were written anew.
    /// `newAddresses` has the new address of a record by its old one.
    mutating func move(_ newAddresses: [UInt64: UInt64]) {
        symbolList?.contents.move(newAddresses)
        let firstAddress = headerAddress
        exportTrie?.contents.move { imageOffset in
            newAddresses[firstAddress &+ imageOffset].map { $0 &- firstAddress }
        }
    }

    /// Adds symbols for records written here, under names the image does not
    /// have.
    mutating func add(_ symbols: [Symbol]) {
        for symbol in symbols {
            symbolList?.contents.add(symbol.name, at: symbol.address, isExternal: symbol.isExported)
            if symbol.isExported {
                exportTrie?.contents.add(symbol.name, at: symbol.address &- headerAddress)
            }
        }
    }

    /// Gives what the image defines other names. `newNames` is asked once, for
    /// each name that begins with `prefix`, and says the new one of those that
    /// are to have another.
    ///
    /// The two tables get the same. A name that means something of another
    /// image, an import or a re-export, stays, and so does one that is there
    /// for a debugger. Two symbols may end up with one name: then both have it
    /// in the symbol table, and the first alone is exported by it.
    mutating func rename(definitionsWithPrefix prefix: String, to newNames: ([String]) -> [String: String]) {
        let prefixBytes = Array(prefix.utf8)
        let symbolNames = symbolList?.contents.definitionNames(withPrefix: prefixBytes) ?? [:]
        let exportNames = exportTrie?.contents.definitionNames(withPrefix: prefixBytes) ?? []
        let oldNames = Set(symbolNames.values).union(exportNames)
        guard !oldNames.isEmpty else { return }
        let newNamesByOldName = newNames(Array(oldNames))
        symbolList?.contents.rename(symbolNames.compactMapValues { newNamesByOldName[$0] })
        exportTrie?.contents.rename(newNamesByOldName)
    }

    // MARK: - Writing

    /// Appends the tables that have changed. Called once, after every change.
    func write() throws {
        if let symbolList, symbolList.contents.isChanged {
            let entriesAddress = try image.append(symbolList.contents.entryBytes, alignment: MemoryLayout<SymbolList.Entry>.alignment)
            let stringsAddress = try image.append(symbolList.contents.strings)
            let command = symbolList.command.fileOffset
            try image.setUInt32(fileOffset(of: entriesAddress), atFileOffset: command + SymbolTableField.entriesOffset)
            try image.setUInt32(UInt32(clamping: symbolList.contents.entries.count), atFileOffset: command + SymbolTableField.entryCount)
            try image.setUInt32(fileOffset(of: stringsAddress), atFileOffset: command + SymbolTableField.stringsOffset)
            try image.setUInt32(UInt32(clamping: symbolList.contents.strings.count), atFileOffset: command + SymbolTableField.stringsSize)
        }
        if let exportTrie, exportTrie.contents.isChanged {
            let trie = exportTrie.contents.serialized()
            let trieAddress = try image.append(trie, alignment: 8)
            let command = exportTrie.command.fileOffset
            try image.setUInt32(fileOffset(of: trieAddress), atFileOffset: command + DyldInfoField.exportsOffset)
            try image.setUInt32(UInt32(clamping: trie.count), atFileOffset: command + DyldInfoField.exportsSize)
        }
    }

    /// Load commands have 32 bits for where a table is.
    private func fileOffset(of address: UInt64) throws -> UInt32 {
        guard let fileOffset = try UInt32(exactly: image.fileOffset(of: address)) else {
            throw LegacyImageError(problem: .tooMuchAppended, location: "__LINKEDIT", address: address)
        }
        return fileOffset
    }
}
