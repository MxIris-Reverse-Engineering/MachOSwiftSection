@_spi(Support) import MachOKit

/// A thin copy of one Mach-O file in memory, which a rewriter reads, patches
/// and appends to by unslid address.
///
/// Everything read out of the file is checked: an address outside it throws a
/// ``LegacyImageError``. Every address handed back — the target of a
/// reference, a pointer, an appended record — lies in a segment and below
/// ``highestAddress``, so adding a record's own small offsets to one cannot
/// overflow. For `count` records of `stride` bytes, both read from the file,
/// use ``recordAddresses(at:count:stride:)``, which checks the product as well.
///
/// The lists and strings of a damaged file can all share the same bytes, and
/// then a small file has gigabytes of them. So what is read of a length only
/// the file tells is counted, and once it comes to more than the file can
/// have, every further such read throws. A section is read as often as anyone
/// likes: there are few, and each lies in the file.
///
/// Appended data goes at the end of `__LINKEDIT`, the last segment, so no load
/// command is needed for it and nothing already in the file moves.
///
/// One rewriter owns an image; it is not for sharing between threads.
final class LegacyImage {
    struct LoadCommand {
        static let segment64: UInt32 = 0x19
        static let symbolTable: UInt32 = 0x2
        static let uuid: UInt32 = 0x1B
        static let dyldInfo: UInt32 = 0x22
        static let dyldInfoOnly: UInt32 = 0x8000_0022

        let command: UInt32
        /// Where the command starts, from the start of the file.
        let fileOffset: Int
        let size: Int
    }

    struct Segment {
        let name: String
        let address: UInt64
        let size: UInt64
        let fileOffset: Int
        fileprivate(set) var fileSize: Int
        /// Where the segment's load command starts, from the start of the file.
        let commandFileOffset: Int
    }

    struct Section {
        fileprivate(set) var name: String
        /// The segment the section header is listed under. A moved section lies
        /// in `__LINKEDIT`, whatever this says.
        let segmentName: String
        fileprivate(set) var address: UInt64
        fileprivate(set) var size: UInt64
        fileprivate(set) var fileOffset: UInt32
        fileprivate(set) var flags: UInt32
        /// Where the section header starts, from the start of the file.
        let headerFileOffset: Int
    }

    /// The most a rewrite may append. The metadata of the largest framework
    /// comes to a few megabytes.
    static let largestAppendedSize = 1 << 28

    /// No segment may reach past this.
    static let highestAddress: UInt64 = 1 << 62

    /// The file as opened, which answers what its fixups say. It does not see
    /// the changes made here.
    let machOFile: MachOFile

    /// The whole file, as changed so far.
    private(set) var contents: [UInt8]

    /// How many bytes the file has without what was appended.
    let originalSize: Int

    let loadCommands: [LoadCommand]
    private(set) var segments: [Segment]
    private(set) var sections: [Section]

    private let linkEditIndex: Int
    private let firstAppendedFileOffset: Int

    /// How many bytes may still be read as parts of lists and strings. Records
    /// that do not overlap come to less than the file, even with the few that
    /// are read more than once.
    private var remainingReadSize: Int

    /// The address the first appended data gets, or a little before it.
    let firstAppendedAddress: UInt64

    init(_ machOFile: MachOFile) throws {
        self.machOFile = machOFile

        let (header, sliceSize) = try Self.headerBytes(of: machOFile)
        let layout = try Self.layout(of: header, sliceSize: sliceSize)
        loadCommands = layout.loadCommands
        segments = layout.segments
        sections = layout.sections

        guard let linkEditIndex = layout.segments.firstIndex(where: { $0.name == "__LINKEDIT" }) else {
            throw LegacyImageError(problem: .malformedHeader, location: "__LINKEDIT", address: 0)
        }
        self.linkEditIndex = linkEditIndex
        let linkEdit = layout.segments[linkEditIndex]
        for (index, segment) in layout.segments.enumerated() where index != linkEditIndex {
            // Growing the segment must not run into another one, in memory or
            // in the file.
            guard segment.address + segment.size <= linkEdit.address, segment.fileOffset + segment.fileSize <= linkEdit.fileOffset else {
                throw LegacyImageError(problem: .malformedHeader, location: segment.name, address: segment.address)
            }
        }

        let fileEnd = linkEdit.fileOffset + linkEdit.fileSize
        guard fileEnd >= header.count else {
            throw LegacyImageError(problem: .malformedHeader, location: linkEdit.name, address: linkEdit.address)
        }
        contents = Self.sliceBytes(of: machOFile, count: fileEnd)
        originalSize = fileEnd
        remainingReadSize = 2 * fileEnd
        firstAppendedFileOffset = try Self.appendedFileOffset(after: fileEnd, segments: layout.segments)
        firstAppendedAddress = linkEdit.address + UInt64(firstAppendedFileOffset - linkEdit.fileOffset)
    }

