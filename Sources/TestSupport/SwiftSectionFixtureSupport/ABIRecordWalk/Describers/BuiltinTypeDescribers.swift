import Foundation
import MachOFoundation
import BinaryParseSupport
@testable import MachOSwiftSection

extension ABIRecordWalker {
    /// A `__swift5_builtin` record — the size, alignment and extra
    /// inhabitants of a type the reflection metadata treats as opaque — with
    /// the ``BuiltinType`` built from it.
    func describe(_ descriptor: BuiltinTypeDescriptor) -> ABIRecord {
        noteRecordStart(descriptor.offset, inSection: "__swift5_builtin")
        return makeRecord("BuiltinTypeDescriptor", at: descriptor.offset) { record in
            record.position("offset") { descriptor.offset }
            record.value("layout.size") { descriptor.layout.size }
            record.bits("layout.alignmentAndFlags") { descriptor.layout.alignmentAndFlags }
            record.value("layout.stride") { descriptor.layout.stride }
            record.value("layout.numExtraInhabitants") { descriptor.layout.numExtraInhabitants }
            record.value("alignment") { descriptor.alignment }
            record.value("isBitwiseTakable") { descriptor.isBitwiseTakable }
            record.value("hasMangledName") { descriptor.hasMangledName }
            record.value("typeName") { try descriptor.typeName(in: context).map { describe($0) } }
            record.child { describe(try BuiltinType(descriptor: descriptor, in: context)) }
        }
    }

    func describe(_ builtinType: BuiltinType) -> ABIRecord {
        makeRecord("BuiltinType", at: builtinType.descriptor.offset) { record in
            record.position("descriptor") { builtinType.descriptor.offset }
            record.value("typeNameIsTheDescriptors") {
                try builtinType.typeName == builtinType.descriptor.typeName(in: context)
            }
            record.value("initializedAgainIsEqual") {
                try BuiltinType(descriptor: builtinType.descriptor, in: context).typeName == builtinType.typeName
            }
        }
    }
}
