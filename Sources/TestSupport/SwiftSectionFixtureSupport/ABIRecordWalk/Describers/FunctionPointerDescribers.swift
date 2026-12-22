import Foundation
import MachOFoundation
@testable import MachOSwiftSection

extension ABIRecordWalker {
    /// An async function pointer record: the function's entry point and the
    /// size of the async context a caller allocates for it.
    func describe(_ functionPointer: AsyncFunctionPointer) -> ABIRecord {
        makeRecord("AsyncFunctionPointer", at: functionPointer.offset) { record in
            record.position("offset") { functionPointer.offset }
            record.layout { functionPointer.layout }
            record.position("functionAddress") { try functionPointer.functionAddress(in: context) }
        }
    }
}
