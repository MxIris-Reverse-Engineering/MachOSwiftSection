import Foundation
import MachOFoundation
@testable import MachOSwiftSection

extension ABIRecordWalker {
    /// The members every context descriptor shares (`ContextDescriptorProtocol`).
    func describeContextDescriptorProtocol(_ descriptor: some ContextDescriptorProtocol) -> ABIRecord {
        makeRecord("ContextDescriptorProtocol", at: descriptor.offset) { _ in }
    }

    func describe(_ descriptor: ExtensionContextDescriptor) -> ABIRecord {
        makeRecord("ExtensionContextDescriptor", at: descriptor.offset) { _ in }
    }

    func describe(_ descriptor: ModuleContextDescriptor) -> ABIRecord {
        makeRecord("ModuleContextDescriptor", at: descriptor.offset) { _ in }
    }

    func describe(_ descriptor: AnonymousContextDescriptor) -> ABIRecord {
        makeRecord("AnonymousContextDescriptor", at: descriptor.offset) { _ in }
    }

    func describe(_ descriptor: OpaqueTypeDescriptor) -> ABIRecord {
        makeRecord("OpaqueTypeDescriptor", at: descriptor.offset) { _ in }
    }
}
