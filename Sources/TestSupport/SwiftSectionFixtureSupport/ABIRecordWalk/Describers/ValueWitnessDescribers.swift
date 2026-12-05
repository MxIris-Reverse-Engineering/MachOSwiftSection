import Foundation
import MachOKit
import MachOFoundation
@testable import MachOSwiftSection

extension ABIRecordWalker {
    /// A value witness table: where it and each witness lie — a position in
    /// the fixture, or outside it for the Swift runtime's shared tables —
    /// and the type's size, stride, flags and extra inhabitants.
    func describe(_ valueWitnessTable: ValueWitnessTable) -> ABIRecord {
        makeRecord("ValueWitnessTable", at: nil) { record in
            record.field("offset") { runtimePlace(ofOffset: valueWitnessTable.offset) }
            record.field("layout.initializeBufferWithCopyOfBuffer") { runtimePlace(ofAddress: valueWitnessTable.layout.initializeBufferWithCopyOfBuffer) }
            record.field("layout.destroy") { runtimePlace(ofAddress: valueWitnessTable.layout.destroy) }
            record.field("layout.initializeWithCopy") { runtimePlace(ofAddress: valueWitnessTable.layout.initializeWithCopy) }
            record.field("layout.assignWithCopy") { runtimePlace(ofAddress: valueWitnessTable.layout.assignWithCopy) }
            record.field("layout.initializeWithTake") { runtimePlace(ofAddress: valueWitnessTable.layout.initializeWithTake) }
            record.field("layout.assignWithTake") { runtimePlace(ofAddress: valueWitnessTable.layout.assignWithTake) }
            record.field("layout.getEnumTagSinglePayload") { runtimePlace(ofAddress: valueWitnessTable.layout.getEnumTagSinglePayload) }
            record.field("layout.storeEnumTagSinglePayload") { runtimePlace(ofAddress: valueWitnessTable.layout.storeEnumTagSinglePayload) }
            record.value("layout.size") { valueWitnessTable.layout.size }
            record.value("layout.stride") { valueWitnessTable.layout.stride }
            record.value("layout.numExtraInhabitants") { valueWitnessTable.layout.numExtraInhabitants }
            record.child { describe(valueWitnessTable.layout.flags) }
            record.child { describe(valueWitnessTable.typeLayout) }
        }
    }

    func describe(_ flags: ValueWitnessFlags) -> ABIRecord {
        makeRecord("ValueWitnessFlags", at: nil) { record in
            record.bits("rawValue") { flags.rawValue }
            record.value("alignmentMask") { flags.alignmentMask }
            record.value("alignment") { flags.alignment }
            record.value("isPOD") { flags.isPOD }
            record.value("isInlineStorage") { flags.isInlineStorage }
            record.value("isBitwiseTakable") { flags.isBitwiseTakable }
            record.value("isBitwiseBorrowable") { flags.isBitwiseBorrowable }
            record.value("isCopyable") { flags.isCopyable }
            record.value("isAddressableForDependencies") { flags.isAddressableForDependencies }
            record.value("hasEnumWitnesses") { flags.hasEnumWitnesses }
            record.value("isIncomplete") { flags.isIncomplete }
            record.value("contains") {
                let options: [(name: String, option: ValueWitnessFlags)] = [
                    ("isNonPOD", ValueWitnessFlags.isNonPOD),
                    ("isNonInline", ValueWitnessFlags.isNonInline),
                    ("hasSpareBits", ValueWitnessFlags.hasSpareBits),
                    ("isNonBitwiseTakable", ValueWitnessFlags.isNonBitwiseTakable),
                    ("hasEnumWitnesses", ValueWitnessFlags.hasEnumWitnesses),
                    ("inComplete", ValueWitnessFlags.inComplete),
                    ("isNonCopyable", ValueWitnessFlags.isNonCopyable),
                    ("isNonBitwiseBorrowable", ValueWitnessFlags.isNonBitwiseBorrowable),
                    ("isAddressableForDependencies", ValueWitnessFlags.isAddressableForDependencies),
                ]
                return options.filter { flags.contains($0.option) }.map(\.name)
            }
            record.value("alignmentMaskFromTheStaticMask") { flags.rawValue & ValueWitnessFlags.alignmentMask }
            record.value("extraInhabitantLimit") { ValueWitnessFlags.maxNumExtraInhabitants }
            record.value("rebuiltFromItsRawValue") { ValueWitnessFlags(rawValue: flags.rawValue) == flags }
        }
    }

    func describe(_ typeLayout: TypeLayout) -> ABIRecord {
        makeRecord("TypeLayout", at: nil) { record in
            record.value("size") { typeLayout.size }
            record.value("stride") { typeLayout.stride }
            record.bits("flags") { typeLayout.flags.rawValue }
            record.value("extraInhabitantCount") { typeLayout.extraInhabitantCount }
            record.value("alignment") { typeLayout[dynamicMember: \ValueWitnessFlags.alignment] }
            record.value("description") { typeLayout.description }
            record.value("debugDescription") { typeLayout.debugDescription }
        }
    }
}