    // MARK: - Addresses

    /// Whether the address lies in the data appended here rather than in the
    /// file as opened.
    func isAppended(_ address: UInt64) -> Bool {
        address >= firstAppendedAddress
    }

    /// Whether the address lies in a segment, zero-filled memory included.
    func contains(_ address: UInt64) -> Bool {
        segments.contains { segment in
            segment.name != "__PAGEZERO" && address >= segment.address && address - segment.address < max(segment.size, UInt64(segment.fileSize))
        }
    }

    /// Whether the address lies in a segment for data that changes at run time,
    /// where all metadata is that has pointers in it: any but the ones with the
    /// code and with what the linker and dyld go by.
    func isInDataSegment(_ address: UInt64) -> Bool {
        let otherSegmentNames: Set<String> = ["__PAGEZERO", "__TEXT", "__LINKEDIT"]
        return segments.contains { segment in
            !otherSegmentNames.contains(segment.name) && address >= segment.address && address - segment.address < segment.size
        }
    }

    /// Where the `count` bytes at `address` are in the file. Throws when it
    /// does not hold them all, as for zero-filled memory.
    func fileOffset(of address: UInt64, count: Int = 1) throws -> Int {
        for segment in segments where address >= segment.address && address - segment.address < UInt64(segment.fileSize) {
            let offsetInSegment = Int(address - segment.address)
            guard count >= 0, count <= segment.fileSize - offsetInSegment else { break }
            return segment.fileOffset + offsetInSegment
        }
        throw outOfBounds(address)
    }

    /// The address of the byte at `fileOffset`, or `nil` when no segment has
    /// it.
    func address(atFileOffset fileOffset: Int) -> UInt64? {
        for segment in segments where fileOffset >= segment.fileOffset && fileOffset - segment.fileOffset < segment.fileSize {
            return segment.address + UInt64(fileOffset - segment.fileOffset)
        }
        return nil
    }

    /// The section or segment the address lies in, for an error.
    func locationName(of address: UInt64) -> String {
        if let section = sections.first(where: { address >= $0.address && address - $0.address < $0.size }) {
            return section.name
        }
        let segment = segments.first { address >= $0.address && address - $0.address < max($0.size, UInt64($0.fileSize)) }
        return segment?.name ?? "unmapped memory"
    }

    func outOfBounds(_ address: UInt64) -> LegacyImageError {
        LegacyImageError(problem: .outOfBounds, location: locationName(of: address), address: address)
    }

    // MARK: - Reading

    /// A byte of something as long as the file says, such as a mangled name.
    func byte(at address: UInt64) throws -> UInt8 {
        let fileOffset = try self.fileOffset(of: address)
        try countRead(ofSize: 1, at: address)
        return contents[fileOffset]
    }

    func uint16(at address: UInt64) throws -> UInt16 {
        try integer(at: address)
    }

    func uint32(at address: UInt64) throws -> UInt32 {
        try integer(at: address)
    }

    func int32(at address: UInt64) throws -> Int32 {
        try integer(at: address)
    }

    func uint64(at address: UInt64) throws -> UInt64 {
        try integer(at: address)
    }

