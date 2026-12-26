import Foundation
import MachOFoundation
@testable import MachOSwiftSection

extension ABIRecordWalker {
    /// A property descriptor: a key path component header, and the body the
    /// header announces — a stored field's offset or a computed property's
    /// identifier and accessors.
    func describe(_ descriptor: PropertyDescriptor) -> ABIRecord {
        makeRecord("PropertyDescriptor", at: descriptor.offset) { record in
            record.position("offset") { descriptor.offset }
            record.layout { descriptor.layout }
            record.value("isTrivial") { descriptor.isTrivial }
            record.value("bodySize") { descriptor.bodySize }
            record.value("size") { descriptor.size }
            record.position("bodyOffset") { descriptor.bodyOffset }
            record.value("inlineStoredFieldOffset") { descriptor.inlineStoredFieldOffset.map { describe($0) } }
            record.value("storedFieldOffset") { try descriptor.storedFieldOffset(in: context).map { describe($0) } }
            record.child { describe(descriptor.header) }
            record.child { try descriptor.computedPropertyBody(in: context).map { describe($0) } }
        }
    }

    func describe(_ header: KeyPathComponentHeader) -> ABIRecord {
        makeRecord("KeyPathComponentHeader", at: nil) { record in
            record.bits("rawValue") { header.rawValue }
            record.value("rebuildsFromRawValue") { KeyPathComponentHeader(rawValue: header.rawValue) == header }
            record.bits("rawKind") { header.rawKind }
            record.described("kind") { header.kind }
            record.bits("payload") { header.payload }
            record.value("isTrivialPropertyDescriptor") { header.isTrivialPropertyDescriptor }
            record.value("isEndOfReferencePrefix") { header.isEndOfReferencePrefix }
            record.bits("storedOffsetPayload") { header.storedOffsetPayload }
            record.value("isStoredMutable") { header.isStoredMutable }
            record.described("storedFieldOffsetKind") { header.storedFieldOffsetKind }
            record.value("inlineStoredFieldOffset") { header.inlineStoredFieldOffset }
            record.value("isComputedSettable") { header.isComputedSettable }
            record.value("isComputedMutating") { header.isComputedMutating }
            record.value("hasComputedArguments") { header.hasComputedArguments }
            record.described("computedIdentifierKind") { header.computedIdentifierKind }
            record.described("computedIdentifierResolution") { header.computedIdentifierResolution }
            record.described("optionalComponentKind") { header.optionalComponentKind }
            record.value("propertyDescriptorBodySize") { header.propertyDescriptorBodySize }
            record.value("patternComponentBodySize") { header.patternComponentBodySize }
        }
    }

    func describe(_ storedFieldOffset: KeyPathStoredFieldOffset) -> ABIRecord {
        makeRecord("KeyPathStoredFieldOffset", at: nil) { record in
            record.described("kind") { storedFieldOffset.kind }
            record.value("rawValue") { storedFieldOffset.rawValue }
            record.value("staticFieldOffset") { storedFieldOffset.staticFieldOffset }
        }
    }

    /// A computed property's body: its identifier and its accessors, each
    /// field's place and where it leads.
    func describe(_ body: KeyPathComputedPropertyBody) -> ABIRecord {
        makeRecord("KeyPathComputedPropertyBody", at: body.offset) { record in
            record.position("offset") { body.offset }
            record.bits("header") { body.header.rawValue }
            // A pointer identifier is a relative offset from its own field,
            // spelled as the position it leads to; a stored-property or
            // vtable identifier is an offset into the type, kept as a number.
            record.field("rawIdentifier") {
                switch body.header.computedIdentifierKind {
                case .pointer:
                    return .position(body.identifierFieldOffset + Int(body.rawIdentifier))
                case .storedPropertyOffset,
                     .vtableOffset:
                    return .signed(Int64(body.rawIdentifier))
                }
            }
            record.value("hasGetter") { body.getter.isValid }
            record.value("hasSetter") { body.setter != nil }
            record.position("identifierFieldOffset") { body.identifierFieldOffset }
            record.position("getterFieldOffset") { body.getterFieldOffset }
            record.position("setterFieldOffset") { body.setterFieldOffset }
            record.position("identifierOffset") { body.identifierOffset }
            record.position("getterOffset") { body.getterOffset }
            record.position("setterOffset") { body.setterOffset }
            record.position("identifierAddress") { try body.identifierAddress(in: context) }
            record.position("getterAddress") { try body.getterAddress(in: context) }
            record.position("setterAddress") { try body.setterAddress(in: context) }
        }
    }
}
