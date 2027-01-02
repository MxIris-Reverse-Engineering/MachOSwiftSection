import MachOBase
import MachOKit
import MachOSwiftSection

/// The records of `__swift4_types`: a reference to a type's descriptor each,
/// with the kind of reference in the low bits. The Swift 5 list is the same.
struct Swift4_2TypeList {
    private enum Entry {
        case context(UInt64)
        /// The slot of another image's descriptor.
        case externalSlot(UInt64)
    }

    static let section = "__swift4_types"

    private let image: LegacyImage
    private let entries: [Entry]

    /// Reads the list. Every object file using a type imported from C lists
    /// the one descriptor the linker kept of it, which is taken once.
    init(image: LegacyImage, skippedRecords: SkippedRecordList) throws {
        self.image = image
        var entries: [Entry] = []
        var knownContexts: Set<UInt64> = []
        for address in try image.recordAddresses(inSection: Self.section, stride: TypeMetadataRecord.layoutSize) {
            // Null records are what an incremental linker leaves.
            guard let entry = skippedRecords.reading(section: Self.section, address: address, { try Self.entry(at: address, in: image) }) ?? nil else { continue }
            if case .context(let context) = entry, !knownContexts.insert(context).inserted { continue }
            entries.append(entry)
        }
        self.entries = entries
    }

    private static func entry(at address: UInt64, in image: LegacyImage) throws -> Entry? {
        let record: TypeMetadataRecord = try image.record(at: address)
        guard let target = try record.targetAddress(of: \.nominalTypeDescriptor, in: image.context) else { return nil }
        guard target.isMultiple(of: 4) else {
            throw UnreadableRecordError(reason: "it leads to \(target.hexadecimalDescription), which is not aligned")
        }
        switch record.typeKind {
        case .directTypeDescriptor:
            return .context(target)
        case .indirectTypeDescriptor:
            return switch try image.pointerSlot(at: target) {
            case .address(let context): .context(context)
            case .symbol: .externalSlot(target)
            case .null: nil
            }
        case .directObjCClassName, .indirectObjCClass:
            throw UnreadableRecordError(reason: "\(record.typeKind.rawValue) is no kind of reference to a type")
        }
    }

    func addContexts(to graph: Swift4_2ContextGraph) {
        for case .context(let context) in entries {
            graph.add(context, foundThrough: Self.section)
        }
    }

    /// Writes the list over the old one, which is at least as long.
    /// `newAddresses` has no address for a type that cannot be read.
    func write(newAddresses: [UInt64: UInt64]) throws {
        guard let section = image.section(named: Self.section), section.size > 0 else { return }
        let recordSize = TypeMetadataRecord.layoutSize
        let kindMask: UInt32 = 0b11
        var size = 0
        for entry in entries {
            let reference: EmittedReference
            switch entry {
            case .context(let context):
                guard let newAddress = newAddresses[context] else { continue }
                reference = .direct(newAddress)
            case .externalSlot(let slot):
                reference = .indirect(throughSlotAt: slot)
            }
            let kind: TypeReferenceKind = reference.isIndirect ? .indirectTypeDescriptor : .directTypeDescriptor
            try image.setRelativeReference(at: section.address + UInt64(size), to: reference.target, flags: UInt32(kind.rawValue), flagMask: kindMask)
            size += recordSize
        }
        try image.moveSection(Self.section, to: section.address, size: size)
    }
}