    func bytes(at address: UInt64, count: Int) throws -> [UInt8] {
        let start = try fileOffset(of: address, count: count)
        try countRead(ofSize: count, at: address)
        return Array(contents[start ..< start + count])
    }

    /// Takes `size` bytes at `address` for read. Throws when they are more than
    /// may still be, and leaves nothing for smaller reads: a file that got here
    /// has no list worth going on with. What was appended here does not count,
    /// because it is as long as it was made.
    private func countRead(ofSize size: Int, at address: UInt64) throws {
        guard !isAppended(address) else { return }
        guard size <= remainingReadSize else {
            remainingReadSize = 0
            throw LegacyImageError(problem: .tooMuchRead, location: locationName(of: address), address: address)
        }
        remainingReadSize -= size
    }

    /// The bytes up to the next zero byte, without it. A mangled name with
    /// symbolic references has zero bytes inside a reference and is not to be
    /// read with this.
    func nullTerminatedBytes(at address: UInt64) throws -> [UInt8] {
        let start = try fileOffset(of: address)
        guard let segment = segments.first(where: { start >= $0.fileOffset && start - $0.fileOffset < $0.fileSize }) else {
            throw outOfBounds(address)
        }
        let segmentEnd = segment.fileOffset + segment.fileSize
        let longestSearch = isAppended(address) ? segmentEnd - start : min(segmentEnd - start, remainingReadSize)
        guard let end = contents[start ..< start + longestSearch].firstIndex(of: 0) else {
            // Looking for an end that is not there counts like reading. Where
            // the search was cut short, the string is longer than may be read.
            try countRead(ofSize: start + longestSearch == segmentEnd ? longestSearch : longestSearch + 1, at: address)
            throw LegacyImageError(problem: .unterminatedString, location: locationName(of: address), address: address)
        }
        try countRead(ofSize: end - start + 1, at: address)
        return Array(contents[start ..< end])
    }

    func string(at address: UInt64) throws -> String {
        try String(decoding: nullTerminatedBytes(at: address), as: UTF8.self)
    }

    /// The addresses of `count` records `stride` bytes apart. Throws unless the
    /// file holds every one of them whole.
    func recordAddresses(at address: UInt64, count: Int, stride recordSize: Int) throws -> StrideTo<UInt64> {
        let addresses = try uncountedRecordAddresses(at: address, count: count, stride: recordSize)
        // The product was checked just now.
        try countRead(ofSize: count * recordSize, at: address)
        return addresses
    }

    private func uncountedRecordAddresses(at address: UInt64, count: Int, stride recordSize: Int) throws -> StrideTo<UInt64> {
        guard count != 0 else {
            return stride(from: 0, to: 0, by: 1)
        }
        let (size, overflow) = count.multipliedReportingOverflow(by: recordSize)
        guard !overflow, count > 0, recordSize > 0 else {
            throw outOfBounds(address)
        }
        _ = try fileOffset(of: address, count: size)
        return stride(from: address, to: address + UInt64(size), by: recordSize)
    }

    /// Runs `body`, which reads the record at `address`, and reports anything
    /// unreadable in it as that record of `section` being malformed.
    func readingRecord<Result>(at address: UInt64, of section: String, _ body: () throws -> Result) throws -> Result {
        do {
            return try body()
        } catch is LegacyImageError {
            throw SwiftMetadataUpgradeError.malformedRecord(section: section, address: address)
        }
    }

    private func integer<Integer: FixedWidthInteger & BitwiseCopyable>(at address: UInt64) throws -> Integer {
        try integer(atFileOffset: fileOffset(of: address, count: MemoryLayout<Integer>.size))
    }

    /// Reads by file offset, for load commands and the tables they place.
    func integer<Integer: FixedWidthInteger & BitwiseCopyable>(atFileOffset fileOffset: Int, as type: Integer.Type = Integer.self) throws -> Integer {
        guard let value = contents.littleEndianInteger(at: fileOffset, as: type) else {
            throw LegacyImageError(problem: .outOfBounds, location: "file offset", address: UInt64(bitPattern: Int64(fileOffset)))
        }
        return value
    }

