import Foundation
import MachOFoundation
@testable import MachOSwiftSection

extension ABIRecordWalker {
    /// The `.protocolConformances` family: every conformance descriptor the
    /// image lists in `__swift5_proto`, each with the list entry pointing at
    /// it and the `ProtocolConformance` read from it.
    func walkProtocolConformances() -> [ABIRecord] {
        describeEach({ () throws -> [(entryOffset: Int, descriptor: ProtocolConformanceDescriptor)] in
            let bounds = try recordSectionBounds(named: "__swift5_proto")
            let entrySize = MemoryLayout<RelativeOffset>.size
            let descriptors = try machO.swift.protocolConformanceDescriptors
            guard bounds.size / entrySize == descriptors.count else {
                throw RecordSectionWalkError.listCountMismatch(
                    section: "__swift5_proto",
                    entryCount: bounds.size / entrySize,
                    listCount: descriptors.count
                )
            }
            return descriptors.enumerated().map { index, descriptor in
                let entryOffset = bounds.offset + index * entrySize
                noteRecordStart(entryOffset, inSection: "__swift5_proto")
                return (entryOffset: entryOffset, descriptor: descriptor)
            }
        }) { entry in
            var root = describe(entry.descriptor)
            root.fields.insert(ABIRecordField(name: "listEntry", value: .position(entry.entryOffset)), at: 0)
            return root
        }
    }
}
