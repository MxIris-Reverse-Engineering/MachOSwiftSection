import Foundation
import MachOFoundation
import MachOKit
@testable import MachOSwiftSection

extension ABIRecordWalker {
    /// The `.protocols` family: every protocol descriptor the image lists in
    /// `__swift5_protos`, each with the `Protocol` read from it and the
    /// section entry that points at it.
    func walkProtocols() -> [ABIRecord] {
        describeEach({ () throws -> [(record: ProtocolRecord, descriptor: ProtocolDescriptor)] in
            let protocolRecords = try sectionProtocolRecords()
            let descriptors = try machO.swift.protocolDescriptors
            guard protocolRecords.count == descriptors.count else {
                throw RecordSectionWalkError.listCountMismatch(
                    section: "__swift5_protos",
                    entryCount: protocolRecords.count,
                    listCount: descriptors.count
                )
            }
            return Array(zip(protocolRecords, descriptors)).map { (record: $0.0, descriptor: $0.1) }
        }) { entry in
            var root = describe(entry.descriptor)
            root.children.append(describe(entry.record))
            return root
        }
    }

    /// The `__swift5_protos` entries, in section order, each noted as a
    /// record start of the section.
    private func sectionProtocolRecords() throws -> [ProtocolRecord] {
        let bounds = try recordSectionBounds(named: "__swift5_protos")
        let protocolRecords: [ProtocolRecord] = try context.readWrapperElements(
            at: try context.addressFromOffset(bounds.offset),
            numberOfElements: bounds.size / MemoryLayout<ProtocolRecord.Layout>.size
        )
        for protocolRecord in protocolRecords {
            noteRecordStart(protocolRecord.offset, inSection: "__swift5_protos")
        }
        return protocolRecords
    }

    /// Where a section lies in the image and how long it is, for walking the
    /// sections whose entries the ABI layer only offers resolved (the
    /// `__swift5_protos` and `__swift5_proto` pointer lists).
    func recordSectionBounds(named sectionName: String) throws -> (offset: Int, size: Int) {
        guard let section = machO.sections.first(where: { $0.sectionName == sectionName }) else {
            throw RecordSectionWalkError.sectionNotFound(section: sectionName)
        }
        return (section.offset, section.size)
    }
}

/// Why a family that pairs a section's entries with the ABI layer's list of
/// what they point at could not be walked.
enum RecordSectionWalkError: Error, CustomStringConvertible {
    case sectionNotFound(section: String)
    case listCountMismatch(section: String, entryCount: Int, listCount: Int)

    var description: String {
        switch self {
        case .sectionNotFound(let section):
            return "the image has no \(section) section"
        case .listCountMismatch(let section, let entryCount, let listCount):
            return "\(section) holds \(entryCount) entries but the ABI layer listed \(listCount) records from it"
        }
    }
}