    /// Reads by file offset, as ``integer(atFileOffset:as:)`` does.
    func bytes(atFileOffset fileOffset: Int, count: Int) throws -> [UInt8] {
        guard fileOffset >= 0, count >= 0, fileOffset <= contents.count, count <= contents.count - fileOffset else {
            throw LegacyImageError(problem: .outOfBounds, location: "file offset", address: UInt64(bitPattern: Int64(fileOffset)))
        }
        return Array(contents[fileOffset ..< fileOffset + count])
    }

    // MARK: - Writing

    // One method per width: with a generic one, a literal would be written as
    // an eight-byte `Int`.

    func setByte(_ value: UInt8, at address: UInt64) throws {
        let fileOffset = try self.fileOffset(of: address)
        contents[fileOffset] = value
    }

    func setUInt16(_ value: UInt16, at address: UInt64) throws {
        try setInteger(value, at: address)
    }

    func setUInt32(_ value: UInt32, at address: UInt64) throws {
        try setInteger(value, at: address)
    }

    func setInt32(_ value: Int32, at address: UInt64) throws {
        try setInteger(value, at: address)
    }

    func setUInt64(_ value: UInt64, at address: UInt64) throws {
        try setInteger(value, at: address)
    }

    func setBytes(_ newBytes: some Collection<UInt8>, at address: UInt64) throws {
        try setBytes(newBytes, atFileOffset: fileOffset(of: address, count: newBytes.count))
    }

    private func setInteger<Integer: FixedWidthInteger & BitwiseCopyable>(_ value: Integer, at address: UInt64) throws {
        try setBytes(withUnsafeBytes(of: value.littleEndian) { Array($0) }, at: address)
    }

    func setUInt32(_ value: UInt32, atFileOffset fileOffset: Int) throws {
        try setBytes(withUnsafeBytes(of: value.littleEndian) { Array($0) }, atFileOffset: fileOffset)
    }

    func setUInt64(_ value: UInt64, atFileOffset fileOffset: Int) throws {
        try setBytes(withUnsafeBytes(of: value.littleEndian) { Array($0) }, atFileOffset: fileOffset)
    }

    func setBytes(_ newBytes: some Collection<UInt8>, atFileOffset fileOffset: Int) throws {
        guard fileOffset >= 0, newBytes.count <= contents.count, fileOffset <= contents.count - newBytes.count else {
            throw LegacyImageError(problem: .outOfBounds, location: "file offset", address: UInt64(bitPattern: Int64(fileOffset)))
        }
        contents.replaceSubrange(fileOffset ..< fileOffset + newBytes.count, with: newBytes)
    }

    // MARK: - Appending

    /// Appends `count` zero bytes and returns their address, a multiple of
    /// `alignment`, which is a power of two.
    func allocate(_ count: Int, alignment: Int = 4) throws -> UInt64 {
        try append(repeatElement(0, count: max(count, 0)), count: count, alignment: alignment)
    }

    /// Appends `newBytes` and returns their address.
    func append(_ newBytes: some Collection<UInt8>, alignment: Int = 4) throws -> UInt64 {
        try append(newBytes, count: newBytes.count, alignment: alignment)
    }

    /// Appends `newBytes`, which are `count`, in one go: a string table has
    /// megabytes.
    private func append(_ newBytes: some Collection<UInt8>, count: Int, alignment: Int) throws -> UInt64 {
        precondition(alignment > 0 && alignment & (alignment - 1) == 0, "an alignment is a power of two")
        let linkEdit = segments[linkEditIndex]
        let end = max(contents.count, firstAppendedFileOffset)
        let alignmentMask = UInt64(alignment - 1)
        let address = (linkEdit.address + UInt64(end - linkEdit.fileOffset) + alignmentMask) & ~alignmentMask
        let start = linkEdit.fileOffset + Int(address - linkEdit.address)
        guard count >= 0, start - firstAppendedFileOffset <= Self.largestAppendedSize, count <= Self.largestAppendedSize - (start - firstAppendedFileOffset) else {
            throw LegacyImageError(problem: .tooMuchAppended, location: linkEdit.name, address: address)
        }
        contents.append(contentsOf: repeatElement(0, count: start - contents.count))
        contents.append(contentsOf: newBytes)
        segments[linkEditIndex].fileSize = contents.count - linkEdit.fileOffset
        return address
    }

