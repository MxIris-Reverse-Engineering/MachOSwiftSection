import Foundation
import MachOFoundation
@testable import MachOSwiftSection

extension ABIRecordWalker {
    /// A context descriptor as the image lists it: what kind it is, its
    /// parent, the members every context descriptor shares, and the record
    /// of its own kind as a child.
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
            record.value("hasNamedContextDescriptor") { wrapper.namedContextDescriptor != nil }
            record.value("hasTypeContextDescriptor") { wrapper.typeContextDescriptor != nil }
            record.value("resolvesAgainAtItsOffset") {
                let resolvedAgain: ContextDescriptorWrapper = try ContextDescriptorWrapper.resolve(at: context.addressFromOffset(wrapper.contextDescriptor.offset), in: context)
                return resolvedAgain.contextDescriptor.offset == wrapper.contextDescriptor.offset
            }
            record.child { describeContextDescriptorProtocol(wrapper.contextDescriptor) }
            record.child {
                if let typeContextDescriptorWrapper = wrapper.typeContextDescriptorWrapper {
                    return describe(typeContextDescriptorWrapper)
                }
                if let protocolDescriptor = wrapper.protocolDescriptor {
                    return describe(protocolDescriptor)
                }
                if let extensionContextDescriptor = wrapper.extensionContextDescriptor {
                    return describe(extensionContextDescriptor)
                }
                if let moduleContextDescriptor = wrapper.moduleContextDescriptor {
                    return describe(moduleContextDescriptor)
                }
                if let anonymousContextDescriptor = wrapper.anonymousContextDescriptor {
                    return describe(anonymousContextDescriptor)
                }
                if let opaqueTypeDescriptor = wrapper.opaqueTypeDescriptor {
                    return describe(opaqueTypeDescriptor)
                }
                return nil
            }
        }
    }
}
