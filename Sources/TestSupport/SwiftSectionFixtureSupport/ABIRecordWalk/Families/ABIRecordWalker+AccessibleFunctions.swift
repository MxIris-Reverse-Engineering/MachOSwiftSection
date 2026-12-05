import Foundation
import MachOFoundation
@testable import MachOSwiftSection

extension ABIRecordWalker {
    /// The `.accessibleFunctions` family: every `__swift5_acfuncs` record.
    /// The section's records carry no symbols, so each is named by its place
    /// in the section.
    func walkAccessibleFunctions() -> [ABIRecord] {
        describeEach({ () throws -> [AccessibleFunctionRecord] in
            let functionRecords = try machO.swift.accessibleFunctionRecords
            for functionRecord in functionRecords {
                noteRecordStart(functionRecord.offset, inSection: "__swift5_acfuncs")
            }
            return functionRecords
        }, describe)
    }
}
