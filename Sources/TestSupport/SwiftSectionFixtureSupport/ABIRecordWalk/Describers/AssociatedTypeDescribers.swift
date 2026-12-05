import Foundation
import MachOFoundation
@testable import MachOSwiftSection

extension ABIRecordWalker {
    /// An `__swift5_assocty` descriptor: the conformance it belongs to, named
    /// by the conforming type and the protocol, and the witness of each
    /// associated type, with the `AssociatedType` read from it.
    func describe(_ descriptor: AssociatedTypeDescriptor) -> ABIRecord {
        makeRecord("AssociatedTypeDescriptor", at: descriptor.offset) { record in
            record.position("offset") { descriptor.offset }
            record.layout { descriptor.layout }
            record.value("actualSize") { descriptor.actualSize }
            record.value("conformingTypeName") { describe(try descriptor.conformingTypeName(in: context)) }
            record.value("protocolTypeName") { describe(try descriptor.protocolTypeName(in: context)) }
            record.children { try descriptor.associatedTypeRecords(in: context).map { describe($0) } }
            record.child { describe(try AssociatedType(descriptor: descriptor, in: context)) }
        }
    }

    /// The associated types as read from their descriptor. The names and
    /// records are the descriptor's, so only where they lie is repeated.
    func describe(_ associatedType: AssociatedType) -> ABIRecord {
        makeRecord("AssociatedType", at: associatedType.descriptor.offset) { record in
            record.position("descriptor") { associatedType.descriptor.offset }
            record.value("conformingTypeName") { describe(associatedType.conformingTypeName) }
            record.value("protocolTypeName") { describe(associatedType.protocolTypeName) }
            record.value("records") { associatedType.records.map { ABIRecordValue.position($0.offset) } }
            record.value("readsTheSameFromItsDescriptor") {
                let reread = try AssociatedType(descriptor: associatedType.descriptor, in: context)
                return reread.conformingTypeName == associatedType.conformingTypeName
                    && reread.protocolTypeName == associatedType.protocolTypeName
                    && reread.records.map(\.offset) == associatedType.records.map(\.offset)
            }
        }
    }

    /// One associated type witness: the associated type's name and the type
    /// that satisfies it.
    func describe(_ associatedTypeRecord: AssociatedTypeRecord) -> ABIRecord {
        makeRecord("AssociatedTypeRecord", at: associatedTypeRecord.offset) { record in
            record.position("offset") { associatedTypeRecord.offset }
            record.layout { associatedTypeRecord.layout }
            record.value("name") { try associatedTypeRecord.name(in: context) }
            record.value("substitutedTypeName") { describe(try associatedTypeRecord.substitutedTypeName(in: context)) }
        }
    }
}
