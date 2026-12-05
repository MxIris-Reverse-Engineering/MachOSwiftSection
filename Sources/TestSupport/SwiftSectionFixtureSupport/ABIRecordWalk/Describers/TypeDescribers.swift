import Foundation
import MachOFoundation
@testable import MachOSwiftSection

extension ABIRecordWalker {
    func describe(_ descriptor: StructDescriptor) -> ABIRecord {
        makeRecord("StructDescriptor", at: descriptor.offset) { record in
            record.position("offset") { descriptor.offset }
            record.layout { descriptor.layout }
        }
    }
}
