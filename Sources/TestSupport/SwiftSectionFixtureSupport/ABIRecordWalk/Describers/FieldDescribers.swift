import Foundation
import MachOFoundation
@testable import MachOSwiftSection

extension ABIRecordWalker {
    func describe(_ descriptor: FieldDescriptor) -> ABIRecord {
        makeRecord("FieldDescriptor", at: descriptor.offset) { _ in }
    }
}
