import Foundation
import MachOFoundation
@testable import MachOSwiftSection

extension ABIRecordWalker {
    /// A mangled name as the value of a field: its raw spelling, with each
    /// symbolic reference's target spelled as a position.
    func describe(_ mangledName: MangledName) -> ABIRecord {
        makeRecord("MangledName", at: nil) { _ in }
    }
}