    /// Appends the string and its terminator and returns its address.
    func append(_ string: String) throws -> UInt64 {
        try append(Array(string.utf8) + [0])
    }

    // MARK: - Sections

    func section(named name: String) -> Section? {
        sections.first { $0.name == name }
    }

    /// Whether the file has any of what the compiler writes for reflection,
    /// unless told not to: the fields of types and the types conformances have
    /// for associated ones. A file with some of it and no record of either has
    /// nothing to record, one with none may. The names both refer to are no
    /// sign: Swift 4.2 has those of constraints and extended types among them.
    /// `sectionPrefix` is what the names of its sections begin with.
    func hasReflectionMetadata(sectionPrefix: String) -> Bool {
        ["fieldmd", "assocty"].contains { section(named: sectionPrefix + $0) != nil }
    }

    /// The addresses of the records of a section that is one array of them;
    /// none when the file has no such section.
    func recordAddresses(inSection name: String, stride recordSize: Int) throws -> StrideTo<UInt64> {
        guard let section = self.section(named: name), section.size > 0 else {
            return stride(from: 0, to: 0, by: 1)
        }
        guard let size = Int(exactly: section.size) else {
            throw LegacyImageError(problem: .outOfBounds, location: name, address: section.address)
        }
        return try readingRecord(at: section.address, of: name) {
            try uncountedRecordAddresses(at: section.address, count: size / recordSize, stride: recordSize)
        }
    }

    /// Renames the first section called `name`; its contents stay.
    func renameSection(_ name: String, to newName: String) throws {
        let index = try sectionIndex(of: name)
        let nameFieldSize = 16
        let nameBytes = Array(newName.utf8)
        guard nameBytes.count <= nameFieldSize else {
            throw LegacyImageError(problem: .invalidSection, location: newName, address: sections[index].address)
        }
        try setBytes(nameBytes + repeatElement(0, count: nameFieldSize - nameBytes.count), atFileOffset: sections[index].headerFileOffset)
        sections[index].name = newName
    }

    /// Makes the section header `name` stand for the `size` bytes at `address`,
    /// which may be appended data.
    ///
    /// Readers check the alignment: a list of 4-byte records needs 4.
    func moveSection(_ name: String, to address: UInt64, size: Int, alignment: Int = 4) throws {
        precondition(alignment > 0 && alignment & (alignment - 1) == 0, "an alignment is a power of two")
        let index = try sectionIndex(of: name)
        guard let fileOffset = try UInt32(exactly: self.fileOffset(of: address, count: size)) else {
            throw outOfBounds(address)
        }
        // Plain contents: a header borrowed from a section of strings would
        // otherwise have the records read as strings.
        let sectionTypeMask: UInt32 = 0xFF
        let flags = sections[index].flags & ~sectionTypeMask
        let header = sections[index].headerFileOffset
        try setUInt64(address, atFileOffset: header + 32)
        try setUInt64(UInt64(size), atFileOffset: header + 40)
        try setUInt32(fileOffset, atFileOffset: header + 48)
        try setUInt32(UInt32(alignment.trailingZeroBitCount), atFileOffset: header + 52)
        try setUInt32(flags, atFileOffset: header + 64)
        sections[index].address = address
        sections[index].size = UInt64(size)
        sections[index].fileOffset = fileOffset
        sections[index].flags = flags
    }

    /// Makes a section called `name` of the `size` bytes at `address`, a list
    /// of 4-byte records: out of the one called `oldName`, or, when the file
    /// has none, out of one that is of no use to whoever reads metadata.
    ///
    /// A header cannot be added: nothing says that there is room for one. The
    /// ones that are taken are about how functions are unwound, and every image
    /// with code has them.
    func placeSection(_ name: String, insteadOf oldName: String, at address: UInt64, size: Int) throws {
        let unusedNames = ["__unwind_info", "__eh_frame", "__gcc_except_tab"]
        guard let sectionName = ([oldName] + unusedNames).first(where: { section(named: $0) != nil }) else {
            throw LegacyImageError(problem: .invalidSection, location: name, address: address)
        }
        try moveSection(sectionName, to: address, size: size)
        try renameSection(sectionName, to: name)
    }

