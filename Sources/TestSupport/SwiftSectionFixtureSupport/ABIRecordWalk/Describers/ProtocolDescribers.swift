import Foundation
import MachOFoundation
@testable import MachOSwiftSection

extension ABIRecordWalker {
    func describe(_ descriptor: ProtocolDescriptor) -> ABIRecord {
        makeRecord("ProtocolDescriptor", at: descriptor.offset) { _ in }
    }
}
