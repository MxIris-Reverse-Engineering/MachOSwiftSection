/// The entries of an image's symbol table and the strings with their names,
/// as `LC_SYMTAB` places them.
///
/// An entry keeps its index whatever is changed: the ranges of
/// `LC_DYSYMTAB` and the indirect symbol table count by it. New entries go to
/// the end, past those ranges, and are neither its local nor its external
/// symbols. Only a linker and dyld go by them, and a rewritten file is for
/// neither.
struct SymbolList {
    /// One entry, `nlist_64`: its fields in the order and the size they have
    /// in the file.
    struct Entry {
        private static let debuggingMask: UInt8 = 0xE0
        private static let kindMask: UInt8 = 0x0E
        private static let kindInSection: UInt8 = 0x0E
        private static let kindAbsolute: UInt8 = 0x02
        private static let externalFlag: UInt8 = 0x01

        /// Where its name is in the strings.
        fileprivate(set) var nameOffset: UInt32
        private var type: UInt8
        private var sectionNumber: UInt8
        private var description: UInt16
        private(set) var value: UInt64

        /// A symbol of a record written here.
        fileprivate init(nameOffset: UInt32, address: UInt64, isExternal: Bool) {
            self.nameOffset = nameOffset
            type = Self.kindAbsolute | (isExternal ? Self.externalFlag : 0)
            sectionNumber = 0
            description = 0
            value = address
        }

        /// Whether the image defines the symbol at `value`. An entry that
        /// describes a symbol to a debugger, an import and the re-export of
        /// another image's symbol have something else there.
        var isDefinition: Bool {
            type & Self.debuggingMask == 0 && type & Self.kindMask == Self.kindInSection
        }

        /// As ``isDefinition``, for a symbol that was moved here too.
        fileprivate var isDefinitionOrMoved: Bool {
            type & Self.debuggingMask == 0 && [Self.kindInSection, Self.kindAbsolute].contains(type & Self.kindMask)
        }

        /// Moves a definition to a record written here. No section holds such
        /// a record, and `N_ABS` is the type of a definition in none.
        fileprivate mutating func move(to address: UInt64) {
            type = type & ~Self.kindMask | Self.kindAbsolute
            sectionNumber = 0
            value = address
        }
    }

    private(set) var entries: [Entry]
    /// Every name with its terminator. It ends with one, so that none runs on
    /// past the end.
    private(set) var strings: [UInt8]
    private(set) var isChanged = false
    /// How many entries had a name outside the strings. They have an empty one
    /// now: whoever reads a symbol table takes such an offset as it is.
    let misnamedEntryCount: Int

    /// `entryBytes` are whole entries.
    init(entryBytes: [UInt8], strings: [UInt8]) {
        let count = entryBytes.count / MemoryLayout<Entry>.stride
        entries = [Entry](unsafeUninitializedCapacity: count) { buffer, initializedCount in
            UnsafeMutableRawBufferPointer(buffer).copyBytes(from: entryBytes.prefix(count * MemoryLayout<Entry>.stride))
            initializedCount = count
        }
        self.strings = strings
        if strings.last != 0 {
            self.strings.append(0)
            isChanged = true
        }
        let emptyName = UInt32(clamping: self.strings.count - 1)
        var misnamedEntryCount = 0
        for index in entries.indices where entries[index].nameOffset >= UInt32(clamping: self.strings.count) {
            entries[index].nameOffset = emptyName
            misnamedEntryCount += 1
        }
        if misnamedEntryCount > 0 {
            isChanged = true
        }
        self.misnamedEntryCount = misnamedEntryCount
    }

    /// The entries as they are stored.
    var entryBytes: [UInt8] {
        entries.withUnsafeBytes { Array($0) }
    }

    func name(of entry: Entry) -> String {
        let name = strings[Int(entry.nameOffset)...].prefix { $0 != 0 }
        return String(decoding: name, as: UTF8.self)
    }

    /// Whether the entry's name begins with `prefix`.
    func hasName(of entry: Entry, prefix: [UInt8]) -> Bool {
        strings[Int(entry.nameOffset)...].starts(with: prefix)
    }

    /// Moves every definition at one of the addresses.
    mutating func move(_ newAddresses: [UInt64: UInt64]) {
        for index in entries.indices where entries[index].isDefinition {
            guard let newAddress = newAddresses[entries[index].value] else { continue }
            entries[index].move(to: newAddress)
            isChanged = true
        }
    }

    /// The names of the definitions that begin with `prefix`, by where they are
    /// in the strings.
    ///
    /// A linker writes each name once. In a damaged table the names can lie
    /// within one another, any number of them in one as long as the file; when
    /// they come to more than all strings, the rest is left out.
    func definitionNames(withPrefix prefix: [UInt8]) -> [UInt32: String] {
        var names: [UInt32: String] = [:]
        var remainingSize = strings.count
        for entry in entries where entry.isDefinitionOrMoved && names[entry.nameOffset] == nil && hasName(of: entry, prefix: prefix) {
            let name = strings[Int(entry.nameOffset)...].prefix { $0 != 0 }
            remainingSize -= name.count
            guard remainingSize >= 0 else { break }
            names[entry.nameOffset] = String(decoding: name, as: UTF8.self)
        }
        return names
    }

    /// Gives the definitions other names, by where the ones they have are in
    /// the strings. Those stay, for whatever else has them.
    mutating func rename(_ newNames: [UInt32: String]) {
        var newNameOffsets: [UInt32: UInt32] = [:]
        for index in entries.indices where entries[index].isDefinitionOrMoved {
            let nameOffset = entries[index].nameOffset
            guard let newName = newNames[nameOffset] else { continue }
            if let newNameOffset = newNameOffsets[nameOffset] {
                entries[index].nameOffset = newNameOffset
            } else {
                entries[index].nameOffset = append(newName)
                newNameOffsets[nameOffset] = entries[index].nameOffset
            }
            isChanged = true
        }
    }

    /// Adds a symbol for a record written here.
    mutating func add(_ name: String, at address: UInt64, isExternal: Bool) {
        entries.append(Entry(nameOffset: append(name), address: address, isExternal: isExternal))
        isChanged = true
    }

    /// Adds a name to the strings and says where it is.
    private mutating func append(_ name: String) -> UInt32 {
        // Strings too long for an offset are too long to be appended.
        let nameOffset = UInt32(clamping: strings.count)
        strings += Array(name.utf8) + [0]
        return nameOffset
    }
}
