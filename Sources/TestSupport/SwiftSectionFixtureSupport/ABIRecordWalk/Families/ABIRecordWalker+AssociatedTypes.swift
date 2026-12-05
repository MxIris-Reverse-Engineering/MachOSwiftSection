import Foundation
import MachOFoundation
@testable import MachOSwiftSection

extension ABIRecordWalker {
    /// The `.associatedTypes` family: every `__swift5_assocty` descriptor,
    /// each with its witnesses and the `AssociatedType` read from it.
    func walkAssociatedTypes() -> [ABIRecord] {
        describeEach({ () throws -> [AssociatedTypeDescriptor] in
            let descriptors = try machO.swift.associatedTypeDescriptors
            for descriptor in descriptors {
                noteRecordStart(descriptor.offset, inSection: "__swift5_assocty")
            }
            return descriptors
        }, describe)
    }
}
