import Foundation
import MachOFoundation
@testable import MachOSwiftSection

extension ABIRecordWalker {
    /// The `.multiPayloadEnums` family: every `__swift5_mpenum` record.
    func walkMultiPayloadEnums() -> [ABIRecord] {
        describeEach({ try machO.swift.multiPayloadEnumDescriptors }, describe)
    }
}
