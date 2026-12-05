import Foundation
import MachOFoundation
@testable import MachOSwiftSection

extension ABIRecordWalker {
    /// The `.fieldDescriptors` family: every `__swift5_fieldmd` record, each
    /// with its field records.
    func walkFieldDescriptors() -> [ABIRecord] {
        describeEach({ try machO.swift.fieldDescriptors }, describe)
    }
}