    private func sectionIndex(of name: String) throws -> Int {
        guard let index = sections.firstIndex(where: { $0.name == name }) else {
            throw LegacyImageError(problem: .invalidSection, location: name, address: 0)
        }
        return index
    }

    // MARK: - Finishing

    /// Writes the size `__LINKEDIT` has grown to into its load command.
    func writeLinkEditSize() throws {
        let linkEdit = segments[linkEditIndex]
        let pageMask: UInt64 = 0xFFF
        let memorySize = max(linkEdit.size, (UInt64(linkEdit.fileSize) + pageMask) & ~pageMask)
        try setUInt64(memorySize, atFileOffset: linkEdit.commandFileOffset + 32)
        try setUInt64(UInt64(linkEdit.fileSize), atFileOffset: linkEdit.commandFileOffset + 48)
    }
}

// MARK: - Loading

extension LegacyImage {
    static let headerSize = 32

    private struct Layout {
        var loadCommands: [LoadCommand] = []
        var segments: [Segment] = []
        var sections: [Section] = []
    }

    private static func malformedHeader(atFileOffset fileOffset: Int) -> LegacyImageError {
        LegacyImageError(problem: .malformedHeader, location: "load commands", address: UInt64(fileOffset))
    }

    /// The header and load commands, and how many bytes the file has from the
    /// header on — past the slice, for one of a fat file.
    private static func headerBytes(of machOFile: MachOFile) throws -> (header: [UInt8], sliceSize: Int) {
        try withExtendedLifetime(machOFile) {
            let fileBytes = machOFile.fileBytes
            let sliceStart = machOFile.headerStartOffset
            guard sliceStart >= 0, sliceStart <= fileBytes.count else {
                throw malformedHeader(atFileOffset: 0)
            }
            let slice = fileBytes[sliceStart...]
            let fixedHeader = Array(slice.prefix(headerSize))
            let magicOf64BitFile: UInt32 = 0xFEED_FACF
            guard fixedHeader.littleEndianInteger(at: 0, as: UInt32.self) == magicOf64BitFile,
                  let loadCommandsSize = fixedHeader.littleEndianInteger(at: 20, as: UInt32.self),
                  Int(loadCommandsSize) <= slice.count - headerSize
            else {
                throw malformedHeader(atFileOffset: 0)
            }
            return (Array(slice.prefix(headerSize + Int(loadCommandsSize))), slice.count)
        }
    }

    private static func sliceBytes(of machOFile: MachOFile, count: Int) -> [UInt8] {
        withExtendedLifetime(machOFile) {
            Array(machOFile.fileBytes[machOFile.headerStartOffset...].prefix(count))
        }
    }

