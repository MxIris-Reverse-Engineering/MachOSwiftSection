import Foundation
import MachOFoundation
@testable import MachOSwiftSection

extension ABIRecordWalker {
    /// A context descriptor as the image lists it: what kind it is, its
    /// parent, and the record of its own kind as a child.
    func describe(_ wrapper: ContextDescriptorWrapper) -> ABIRecord {
        makeRecord("ContextDescriptorWrapper", at: wrapper.contextDescriptor.offset) { record in
            record.value("isType") { wrapper.isType }
            record.value("isStruct") { wrapper.isStruct }
            record.value("isEnum") { wrapper.isEnum }
            record.value("isClass") { wrapper.isClass }
            record.value("isProtocol") { wrapper.isProtocol }
            record.value("isExtension") { wrapper.isExtension }
            record.value("isModule") { wrapper.isModule }
            record.value("isAnonymous") { wrapper.isAnonymous }
            record.value("isOpaqueType") { wrapper.isOpaqueType }
            record.field("parent") {
                referenceValue(try wrapper.parent(in: context)) { $0.contextDescriptor.offset }
            }
            record.value("hasGenericContext") { try wrapper.genericContext(in: context) != nil }
            record.child {
                guard let typeContextDescriptorWrapper = wrapper.typeContextDescriptorWrapper else { return nil }
                switch typeContextDescriptorWrapper {
                case .struct(let descriptor):
                    return describe(descriptor)
                default:
                    return nil
                }
            }
        }
    }
}
