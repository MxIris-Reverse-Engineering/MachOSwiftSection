import MachOBase

/// The records of `__swift4_protos` or `__swift4_proto`: a relative reference
/// to a descriptor of the image each. The Swift 5 lists are the same.
struct Swift4_2DescriptorList {
    private static let recordSize = MemoryLayout<RelativeIndirectableRawPointer>.size

    let section: String
    /// The descriptors, each once, in the order of the list. Every object file
    /// using what the importer made up for a C declaration lists the one
    /// conformance the linker kept of it.
    let addresses: [UInt64]

    private let image: LegacyImage

    init(section: String, image: LegacyImage, skippedRecords: SkippedRecordList) throws {
        self.section = section
        self.image = image
        var addresses: [UInt64] = []
        var knownAddresses: Set<UInt64> = []
        for recordAddress in try image.recordAddresses(inSection: section, stride: Self.recordSize) {
            // Null records are what an incremental linker leaves.
            guard let address = skippedRecords.reading(section: section, address: recordAddress, { try Self.descriptorAddress(at: recordAddress, in: image) }) ?? nil,
                  knownAddresses.insert(address).inserted
            else { continue }
            addresses.append(address)
        }
        self.addresses = addresses
    }

    private static func descriptorAddress(at address: UInt64, in image: LegacyImage) throws -> UInt64? {
        let pointer: RelativeIndirectableRawPointer = try image.context.readElement(at: Int(address))
        guard let target = try image.context.targetAddress(of: pointer, at: address) else { return nil }
        guard target.isMultiple(of: 4) else {
            throw UnreadableRecordError(reason: "it leads to \(target.hexadecimalDescription), which is not aligned")
        }
        guard pointer.isIndirect else { return target }
        guard case .address(let descriptorAddress) = try image.pointerSlot(at: target) else {
            throw UnreadableRecordError(reason: "it leads to no descriptor of this file")
        }
        return descriptorAddress
    }

    /// Writes the list over the old one, which is at least as long.
    /// `newAddresses` has no address for a descriptor that cannot be read.
    func write(newAddresses: [UInt64: UInt64]) throws {
        guard let listSection = image.section(named: section), listSection.size > 0 else { return }
        var size = 0
        for newAddress in addresses.compactMap({ newAddresses[$0] }) {
            try image.setRelativeReference(at: listSection.address + UInt64(size), to: newAddress)
            size += Self.recordSize
        }
        try image.moveSection(section, to: listSection.address, size: size)
    }
}