    private static func layout(of header: [UInt8], sliceSize: Int) throws -> Layout {
        func field<Integer: FixedWidthInteger & BitwiseCopyable>(_ fileOffset: Int, as type: Integer.Type) throws -> Integer {
            guard let value = header.littleEndianInteger(at: fileOffset, as: type) else {
                throw malformedHeader(atFileOffset: fileOffset)
            }
            return value
        }
        func name(_ fileOffset: Int) -> String {
            String(decoding: header[fileOffset ..< fileOffset + 16].prefix { $0 != 0 }, as: UTF8.self)
        }

        var layout = Layout()
        var commandOffset = headerSize
        let commandCount = try field(16, as: UInt32.self)
        for _ in 0 ..< commandCount {
            let command = try field(commandOffset, as: UInt32.self)
            let commandSize = Int(try field(commandOffset + 4, as: UInt32.self))
            guard commandSize >= 8, commandSize <= header.count - commandOffset else {
                throw malformedHeader(atFileOffset: commandOffset)
            }
            layout.loadCommands.append(LoadCommand(command: command, fileOffset: commandOffset, size: commandSize))
            if command == LoadCommand.segment64 {
                let segmentCommandSize = 72
                let sectionHeaderSize = 80
                let sectionCount = Int(try field(commandOffset + 64, as: UInt32.self))
                guard commandSize >= segmentCommandSize, sectionCount <= (commandSize - segmentCommandSize) / sectionHeaderSize else {
                    throw malformedHeader(atFileOffset: commandOffset)
                }
                let segmentName = name(commandOffset + 8)
                let address = try field(commandOffset + 24, as: UInt64.self)
                let size = try field(commandOffset + 32, as: UInt64.self)
                let fileOffset = try field(commandOffset + 40, as: UInt64.self)
                let fileSize = try field(commandOffset + 48, as: UInt64.self)
                guard address <= highestAddress, size <= highestAddress - address, fileSize <= size,
                      fileOffset <= UInt64(sliceSize), fileSize <= UInt64(sliceSize) - fileOffset
                else {
                    throw LegacyImageError(problem: .malformedHeader, location: segmentName, address: address)
                }
                layout.segments.append(Segment(
                    name: segmentName,
                    address: address,
                    size: size,
                    fileOffset: Int(fileOffset),
                    fileSize: Int(fileSize),
                    commandFileOffset: commandOffset
                ))
                for sectionIndex in 0 ..< sectionCount {
                    let sectionHeader = commandOffset + segmentCommandSize + sectionHeaderSize * sectionIndex
                    layout.sections.append(Section(
                        name: name(sectionHeader),
                        segmentName: name(sectionHeader + 16),
                        address: try field(sectionHeader + 32, as: UInt64.self),
                        size: try field(sectionHeader + 40, as: UInt64.self),
                        fileOffset: try field(sectionHeader + 48, as: UInt32.self),
                        flags: try field(sectionHeader + 64, as: UInt32.self),
                        headerFileOffset: sectionHeader
                    ))
                }
            }
            commandOffset += commandSize
        }
        return layout
    }

    /// Where appended data starts in the file: right after its end, or further
    /// on when the numbers there are also addresses of zero-filled variables.
    ///
    /// In a library linked at zero, `__LINKEDIT` follows `__DATA` in the file at
    /// the very offsets that are the addresses of `__DATA`'s zero-filled part.
    /// MachOKitExtensions takes such an offset for the variable
    /// (`SegmentAddressMap.address(forOffset:)`), since nothing normally leads
    /// into `__LINKEDIT`. The appended records do, and would have every relative
    /// reference in them counted from the wrong place.
    private static func appendedFileOffset(after fileEnd: Int, segments: [Segment]) throws -> Int {
        func aligned(_ offset: UInt64) -> UInt64 {
            (offset + 15) & ~15
        }
        let zeroFilledRanges = segments
            .filter { $0.name != "__PAGEZERO" && $0.name != "__LINKEDIT" }
            .map { segment in (segment: segment, start: segment.address + UInt64(segment.fileSize), end: segment.address + segment.size) }
            .filter { $0.start < $0.end }
            .sorted { $0.start < $1.start }
        var offset = aligned(UInt64(fileEnd))
        for range in zeroFilledRanges where range.end > offset && range.start < offset + UInt64(largestAppendedSize) {
            offset = aligned(range.end)
            guard offset - UInt64(fileEnd) <= UInt64(largestAppendedSize) else {
                throw LegacyImageError(problem: .malformedHeader, location: range.segment.name, address: range.segment.address)
            }
        }
        return Int(offset)
    }
}

extension [UInt8] {
    /// The integer stored little-endian at `offset`, or `nil` when the bytes
    /// end before it does.
    func littleEndianInteger<Integer: FixedWidthInteger & BitwiseCopyable>(at offset: Int, as type: Integer.Type) -> Integer? {
        let size = MemoryLayout<Integer>.size
        guard offset >= 0, count >= size, offset <= count - size else { return nil }
        return withUnsafeBytes { bytes in
            Integer(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: Integer.self))
        }
    }
}
