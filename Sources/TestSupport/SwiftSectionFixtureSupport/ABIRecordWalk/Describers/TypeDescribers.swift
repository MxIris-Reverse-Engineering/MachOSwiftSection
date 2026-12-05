import Foundation
import MachOFoundation
@testable import MachOSwiftSection

extension ABIRecordWalker {
    /// A struct, enum or class descriptor, by its own kind.
    func describe(_ wrapper: TypeContextDescriptorWrapper) -> ABIRecord {
        switch wrapper {
        case .struct(let descriptor):
            return describe(descriptor)
        case .enum(let descriptor):
            return makeRecord("EnumDescriptor", at: descriptor.offset) { _ in }
        case .class(let descriptor):
            return makeRecord("ClassDescriptor", at: descriptor.offset) { _ in }
        }
    }

    func describe(_ descriptor: StructDescriptor) -> ABIRecord {
        makeRecord("StructDescriptor", at: descriptor.offset) { record in
            record.position("offset") { descriptor.offset }
            record.layout { descriptor.layout }
        }
    }
}
