import MachOBase
import MachOKit

extension LegacyImage {
    /// Where a 32-bit relative reference leads.
    struct RelativeReference: Equatable {
        /// The low bit of a reference that leads to a pointer slot holding the
        /// target's address, rather than to the target.
        static let indirectFlag: UInt32 = 1

        let target: UInt64
        /// The low bits the reference uses for something else.
        let flags: UInt32

        var isIndirect: Bool {
            flags & Self.indirectFlag != 0
        }
    }

    /// What dyld puts in an eight-byte pointer slot.
    enum PointerSlot: Equatable {
        case null
        /// An unslid address in this image.
        case address(UInt64)
        /// A symbol of another image.
        case symbol(String)
    }

    // MARK: - Relative references

    /// The relative reference at `address`, or `nil` when it is null.
    /// `flagMask` covers the low bits that are flags and no distance.
    ///
    /// Throws when it leads out of the image.
    func relativeReference(at address: UInt64, flagMask: UInt32 = 0) throws -> RelativeReference? {
        let stored = try uint32(at: address)
        guard stored != 0 else { return nil }
        let distance = Int64(Int32(bitPattern: stored & ~flagMask))
        let target = address &+ UInt64(bitPattern: distance)
        guard contains(target) else {
            throw outOfBounds(target)
        }
        return RelativeReference(target: target, flags: stored & flagMask)
    }

    /// The target of the relative reference at `address`, whatever its flags
    /// say, or `nil` when it is null.
    func relativeTarget(at address: UInt64, flagMask: UInt32 = 0) throws -> UInt64? {
        try relativeReference(at: address, flagMask: flagMask)?.target
    }

    /// Makes the relative reference at `address` lead to `target`, or null.
    ///
    /// `flags` go into its low bits. `flagMask` covers every bit the reader
    /// takes for a flag, set here or not: a distance that needs one of them
    /// throws, as does one that 32 bits do not span.
    func setRelativeReference(at address: UInt64, to target: UInt64?, flags: UInt32 = 0, flagMask: UInt32 = 0) throws {
        guard let target else {
            try setUInt32(0, at: address)
            return
        }
        let reservedBits = flags | flagMask
        guard let distance = Int32(exactly: Int64(bitPattern: target &- address)) else {
            throw LegacyImageError(problem: .unreachableTarget, location: locationName(of: address), address: address)
        }
        let stored = UInt32(bitPattern: distance)
        // All zero bits would read as null.
        guard stored & reservedBits == 0, stored | flags != 0 else {
            throw LegacyImageError(problem: .unreachableTarget, location: locationName(of: address), address: address)
        }
        try setUInt32(stored | flags, at: address)
    }

    // MARK: - Pointer slots

    /// The name of the symbol dyld binds into the slot at `address`, or `nil`
    /// when nothing is bound there. `LC_DYLD_INFO` says so, whatever is stored
    /// in the slot.
    func boundSymbolName(at address: UInt64) -> String? {
        guard !isAppended(address), let fileOffset = try? self.fileOffset(of: address, count: MemoryLayout<UInt64>.size) else {
            return nil
        }
        return machOFile.resolveBind(fileOffset: fileOffset)
    }

    /// The names with the prefix among those of the symbols dyld binds from
    /// other images when it loads this one, in the order of `LC_DYLD_INFO`.
    /// Empty for a file that is not all there.
    func boundSymbolNames(withPrefix prefix: String) -> [String] {
        // Where `dyld_info_command` has the place and the size of these.
        // MachOKit does not check that the file has it.
        let offsetField = 16
        let sizeField = 20
        let dyldInfoCommands = loadCommands.filter { [LoadCommand.dyldInfo, LoadCommand.dyldInfoOnly].contains($0.command) }
        let isInFile = dyldInfoCommands.allSatisfy { command in
            guard let offset = try? integer(atFileOffset: command.fileOffset + offsetField, as: UInt32.self),
                  let size = try? integer(atFileOffset: command.fileOffset + sizeField, as: UInt32.self)
            else { return false }
            return UInt64(offset) + UInt64(size) <= UInt64(originalSize)
        }
        guard isInFile, let bindOperations = machOFile.bindOperations else { return [] }
        return bindOperations.compactMap { operation in
            guard case .set_symbol_trailing_flags_imm(flags: _, symbol: let symbolName) = operation, symbolName.hasPrefix(prefix) else { return nil }
            return symbolName
        }
    }

    /// Whether dyld slides the slot at `address`: whether the eight bytes
    /// there are a pointer into this image. A slot that stored null in the
    /// file as opened is none.
    func isRebased(at address: UInt64) -> Bool {
        guard !isAppended(address), let fileOffset = try? self.fileOffset(of: address, count: MemoryLayout<UInt64>.size) else {
            return false
        }
        return machOFile.resolveRebase(fileOffset: fileOffset) != nil
    }

    /// What the slot at `address` holds once the image is loaded, with
    /// addresses unslid, taking in what was written here. Throws when the
    /// stored address lies outside the image.
    ///
    /// Reads the stored address as it is, which a file from before chained
    /// fixups holds; every file with one of the old layouts is one. A slot dyld
    /// both slides and binds is a weak symbol this image defines too, and
    /// answers with that definition.
    func pointerSlot(at address: UInt64) throws -> PointerSlot {
        if let symbolName = boundSymbolName(at: address), !isRebased(at: address) {
            return .symbol(symbolName)
        }
        let target = try uint64(at: address)
        guard target != 0 else { return .null }
        guard contains(target) else {
            throw outOfBounds(target)
        }
        return .address(target)
    }
}
