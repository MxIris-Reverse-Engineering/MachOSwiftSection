import Foundation
import Testing
import MachOFoundation
@testable import MachOSwiftSection
import SwiftSectionFixtureSupport

/// Flag words, kinds and small value types decoded from raw values built in
/// the test, independent of the fixture: each expectation is the meaning the
/// Swift runtime gives those bits. What the fixture's own records decode to
/// is in the ABI model snapshots.
@Suite
struct FlagDecodingTests {
    @Suite struct ClassFlagsDecoding {
        @Test func eachFlagIsItsRuntimeBit() {
            #expect(ClassFlags.isSwiftPreStableABI.rawValue == 0x1)
            #expect(ClassFlags.usesSwiftRefcounting.rawValue == 0x2)
            #expect(ClassFlags.hasCustomObjCName.rawValue == 0x4)
            #expect(ClassFlags.isStaticSpecialization.rawValue == 0x8)
            #expect(ClassFlags.isCanonicalStaticSpecialization.rawValue == 0x10)
        }

        @Test func roundTripFromRawValue() {
            #expect(ClassFlags(rawValue: 0x1) == .isSwiftPreStableABI)
            #expect(ClassFlags(rawValue: 0x2) == .usesSwiftRefcounting)
            #expect(ClassFlags(rawValue: 0x4) == .hasCustomObjCName)
            #expect(ClassFlags(rawValue: 0x8) == .isStaticSpecialization)
            #expect(ClassFlags(rawValue: 0x10) == .isCanonicalStaticSpecialization)
        }
    }

    @Suite struct EnumFunctionsDecoding {
        private struct Entry {
            let payloadSize: UInt64
            let emptyCases: UInt32
            let payloadCases: UInt32
            let numTags: UInt32
            let numTagBytes: UInt32
        }

        private static let cases: [Entry] = [
            Entry(
                payloadSize: 0x0,
                emptyCases: 0x0,
                payloadCases: 0x0,
                numTags: 0x0,
                numTagBytes: 0x0
            ),
            Entry(
                payloadSize: 0x0,
                emptyCases: 0x4,
                payloadCases: 0x0,
                numTags: 0x4,
                numTagBytes: 0x1
            ),
            Entry(
                payloadSize: 0x1,
                emptyCases: 0x100,
                payloadCases: 0x1,
                numTags: 0x2,
                numTagBytes: 0x1
            ),
            Entry(
                payloadSize: 0x4,
                emptyCases: 0x1,
                payloadCases: 0x2,
                numTags: 0x3,
                numTagBytes: 0x1
            ),
            Entry(
                payloadSize: 0x8,
                emptyCases: 0x10000,
                payloadCases: 0x0,
                numTags: 0x1,
                numTagBytes: 0x0
            )
        ]

        @Test func numTags() {
            for entry in Self.cases {
                let result = getEnumTagCounts(
                    payloadSize: entry.payloadSize,
                    emptyCases: entry.emptyCases,
                    payloadCases: entry.payloadCases
                )
                #expect(result.numTags == entry.numTags, "numTags mismatch for input (payloadSize: \(entry.payloadSize), emptyCases: \(entry.emptyCases), payloadCases: \(entry.payloadCases))")
            }
        }

        @Test func numTagBytes() {
            for entry in Self.cases {
                let result = getEnumTagCounts(
                    payloadSize: entry.payloadSize,
                    emptyCases: entry.emptyCases,
                    payloadCases: entry.payloadCases
                )
                #expect(result.numTagBytes == entry.numTagBytes, "numTagBytes mismatch for input (payloadSize: \(entry.payloadSize), emptyCases: \(entry.emptyCases), payloadCases: \(entry.payloadCases))")
            }
        }
    }

    @Suite struct ExtraClassDescriptorFlagsDecoding {
        @Test func rawValue() {
            let zero = ExtraClassDescriptorFlags(rawValue: 0x0)
            #expect(zero.rawValue == 0x0)
        }

        @Test("init(rawValue:)") func initializerWithRawValue() {
            // Round-trip: bit 0 unset → flag is false.
            let zero = ExtraClassDescriptorFlags(rawValue: 0x0)
            #expect(zero.rawValue == 0x0)
            #expect(zero.hasObjCResilientClassStub == false)

            // Round-trip: bit 0 set → flag is true.
            let stub = ExtraClassDescriptorFlags(rawValue: 0x1)
            #expect(stub.rawValue == 0x1)
            #expect(stub.hasObjCResilientClassStub == true)
        }

        @Test func hasObjCResilientClassStub() {
            let zero = ExtraClassDescriptorFlags(rawValue: 0x0)
            let stub = ExtraClassDescriptorFlags(rawValue: 0x1)
            #expect(zero.hasObjCResilientClassStub == false)
            #expect(stub.hasObjCResilientClassStub == true)
        }
    }

    @Suite struct FieldRecordFlagsDecoding {
        @Test("init(rawValue:)") func initializerWithRawValue() {
            let flags = FieldRecordFlags(rawValue: 0x7)
            #expect(flags.rawValue == 0x7)
        }

        @Test func rawValue() {
            let allBits = FieldRecordFlags(rawValue: 0x7)
            #expect(allBits.rawValue == 0x7)
        }

        @Test func isIndirectCase() {
            // Static OptionSet member carries its canonical bit pattern (0x1).
            #expect(FieldRecordFlags.isIndirectCase.rawValue == 0x1)

            let isIndirectCase = FieldRecordFlags(rawValue: 0x1)
            #expect(isIndirectCase.contains(.isIndirectCase) == true)

            let empty = FieldRecordFlags(rawValue: 0x0)
            #expect(empty.contains(.isIndirectCase) == false)
        }

        @Test func isVariadic() {
            // Static OptionSet member carries its canonical bit pattern (0x2).
            #expect(FieldRecordFlags.isVariadic.rawValue == 0x2)

            let isVariadic = FieldRecordFlags(rawValue: 0x2)
            #expect(isVariadic.contains(.isVariadic) == true)

            let empty = FieldRecordFlags(rawValue: 0x0)
            #expect(empty.contains(.isVariadic) == false)
        }

        @Test func isArtificial() {
            // Static OptionSet member carries its canonical bit pattern (0x4).
            #expect(FieldRecordFlags.isArtificial.rawValue == 0x4)

            let isArtificial = FieldRecordFlags(rawValue: 0x4)
            #expect(isArtificial.contains(.isArtificial) == true)

            let empty = FieldRecordFlags(rawValue: 0x0)
            #expect(empty.contains(.isArtificial) == false)
        }
    }

    @Suite struct GenericContextDescriptorFlagsDecoding {
        @Test("init(rawValue:)") func initializerWithRawValue() {
            let allFlags = GenericContextDescriptorFlags(
                rawValue: 0x7
            )
            #expect(allFlags.rawValue == 0x7)
        }

        @Test func rawValue() {
            let typePacks = GenericContextDescriptorFlags(
                rawValue: 0x1
            )
            #expect(typePacks.rawValue == 0x1)
        }

        @Test func hasTypePacks() {
            // Static OptionSet member carries its canonical bit pattern.
            #expect(
                GenericContextDescriptorFlags.hasTypePacks.rawValue
                    == 0x1
            )

            let none = GenericContextDescriptorFlags(rawValue: 0x0)
            #expect(none.contains(.hasTypePacks) == false)

            let typePacksOnly = GenericContextDescriptorFlags(rawValue: 0x1)
            #expect(typePacksOnly.contains(.hasTypePacks) == true)

            let all = GenericContextDescriptorFlags(rawValue: 0x7)
            #expect(all.contains(.hasTypePacks) == true)
        }

        @Test func hasConditionalInvertedProtocols() {
            #expect(
                GenericContextDescriptorFlags.hasConditionalInvertedProtocols.rawValue
                    == 0x2
            )

            let conditionalOnly = GenericContextDescriptorFlags(
                rawValue: 0x2
            )
            #expect(
                conditionalOnly.contains(.hasConditionalInvertedProtocols)
                    == true
            )

            let none = GenericContextDescriptorFlags(rawValue: 0x0)
            #expect(
                none.contains(.hasConditionalInvertedProtocols)
                    == false
            )
        }

        @Test func hasValues() {
            #expect(
                GenericContextDescriptorFlags.hasValues.rawValue
                    == 0x4
            )

            let valuesOnly = GenericContextDescriptorFlags(rawValue: 0x4)
            #expect(valuesOnly.contains(.hasValues) == true)

            let all = GenericContextDescriptorFlags(rawValue: 0x7)
            #expect(all.contains(.hasValues) == true)
        }
    }

    @Suite struct GenericEnvironmentFlagsDecoding {
        @Test("init(rawValue:)") func initializerWithRawValue() {
            let max = GenericEnvironmentFlags(rawValue: 0xfffff)
            #expect(max.rawValue == 0xfffff)
        }

        @Test func rawValue() {
            let zero = GenericEnvironmentFlags(rawValue: 0x0)
            #expect(zero.rawValue == 0x0)

            let three = GenericEnvironmentFlags(rawValue: 0x1003)
            #expect(three.rawValue == 0x1003)
        }

        @Test func numberOfGenericParameterLevels() {
            let zero = GenericEnvironmentFlags(rawValue: 0x0)
            #expect(zero.numberOfGenericParameterLevels == 0x0)

            let oneLevel = GenericEnvironmentFlags(rawValue: 0x1)
            #expect(oneLevel.numberOfGenericParameterLevels == 0x1)

            let three = GenericEnvironmentFlags(rawValue: 0x1003)
            #expect(three.numberOfGenericParameterLevels == 0x3)

            let max = GenericEnvironmentFlags(rawValue: 0xfffff)
            #expect(max.numberOfGenericParameterLevels == 0xfff)
        }

        @Test func numberOfGenericRequirements() {
            let zero = GenericEnvironmentFlags(rawValue: 0x0)
            #expect(zero.numberOfGenericRequirements == 0x0)

            let oneLevel = GenericEnvironmentFlags(rawValue: 0x1)
            #expect(oneLevel.numberOfGenericRequirements == 0x0)

            let three = GenericEnvironmentFlags(rawValue: 0x1003)
            #expect(three.numberOfGenericRequirements == 0x1)

            let max = GenericEnvironmentFlags(rawValue: 0xfffff)
            #expect(max.numberOfGenericRequirements == 0xff)
        }
    }

    @Suite struct GenericRequirementFlagsDecoding {
        @Test("init(rawValue:)") func initializerWithRawValue() {
            let flags = GenericRequirementFlags(rawValue: 0x80)
            #expect(flags.rawValue == 0x80)
        }

        @Test func rawValue() {
            let layoutOnly = GenericRequirementFlags(rawValue: 0x1f)
            #expect(layoutOnly.rawValue == 0x1f)
        }

        @Test func kind() {
            let protocolDefault = GenericRequirementFlags(rawValue: 0x0)
            #expect(protocolDefault.kind?.rawValue == 0x0)

            let sameType = GenericRequirementFlags(rawValue: 0x1)
            #expect(sameType.kind?.rawValue == 0x1)

            let layoutOnly = GenericRequirementFlags(rawValue: 0x1f)
            #expect(layoutOnly.kind?.rawValue == 0x1f)

            let packWithKey = GenericRequirementFlags(rawValue: 0xa0)
            #expect(packWithKey.kind?.rawValue == 0x0)
        }

        @Test func isPackRequirement() {
            // Static OptionSet member carries its canonical bit pattern (0x20).
            #expect(GenericRequirementFlags.isPackRequirement.rawValue == 0x20)

            let packWithKey = GenericRequirementFlags(rawValue: 0xa0)
            #expect(packWithKey.contains(.isPackRequirement) == true)

            let protocolDefault = GenericRequirementFlags(rawValue: 0x0)
            #expect(protocolDefault.contains(.isPackRequirement) == false)
        }

        @Test func hasKeyArgument() {
            // Static OptionSet member carries its canonical bit pattern (0x80).
            #expect(GenericRequirementFlags.hasKeyArgument.rawValue == 0x80)

            let protocolWithKey = GenericRequirementFlags(rawValue: 0x80)
            #expect(protocolWithKey.contains(.hasKeyArgument) == true)

            let protocolDefault = GenericRequirementFlags(rawValue: 0x0)
            #expect(protocolDefault.contains(.hasKeyArgument) == false)
        }

        @Test func isValueRequirement() {
            // Static OptionSet member carries its canonical bit pattern (0x100).
            #expect(GenericRequirementFlags.isValueRequirement.rawValue == 0x100)

            let valueRequirement = GenericRequirementFlags(rawValue: 0x100)
            #expect(valueRequirement.contains(.isValueRequirement) == true)

            let protocolDefault = GenericRequirementFlags(rawValue: 0x0)
            #expect(protocolDefault.contains(.isValueRequirement) == false)
        }
    }

    @Suite struct InvertibleProtocolSetDecoding {
        @Test("init(rawValue:)") func initializerWithRawValue() {
            let set = InvertibleProtocolSet(rawValue: 0x3)
            #expect(set.rawValue == 0x3)
        }

        @Test func rawValue() {
            let set = InvertibleProtocolSet(rawValue: 0x1)
            #expect(set.rawValue == 0x1)
        }

        @Test func copyable() {
            // Static OptionSet members carry their canonical bit pattern.
            #expect(InvertibleProtocolSet.copyable.rawValue == 0x1)
        }

        @Test func escapable() {
            #expect(InvertibleProtocolSet.escapable.rawValue == 0x2)
        }

        @Test func hasCopyable() {
            let none = InvertibleProtocolSet(rawValue: 0x0)
            #expect(none.hasCopyable == false)

            let copyableOnly = InvertibleProtocolSet(rawValue: 0x1)
            #expect(copyableOnly.hasCopyable == true)

            let both = InvertibleProtocolSet(rawValue: 0x3)
            #expect(both.hasCopyable == true)
        }

        @Test func hasEscapable() {
            let none = InvertibleProtocolSet(rawValue: 0x0)
            #expect(none.hasEscapable == false)

            let escapableOnly = InvertibleProtocolSet(rawValue: 0x2)
            #expect(escapableOnly.hasEscapable == true)

            let both = InvertibleProtocolSet(rawValue: 0x3)
            #expect(both.hasEscapable == true)
        }
    }

    @Suite struct InvertibleProtocolsRequirementCountDecoding {
        @Test("init(rawValue:)") func initializerWithRawValue() {
            let zero = InvertibleProtocolsRequirementCount(rawValue: 0x0)
            #expect(zero.rawValue == 0x0)
        }

        @Test func rawValue() {
            let small = InvertibleProtocolsRequirementCount(rawValue: 0x3)
            #expect(small.rawValue == 0x3)
        }
    }

    @Suite struct MetadataBoundsProtocolDecoding {
        private func makeBounds() -> MetadataBounds {
            MetadataBounds(
                layout: .init(
                    negativeSizeInWords: 0x2,
                    positiveSizeInWords: 0x10
                ),
                offset: 0
            )
        }

        @Test func totalSizeInBytes() {
            let bounds = makeBounds()
            let pointerSize = UInt64(MemoryLayout<UnsafeRawPointer>.size)
            let expected = (UInt64(0x2)
                + UInt64(0x10)) * pointerSize
            #expect(UInt64(bounds.totalSizeInBytes) == expected)
        }

        @Test func addressPointInBytes() {
            let bounds = makeBounds()
            let pointerSize = UInt64(MemoryLayout<UnsafeRawPointer>.size)
            let expected = UInt64(0x2) * pointerSize
            #expect(UInt64(bounds.addressPointInBytes) == expected)
        }
    }

    @Suite struct MetadataBoundsDecoding {
        @Test func offset() {
            let bounds = MetadataBounds(
                layout: .init(
                    negativeSizeInWords: 0x2,
                    positiveSizeInWords: 0x10
                ),
                offset: 0x100
            )
            #expect(bounds.offset == 0x100)
        }

        @Test func layout() {
            let bounds = MetadataBounds(
                layout: .init(
                    negativeSizeInWords: 0x2,
                    positiveSizeInWords: 0x10
                ),
                offset: 0
            )
            #expect(bounds.layout.negativeSizeInWords == 0x2)
            #expect(bounds.layout.positiveSizeInWords == 0x10)
        }
    }

    @Suite struct MethodDescriptorKindDecoding {
        @Test func description() {
            // Pin raw values + descriptions per case.
            #expect(MethodDescriptorKind.method.rawValue == 0x0)
            #expect(MethodDescriptorKind.method.description == "Method")

            #expect(MethodDescriptorKind.`init`.rawValue == 0x1)
            #expect(MethodDescriptorKind.`init`.description == " Init ")

            #expect(MethodDescriptorKind.getter.rawValue == 0x2)
            #expect(MethodDescriptorKind.getter.description == "Getter")

            #expect(MethodDescriptorKind.setter.rawValue == 0x3)
            #expect(MethodDescriptorKind.setter.description == "Setter")

            #expect(MethodDescriptorKind.modifyCoroutine.rawValue == 0x4)
            #expect(MethodDescriptorKind.modifyCoroutine.description == "Modify")

            #expect(MethodDescriptorKind.readCoroutine.rawValue == 0x5)
            #expect(MethodDescriptorKind.readCoroutine.description == " Read ")
        }
    }

    @Suite struct ProtocolConformanceFlagsDecoding {
        @Test("init(rawValue:)") func initializerWithRawValue() {
            let flags = ProtocolConformanceFlags(rawValue: 0x20000)
            #expect(flags.rawValue == 0x20000)
        }

        @Test func rawValue() {
            let flags = ProtocolConformanceFlags(rawValue: 0x30100)
            #expect(flags.rawValue == 0x30100)
        }

        @Test func typeReferenceKind() {
            let flags = ProtocolConformanceFlags(rawValue: 0x20000)
            #expect(flags.typeReferenceKind?.rawValue == 0x0)
        }

        @Test func isRetroactive() {
            let structTestFlags = ProtocolConformanceFlags(rawValue: 0x20000)
            #expect(structTestFlags.isRetroactive == false)

            let conditionalFlags = ProtocolConformanceFlags(rawValue: 0x30100)
            #expect(conditionalFlags.isRetroactive == false)
        }

        @Test func isSynthesizedNonUnique() {
            let flags = ProtocolConformanceFlags(rawValue: 0x20000)
            #expect(flags.isSynthesizedNonUnique == false)
        }

        @Test func isConformanceOfProtocol() {
            let flags = ProtocolConformanceFlags(rawValue: 0x20000)
            #expect(flags.isConformanceOfProtocol == false)
        }

        @Test func hasGlobalActorIsolation() {
            let structTestFlags = ProtocolConformanceFlags(rawValue: 0x20000)
            #expect(structTestFlags.hasGlobalActorIsolation == false)

            let globalActorFlags = ProtocolConformanceFlags(rawValue: 0x80000)
            #expect(globalActorFlags.hasGlobalActorIsolation == true)
        }

        @Test func hasNonDefaultSerialExecutorIsIsolatingCurrentContext() {
            let flags = ProtocolConformanceFlags(rawValue: 0x20000)
            #expect(flags.hasNonDefaultSerialExecutorIsIsolatingCurrentContext == false)
        }

        @Test func hasResilientWitnesses() {
            let structTestFlags = ProtocolConformanceFlags(rawValue: 0x20000)
            #expect(structTestFlags.hasResilientWitnesses == false)

            let resilientFlags = ProtocolConformanceFlags(rawValue: 0x30000)
            #expect(resilientFlags.hasResilientWitnesses == true)
        }

        @Test func hasGenericWitnessTable() {
            let flags = ProtocolConformanceFlags(rawValue: 0x20000)
            #expect(flags.hasGenericWitnessTable == true)
        }

        @Test func numConditionalRequirements() {
            let structTestFlags = ProtocolConformanceFlags(rawValue: 0x20000)
            #expect(structTestFlags.numConditionalRequirements == 0x0)

            let conditionalFlags = ProtocolConformanceFlags(rawValue: 0x30100)
            #expect(conditionalFlags.numConditionalRequirements == 0x1)
        }

        @Test func numConditionalPackShapeDescriptors() {
            let flags = ProtocolConformanceFlags(rawValue: 0x20000)
            #expect(flags.numConditionalPackShapeDescriptors == 0x0)
        }
    }

    @Suite struct ProtocolDescriptorFlagsDecoding: HandWrittenCoverage {
        static let testedTypeName = "ProtocolDescriptorFlags"
        static let coveredMemberNames: Set<String> = ["init(rawValue:)"]

        @Test("init(rawValue:)") func initializerWithRawValue() {
            let flags = ProtocolDescriptorFlags(rawValue: 0x1)
            #expect(flags.rawValue == 0x1)
        }

        @Test func rawValue() {
            let flags = ProtocolDescriptorFlags(rawValue: 0x401)
            #expect(flags.rawValue == 0x401)
        }

        @Test func isSwift() {
            let swiftFlags = ProtocolDescriptorFlags(rawValue: 0x1)
            #expect(swiftFlags.isSwift == true)

            let objcFlags = ProtocolDescriptorFlags(rawValue: 0x0)
            #expect(objcFlags.isSwift == false)
        }

        @Test func isResilient() {
            let swiftFlags = ProtocolDescriptorFlags(rawValue: 0x1)
            #expect(swiftFlags.isResilient == false)

            let resilientFlags = ProtocolDescriptorFlags(rawValue: 0x401)
            #expect(resilientFlags.isResilient == true)
        }

        @Test func classConstraint() {
            let flags = ProtocolDescriptorFlags(rawValue: 0x1)
            #expect(flags.classConstraint.rawValue == 0x0)
        }

        @Test func dispatchStrategy() {
            let swiftFlags = ProtocolDescriptorFlags(rawValue: 0x1)
            #expect(swiftFlags.dispatchStrategy?.rawValue == 0x0)

            let objcFlags = ProtocolDescriptorFlags(rawValue: 0x0)
            #expect(objcFlags.dispatchStrategy?.rawValue == 0x0)
        }

        @Test func specialProtocolKind() {
            let flags = ProtocolDescriptorFlags(rawValue: 0x1)
            #expect(flags.specialProtocolKind?.rawValue == 0x0)
        }

        @Test func needsProtocolWitnessTable() {
            let swiftFlags = ProtocolDescriptorFlags(rawValue: 0x1)
            #expect(swiftFlags.needsProtocolWitnessTable == false)

            let objcFlags = ProtocolDescriptorFlags(rawValue: 0x0)
            #expect(objcFlags.needsProtocolWitnessTable == false)
        }
    }

    @Suite struct ProtocolRequirementKindDecoding {
        @Test func description() {
            #expect(ProtocolRequirementKind.baseProtocol.description == "BaseProtocol")
            #expect(ProtocolRequirementKind.method.description == "Method")
            #expect(ProtocolRequirementKind.`init`.description == "Init")
            #expect(ProtocolRequirementKind.getter.description == "Getter")
            #expect(ProtocolRequirementKind.setter.description == "Setter")
            #expect(ProtocolRequirementKind.readCoroutine.description == "ReadCoroutine")
            #expect(ProtocolRequirementKind.modifyCoroutine.description == "ModifyCoroutine")
            #expect(ProtocolRequirementKind.associatedTypeAccessFunction.description == "AssociatedTypeAccessFunction")
            #expect(ProtocolRequirementKind.associatedConformanceAccessFunction.description == "AssociatedConformanceAccessFunction")
        }
    }

    @Suite struct ValueWitnessFlagsDecoding {
        private struct Entry {
            let rawValue: UInt32
            let alignmentMask: UInt64
            let alignment: UInt64
            let isPOD: Bool
            let isInlineStorage: Bool
            let isBitwiseTakable: Bool
            let isBitwiseBorrowable: Bool
            let isAddressableForDependencies: Bool
            let isCopyable: Bool
            let hasEnumWitnesses: Bool
            let isIncomplete: Bool
        }

        private static let cases: [Entry] = [
            // podStruct
            Entry(
                rawValue: 0x7,
                alignmentMask: 0x7,
                alignment: 0x8,
                isPOD: true,
                isInlineStorage: true,
                isBitwiseTakable: true,
                isBitwiseBorrowable: true,
                isAddressableForDependencies: false,
                isCopyable: true,
                hasEnumWitnesses: false,
                isIncomplete: false
            ),
            // nonPodReference
            Entry(
                rawValue: 0x110007,
                alignmentMask: 0x7,
                alignment: 0x8,
                isPOD: false,
                isInlineStorage: true,
                isBitwiseTakable: false,
                isBitwiseBorrowable: false,
                isAddressableForDependencies: false,
                isCopyable: true,
                hasEnumWitnesses: false,
                isIncomplete: false
            ),
            // nonInlineStorage
            Entry(
                rawValue: 0x20007,
                alignmentMask: 0x7,
                alignment: 0x8,
                isPOD: true,
                isInlineStorage: false,
                isBitwiseTakable: true,
                isBitwiseBorrowable: true,
                isAddressableForDependencies: false,
                isCopyable: true,
                hasEnumWitnesses: false,
                isIncomplete: false
            ),
            // enumWithSpareBits
            Entry(
                rawValue: 0x280007,
                alignmentMask: 0x7,
                alignment: 0x8,
                isPOD: true,
                isInlineStorage: true,
                isBitwiseTakable: true,
                isBitwiseBorrowable: true,
                isAddressableForDependencies: false,
                isCopyable: true,
                hasEnumWitnesses: true,
                isIncomplete: false
            ),
            // incomplete
            Entry(
                rawValue: 0x400007,
                alignmentMask: 0x7,
                alignment: 0x8,
                isPOD: true,
                isInlineStorage: true,
                isBitwiseTakable: true,
                isBitwiseBorrowable: true,
                isAddressableForDependencies: false,
                isCopyable: true,
                hasEnumWitnesses: false,
                isIncomplete: true
            ),
            // nonCopyable
            Entry(
                rawValue: 0x800007,
                alignmentMask: 0x7,
                alignment: 0x8,
                isPOD: true,
                isInlineStorage: true,
                isBitwiseTakable: true,
                isBitwiseBorrowable: true,
                isAddressableForDependencies: false,
                isCopyable: false,
                hasEnumWitnesses: false,
                isIncomplete: false
            ),
            // nonBitwiseBorrowable
            Entry(
                rawValue: 0x1000007,
                alignmentMask: 0x7,
                alignment: 0x8,
                isPOD: true,
                isInlineStorage: true,
                isBitwiseTakable: true,
                isBitwiseBorrowable: false,
                isAddressableForDependencies: false,
                isCopyable: true,
                hasEnumWitnesses: false,
                isIncomplete: false
            ),
            // addressableForDependencies
            Entry(
                rawValue: 0x2000007,
                alignmentMask: 0x7,
                alignment: 0x8,
                isPOD: true,
                isInlineStorage: true,
                isBitwiseTakable: true,
                isBitwiseBorrowable: true,
                isAddressableForDependencies: true,
                isCopyable: true,
                hasEnumWitnesses: false,
                isIncomplete: false
            )
        ]

        @Test("init(rawValue:)") func initializer() {
            for entry in Self.cases {
                let flags = ValueWitnessFlags(rawValue: entry.rawValue)
                #expect(flags.rawValue == entry.rawValue)
            }
        }

        @Test func rawValue() {
            for entry in Self.cases {
                let flags = ValueWitnessFlags(rawValue: entry.rawValue)
                #expect(flags.rawValue == entry.rawValue)
            }
        }

        @Test func alignmentMask() {
            for entry in Self.cases {
                let flags = ValueWitnessFlags(rawValue: entry.rawValue)
                #expect(flags.alignmentMask == entry.alignmentMask)
            }
        }

        @Test func alignment() {
            for entry in Self.cases {
                let flags = ValueWitnessFlags(rawValue: entry.rawValue)
                #expect(flags.alignment == entry.alignment)
            }
        }

        @Test func isPOD() {
            for entry in Self.cases {
                let flags = ValueWitnessFlags(rawValue: entry.rawValue)
                #expect(flags.isPOD == entry.isPOD)
            }
        }

        @Test func isNonPOD() {
            // Static `let isNonPOD = ValueWitnessFlags(rawValue: 0x0001_0000)`.
            #expect(ValueWitnessFlags.isNonPOD.rawValue == 0x0001_0000)
        }

        @Test func isInlineStorage() {
            for entry in Self.cases {
                let flags = ValueWitnessFlags(rawValue: entry.rawValue)
                #expect(flags.isInlineStorage == entry.isInlineStorage)
            }
        }

        @Test func isNonInline() {
            #expect(ValueWitnessFlags.isNonInline.rawValue == 0x0002_0000)
        }

        @Test func isBitwiseTakable() {
            for entry in Self.cases {
                let flags = ValueWitnessFlags(rawValue: entry.rawValue)
                #expect(flags.isBitwiseTakable == entry.isBitwiseTakable)
            }
        }

        @Test func isNonBitwiseTakable() {
            #expect(ValueWitnessFlags.isNonBitwiseTakable.rawValue == 0x0010_0000)
        }

        @Test func isBitwiseBorrowable() {
            for entry in Self.cases {
                let flags = ValueWitnessFlags(rawValue: entry.rawValue)
                #expect(flags.isBitwiseBorrowable == entry.isBitwiseBorrowable)
            }
        }

        @Test func isNonBitwiseBorrowable() {
            #expect(ValueWitnessFlags.isNonBitwiseBorrowable.rawValue == 0x0100_0000)
        }

        @Test func isAddressableForDependencies() {
            for entry in Self.cases {
                let flags = ValueWitnessFlags(rawValue: entry.rawValue)
                #expect(flags.isAddressableForDependencies == entry.isAddressableForDependencies)
            }
            // Static `let isAddressableForDependencies = ValueWitnessFlags(rawValue: 0x0200_0000)`
            // (`TargetValueWitnessFlags::IsAddressableForDependencies`).
            #expect(ValueWitnessFlags.isAddressableForDependencies.rawValue == 0x0200_0000)
        }

        @Test func isCopyable() {
            for entry in Self.cases {
                let flags = ValueWitnessFlags(rawValue: entry.rawValue)
                #expect(flags.isCopyable == entry.isCopyable)
            }
        }

        @Test func isNonCopyable() {
            #expect(ValueWitnessFlags.isNonCopyable.rawValue == 0x0080_0000)
        }

        @Test func hasEnumWitnesses() {
            for entry in Self.cases {
                let flags = ValueWitnessFlags(rawValue: entry.rawValue)
                #expect(flags.hasEnumWitnesses == entry.hasEnumWitnesses)
            }
            // Static constant value.
            #expect(ValueWitnessFlags.hasEnumWitnesses.rawValue == 0x0020_0000)
        }

        @Test func hasSpareBits() {
            #expect(ValueWitnessFlags.hasSpareBits.rawValue == 0x0008_0000)
        }

        @Test func isIncomplete() {
            for entry in Self.cases {
                let flags = ValueWitnessFlags(rawValue: entry.rawValue)
                #expect(flags.isIncomplete == entry.isIncomplete)
            }
        }

        @Test func inComplete() {
            #expect(ValueWitnessFlags.inComplete.rawValue == 0x0040_0000)
        }

        @Test func maxNumExtraInhabitants() {
            #expect(ValueWitnessFlags.maxNumExtraInhabitants == 0x7FFF_FFFF)
        }
    }

    @Suite struct CanonicalSpecializedMetadatasListCountDecoding {
        /// `init(rawValue:)` constructs the wrapper from a raw `UInt32`.
        @Test("init(rawValue:)") func initializerWithRawValue() {
            let count = CanonicalSpecializedMetadatasListCount(
                rawValue: 0x2A
            )
            #expect(count.rawValue == 0x2A)
        }

        /// `rawValue` projects the stored count.
        @Test func rawValue() {
            let count = CanonicalSpecializedMetadatasListCount(rawValue: 0)
            #expect(count.rawValue == 0)
        }
    }

    @Suite struct TypeLayoutDecoding {
        /// Construct a synthetic `TypeLayout` representing a non-POD,
        /// inline, bitwise-takable, copyable type with alignment 8 (mask 7),
        /// size 16, stride 16, no extra inhabitants.
        private func syntheticLayout() -> TypeLayout {
            TypeLayout(
                size: 16,
                stride: 16,
                flags: ValueWitnessFlags(rawValue: 0x0001_0007),
                extraInhabitantCount: 0
            )
        }

        @Test func size() {
            let layout = syntheticLayout()
            #expect(layout.size == 16)
        }

        @Test func stride() {
            let layout = syntheticLayout()
            #expect(layout.stride == 16)
        }

        @Test func flags() {
            let layout = syntheticLayout()
            #expect(layout.flags.rawValue == 0x0001_0007)
        }

        @Test func extraInhabitantCount() {
            let layout = syntheticLayout()
            #expect(layout.extraInhabitantCount == 0)
        }

        @Test("subscript(dynamicMember:)") func dynamicSubscript() {
            let layout = syntheticLayout()
            // The dynamicMember subscript bridges to ValueWitnessFlags
            // keypaths. Read `isPOD` and `alignment` via the bridged keypath.
            let isPOD: Bool = layout.isPOD
            let alignment: StoredSize = layout.alignment
            #expect(isPOD == false)
            #expect(alignment == 8)
        }

        @Test func description() {
            let layout = syntheticLayout()
            let description = layout.description
            // The format is "TypeLayout(size: <n>, stride: <n>, alignment:
            // <n>, extraInhabitantCount: <n>)" — assert the prefix and key
            // numeric fields rather than the full string (Swift Int print
            // formats are stable but subject to localization in some
            // contexts).
            #expect(description.hasPrefix("TypeLayout("))
            #expect(description.contains("size: 16"))
            #expect(description.contains("stride: 16"))
            #expect(description.contains("alignment: 8"))
            #expect(description.contains("extraInhabitantCount: 0"))
        }

        @Test func debugDescription() {
            let layout = syntheticLayout()
            let debugDescription = layout.debugDescription
            // The debugDescription extends the description with the
            // additional flag bits (isPOD, isInlineStorage, etc.).
            #expect(debugDescription.hasPrefix("TypeLayout("))
            #expect(debugDescription.contains("isPOD: false"))
            #expect(debugDescription.contains("isInlineStorage: true"))
            #expect(debugDescription.contains("isCopyable: true"))
            #expect(debugDescription.contains("isBitwiseTakable: true"))
        }
    }

    @Suite struct ClassMetadataBoundsProtocolDecoding {
        /// `forAddressPointAndSize(addressPoint:totalSize:offset:)` derives
        /// negative/positive sizes from a (pointer-aligned) address point and
        /// total size. Use known multiples of pointer size to verify the
        /// arithmetic.
        @Test func forAddressPointAndSize() {
            let pointerSize = MemoryLayout<UnsafeRawPointer>.size
            let addressPoint = StoredSize(2 * pointerSize)
            let totalSize = StoredSize(8 * pointerSize)

            let bounds = ClassMetadataBounds.forAddressPointAndSize(
                addressPoint: addressPoint,
                totalSize: totalSize,
                offset: 0
            )

            #expect(bounds.layout.negativeSizeInWords == 2)
            #expect(bounds.layout.positiveSizeInWords == 6)
            #expect(bounds.layout.immediateMembersOffset == StoredPointerDifference(totalSize - addressPoint))
        }

        /// `forSwiftRootClass(offset:)` returns the structural bounds for the
        /// implicit Swift root class metadata.
        @Test func forSwiftRootClass() {
            let bounds = ClassMetadataBounds.forSwiftRootClass(offset: 0x42)
            #expect(bounds.offset == 0x42)
            // The bounds must have non-zero sizes (otherwise the root class
            // root metadata couldn't house anything).
            #expect(bounds.layout.negativeSizeInWords > 0 || bounds.layout.positiveSizeInWords > 0)
        }

        /// `adjustForSubclass(areImmediateMembersNegative:numImmediateMembers:)`
        /// produces a new bounds with the subclass's immediate members
        /// folded in. Verify the size delta in both directions.
        @Test func adjustForSubclass() {
            let initial = ClassMetadataBounds(
                layout: ClassMetadataBounds.Layout(negativeSizeInWords: 4, positiveSizeInWords: 4),
                offset: 0
            )

            // Negative immediate members increase the negative size.
            let negativeAdjusted = initial.adjustForSubclass(areImmediateMembersNegative: true, numImmediateMembers: 3)
            #expect(negativeAdjusted.layout.negativeSizeInWords == 7)
            #expect(negativeAdjusted.layout.positiveSizeInWords == 4)

            // Positive immediate members increase the positive size.
            let positiveAdjusted = initial.adjustForSubclass(areImmediateMembersNegative: false, numImmediateMembers: 5)
            #expect(positiveAdjusted.layout.negativeSizeInWords == 4)
            #expect(positiveAdjusted.layout.positiveSizeInWords == 9)
        }
    }

    /// A key path component header word decoded field by field: the four
    /// shapes the fixture's property descriptors carry, and three only a key
    /// path pattern can (an optional chain, an external component with
    /// arguments, the end of a reference prefix).
    @Suite struct KeyPathComponentHeaderDecoding {
        private struct Entry {
            let label: String
            let rawValue: UInt32
            let rawKind: UInt32
            let kindDescription: String
            let payload: UInt32
            let isTrivialPropertyDescriptor: Bool
            let isEndOfReferencePrefix: Bool
            let storedOffsetPayload: UInt32
            let isStoredMutable: Bool
            let storedFieldOffsetKindDescription: String
            let inlineStoredFieldOffset: UInt32?
            let isComputedSettable: Bool
            let isComputedMutating: Bool
            let hasComputedArguments: Bool
            let computedIdentifierKindDescription: String
            let computedIdentifierResolutionRawValue: UInt32?
            let optionalComponentKindDescription: String
            let propertyDescriptorBodySize: Int
            let patternComponentBodySize: Int
        }

        private static let cases: [Entry] = [
            Entry(
                label: "trivial",
                rawValue: 0x0,
                rawKind: 0,
                kindDescription: "Optional(MachOSwiftSection.KeyPathComponentKind.external)",
                payload: 0x0,
                isTrivialPropertyDescriptor: true,
                isEndOfReferencePrefix: false,
                storedOffsetPayload: 0x0,
                isStoredMutable: false,
                storedFieldOffsetKindDescription: "nil",
                inlineStoredFieldOffset: nil,
                isComputedSettable: false,
                isComputedMutating: false,
                hasComputedArguments: false,
                computedIdentifierKindDescription: "pointer",
                computedIdentifierResolutionRawValue: 0x0,
                optionalComponentKindDescription: "nil",
                propertyDescriptorBodySize: 0,
                patternComponentBodySize: 4
            ),
            Entry(
                label: "inlineStoredOffset",
                rawValue: 0x1800000,
                rawKind: 1,
                kindDescription: "Optional(MachOSwiftSection.KeyPathComponentKind.struct)",
                payload: 0x800000,
                isTrivialPropertyDescriptor: false,
                isEndOfReferencePrefix: false,
                storedOffsetPayload: 0x0,
                isStoredMutable: true,
                storedFieldOffsetKindDescription: "Optional(MachOSwiftSection.KeyPathStoredFieldOffsetKind.inline)",
                inlineStoredFieldOffset: 0x0,
                isComputedSettable: false,
                isComputedMutating: true,
                hasComputedArguments: false,
                computedIdentifierKindDescription: "pointer",
                computedIdentifierResolutionRawValue: 0x0,
                optionalComponentKindDescription: "nil",
                propertyDescriptorBodySize: 0,
                patternComponentBodySize: 0
            ),
            Entry(
                label: "unresolvedFieldOffset",
                rawValue: 0x1fffffe,
                rawKind: 1,
                kindDescription: "Optional(MachOSwiftSection.KeyPathComponentKind.struct)",
                payload: 0xfffffe,
                isTrivialPropertyDescriptor: false,
                isEndOfReferencePrefix: false,
                storedOffsetPayload: 0x7ffffe,
                isStoredMutable: true,
                storedFieldOffsetKindDescription: "Optional(MachOSwiftSection.KeyPathStoredFieldOffsetKind.unresolvedFieldOffset)",
                inlineStoredFieldOffset: nil,
                isComputedSettable: true,
                isComputedMutating: true,
                hasComputedArguments: true,
                computedIdentifierKindDescription: "storedPropertyOffset",
                computedIdentifierResolutionRawValue: nil,
                optionalComponentKindDescription: "nil",
                propertyDescriptorBodySize: 4,
                patternComponentBodySize: 4
            ),
            Entry(
                label: "computedSettable",
                rawValue: 0x2400000,
                rawKind: 2,
                kindDescription: "Optional(MachOSwiftSection.KeyPathComponentKind.computed)",
                payload: 0x400000,
                isTrivialPropertyDescriptor: false,
                isEndOfReferencePrefix: false,
                storedOffsetPayload: 0x400000,
                isStoredMutable: false,
                storedFieldOffsetKindDescription: "nil",
                inlineStoredFieldOffset: nil,
                isComputedSettable: true,
                isComputedMutating: false,
                hasComputedArguments: false,
                computedIdentifierKindDescription: "pointer",
                computedIdentifierResolutionRawValue: 0x0,
                optionalComponentKindDescription: "nil",
                propertyDescriptorBodySize: 12,
                patternComponentBodySize: 12
            ),
            Entry(
                label: "synthesizedOptionalChain",
                rawValue: 0x4000000,
                rawKind: 4,
                kindDescription: "Optional(MachOSwiftSection.KeyPathComponentKind.optional)",
                payload: 0x0,
                isTrivialPropertyDescriptor: false,
                isEndOfReferencePrefix: false,
                storedOffsetPayload: 0x0,
                isStoredMutable: false,
                storedFieldOffsetKindDescription: "nil",
                inlineStoredFieldOffset: nil,
                isComputedSettable: false,
                isComputedMutating: false,
                hasComputedArguments: false,
                computedIdentifierKindDescription: "pointer",
                computedIdentifierResolutionRawValue: 0x0,
                optionalComponentKindDescription: "Optional(MachOSwiftSection.KeyPathOptionalComponentKind.chain)",
                propertyDescriptorBodySize: 0,
                patternComponentBodySize: 0
            ),
            Entry(
                label: "synthesizedExternalWithTwoArguments",
                rawValue: 0x2,
                rawKind: 0,
                kindDescription: "Optional(MachOSwiftSection.KeyPathComponentKind.external)",
                payload: 0x2,
                isTrivialPropertyDescriptor: false,
                isEndOfReferencePrefix: false,
                storedOffsetPayload: 0x2,
                isStoredMutable: false,
                storedFieldOffsetKindDescription: "nil",
                inlineStoredFieldOffset: nil,
                isComputedSettable: false,
                isComputedMutating: false,
                hasComputedArguments: false,
                computedIdentifierKindDescription: "pointer",
                computedIdentifierResolutionRawValue: 0x2,
                optionalComponentKindDescription: "nil",
                propertyDescriptorBodySize: 12,
                patternComponentBodySize: 12
            ),
            Entry(
                label: "synthesizedEndOfReferencePrefix",
                rawValue: 0x81800010,
                rawKind: 1,
                kindDescription: "Optional(MachOSwiftSection.KeyPathComponentKind.struct)",
                payload: 0x800010,
                isTrivialPropertyDescriptor: false,
                isEndOfReferencePrefix: true,
                storedOffsetPayload: 0x10,
                isStoredMutable: true,
                storedFieldOffsetKindDescription: "Optional(MachOSwiftSection.KeyPathStoredFieldOffsetKind.inline)",
                inlineStoredFieldOffset: 0x10,
                isComputedSettable: false,
                isComputedMutating: true,
                hasComputedArguments: false,
                computedIdentifierKindDescription: "pointer",
                computedIdentifierResolutionRawValue: 0x0,
                optionalComponentKindDescription: "nil",
                propertyDescriptorBodySize: 0,
                patternComponentBodySize: 0
            ),
        ]

        /// Decodes every case's header word and checks one accessor against
        /// what that case expects.
        private func check<Value: Equatable>(
            _ accessor: (KeyPathComponentHeader) -> Value,
            _ expectation: (Entry) -> Value,
            sourceLocation: SourceLocation = #_sourceLocation
        ) {
            for entry in Self.cases {
                let header = KeyPathComponentHeader(rawValue: entry.rawValue)
                #expect(accessor(header) == expectation(entry), "\(entry.label)", sourceLocation: sourceLocation)
            }
        }

        @Test func rawValue() {
            check({ $0.rawValue }, { $0.rawValue })
        }

        @Test func rawKind() {
            check({ $0.rawKind }, { $0.rawKind })
        }

        @Test func kind() {
            check({ String(describing: $0.kind) }, { $0.kindDescription })
            // A discriminator the runtime does not define must read as `nil`
            // rather than force-unwrapping into a crash: the field is 7 bits
            // wide and the input is arbitrary binary content.
            #expect(KeyPathComponentHeader(rawValue: 0x0500_0000).kind == nil)
            #expect(KeyPathComponentHeader(rawValue: 0x7F00_0000).kind == nil)
        }

        @Test func payload() {
            check({ $0.payload }, { $0.payload })
        }

        @Test func isTrivialPropertyDescriptor() {
            check({ $0.isTrivialPropertyDescriptor }, { $0.isTrivialPropertyDescriptor })
        }

        @Test func isEndOfReferencePrefix() {
            check({ $0.isEndOfReferencePrefix }, { $0.isEndOfReferencePrefix })
        }

        @Test func storedOffsetPayload() {
            check({ $0.storedOffsetPayload }, { $0.storedOffsetPayload })
        }

        @Test func isStoredMutable() {
            check({ $0.isStoredMutable }, { $0.isStoredMutable })
        }

        @Test func storedFieldOffsetKind() {
            check({ String(describing: $0.storedFieldOffsetKind) }, { $0.storedFieldOffsetKindDescription })
            // The three sentinel payloads must each classify distinctly — they
            // all mean "the body carries a word", but not the same word.
            #expect(KeyPathComponentHeader(rawValue: 0x0100_0000 | 0x007F_FFFF).storedFieldOffsetKind == .outOfLine)
            #expect(KeyPathComponentHeader(rawValue: 0x0100_0000 | 0x007F_FFFE).storedFieldOffsetKind == .unresolvedFieldOffset)
            #expect(KeyPathComponentHeader(rawValue: 0x0100_0000 | 0x007F_FFFD).storedFieldOffsetKind == .unresolvedIndirectOffset)
            #expect(KeyPathComponentHeader(rawValue: 0x0100_0000 | 0x007F_FFFC).storedFieldOffsetKind == .inline)
            // A class component classifies the same way a struct one does.
            #expect(KeyPathComponentHeader(rawValue: 0x0300_0000 | 0x007F_FFFE).storedFieldOffsetKind == .unresolvedFieldOffset)
        }

        @Test func inlineStoredFieldOffset() {
            check({ $0.inlineStoredFieldOffset }, { $0.inlineStoredFieldOffset })
        }

        @Test func isComputedSettable() {
            check({ $0.isComputedSettable }, { $0.isComputedSettable })
        }

        @Test func isComputedMutating() {
            check({ $0.isComputedMutating }, { $0.isComputedMutating })
        }

        @Test func hasComputedArguments() {
            check({ $0.hasComputedArguments }, { $0.hasComputedArguments })
        }

        @Test func computedIdentifierKind() {
            check({ String(describing: $0.computedIdentifierKind) }, { $0.computedIdentifierKindDescription })
            #expect(KeyPathComponentHeader(rawValue: 0x0220_0000).computedIdentifierKind == .storedPropertyOffset)
            #expect(KeyPathComponentHeader(rawValue: 0x0210_0000).computedIdentifierKind == .vtableOffset)
            #expect(KeyPathComponentHeader(rawValue: 0x0200_0000).computedIdentifierKind == .pointer)
        }

        @Test func computedIdentifierResolution() {
            check({ $0.computedIdentifierResolution?.rawValue }, { $0.computedIdentifierResolutionRawValue })
            #expect(KeyPathComponentHeader(rawValue: 0x0200_0001).computedIdentifierResolution == .unresolvedFunctionCall)
            #expect(KeyPathComponentHeader(rawValue: 0x0200_0002).computedIdentifierResolution == .unresolvedIndirectPointer)
            #expect(KeyPathComponentHeader(rawValue: 0x0200_0003).computedIdentifierResolution == .resolvedAbsolute)
            // A value outside the defined set reads as `nil`, not a fabricated case.
            #expect(KeyPathComponentHeader(rawValue: 0x0200_0004).computedIdentifierResolution == nil)
        }

        @Test func optionalComponentKind() {
            check({ String(describing: $0.optionalComponentKind) }, { $0.optionalComponentKindDescription })
            #expect(KeyPathComponentHeader(rawValue: 0x0400_0000).optionalComponentKind == .chain)
            #expect(KeyPathComponentHeader(rawValue: 0x0400_0001).optionalComponentKind == .wrap)
            #expect(KeyPathComponentHeader(rawValue: 0x0400_0002).optionalComponentKind == .force)
            // Not an optional component at all.
            #expect(KeyPathComponentHeader(rawValue: 0x0100_0000).optionalComponentKind == nil)
        }

        @Test func propertyDescriptorBodySize() {
            check({ $0.propertyDescriptorBodySize }, { $0.propertyDescriptorBodySize })
        }

        /// The pattern-side length differs from the property-descriptor one in
        /// exactly two places: a zero word is an ordinary `external` component
        /// there (4 bytes of body, not the trivial marker's zero), and a computed
        /// component with arguments carries 12 more bytes a descriptor never has.
        @Test func patternComponentBodySize() {
            check({ $0.patternComponentBodySize }, { $0.patternComponentBodySize })

            let trivialMarker = KeyPathComponentHeader(rawValue: 0)
            #expect(trivialMarker.propertyDescriptorBodySize == 0)
            #expect(trivialMarker.patternComponentBodySize == 4)

            let computedWithArguments = KeyPathComponentHeader(rawValue: 0x0200_0000 | 0x0040_0000 | 0x0008_0000)
            #expect(computedWithArguments.propertyDescriptorBodySize == 12)
            #expect(computedWithArguments.patternComponentBodySize == 24)
        }
    }

    /// The four forms a stored property's field offset takes, and which of
    /// them the binary states outright.
    @Suite struct KeyPathStoredFieldOffsetDecoding {
        @Test func kind() {
            #expect(String(describing: KeyPathStoredFieldOffset.inline(0x0).kind) == "inline")
            #expect(String(describing: KeyPathStoredFieldOffset.unresolvedFieldOffset(offsetOfFieldOffset: 0x20).kind) == "unresolvedFieldOffset")
            #expect(String(describing: KeyPathStoredFieldOffset.outOfLine(0x80_0000).kind) == "outOfLine")
            #expect(String(describing: KeyPathStoredFieldOffset.unresolvedIndirectOffset(offsetOfFieldOffsetPointer: 0x40).kind) == "unresolvedIndirectOffset")
        }

        @Test func rawValue() {
            #expect(KeyPathStoredFieldOffset.inline(0x0).rawValue == 0x0)
            #expect(KeyPathStoredFieldOffset.unresolvedFieldOffset(offsetOfFieldOffset: 0x20).rawValue == 0x20)
            #expect(KeyPathStoredFieldOffset.outOfLine(0x80_0000).rawValue == 0x80_0000)
            #expect(KeyPathStoredFieldOffset.unresolvedIndirectOffset(offsetOfFieldOffsetPointer: 0x40).rawValue == 0x40)
        }

        /// The whole point of the type: an offset the binary states outright
        /// versus one that can only be read out of live metadata.
        @Test func staticFieldOffset() {
            #expect(KeyPathStoredFieldOffset.inline(0x0).staticFieldOffset == 0x0)
            #expect(KeyPathStoredFieldOffset.inline(0x10).staticFieldOffset == 0x10)
            #expect(KeyPathStoredFieldOffset.outOfLine(0x80_0000).staticFieldOffset == 0x80_0000)
            #expect(KeyPathStoredFieldOffset.unresolvedFieldOffset(offsetOfFieldOffset: 0x20).staticFieldOffset == nil)
            #expect(KeyPathStoredFieldOffset.unresolvedIndirectOffset(offsetOfFieldOffsetPointer: 0x20).staticFieldOffset == nil)
        }
    }

    @Suite struct ProtocolRequirementFlagsDecoding {
        @Test("init(rawValue:)") func initializerWithRawValue() {
            let flags = ProtocolRequirementFlags(rawValue: 0x11)
            #expect(flags.rawValue == 0x11)
        }

        /// `0x11`: an instance method, the first requirement of
        /// `ProtocolWitnessTableTest`.
        @Test func anInstanceMethodRequirement() {
            let flags = ProtocolRequirementFlags(rawValue: 0x11)
            #expect(flags.kind?.rawValue == 0x1)
            #expect(flags.kind == .method)
            #expect(flags.isInstance == true)
            #expect(flags.isCoroutine == false)
            #expect(flags.isAsync == false)
        }

        @Test func isCoroutine() {
            // A read coroutine kind sets isCoroutine.
            let coroutineFlags = ProtocolRequirementFlags(rawValue: 0x5)
            #expect(coroutineFlags.kind?.rawValue == 0x5)
            #expect(coroutineFlags.isCoroutine == true)
            #expect(coroutineFlags.isAsync == false)
            #expect(coroutineFlags.isInstance == false)
        }

        @Test func isAsync() {
            // A method with maybeAsync sets isAsync.
            let asyncFlags = ProtocolRequirementFlags(rawValue: 0x21)
            #expect(asyncFlags.kind?.rawValue == 0x1)
            #expect(asyncFlags.isAsync == true)
            #expect(asyncFlags.isCoroutine == false)
            #expect(asyncFlags.isInstance == false)
        }

        /// `.maybeAsync` is a static OptionSet member; its raw value is the
        /// documented bit pattern (0x20).
        @Test func maybeAsync() {
            #expect(ProtocolRequirementFlags.maybeAsync.rawValue == 0x20)
        }
    }

    /// A protocol reference's low bit says which runtime the protocol
    /// belongs to.
    @Suite struct ProtocolDescriptorRefDecoding {
        @Test("init(storage:)") func initializerWithStorage() {
            let reference = ProtocolDescriptorRef(storage: 0xDEAD_BEEF_0000)
            #expect(reference.storage == 0xDEAD_BEEF_0000)
        }

        @Test func forSwiftKeepsTheStorageAndIsNotObjC() {
            let reference = ProtocolDescriptorRef.forSwift(0xDEAD_BEEF_0000)
            #expect(reference.storage == 0xDEAD_BEEF_0000)
            #expect(reference.isObjC == false)
        }

        @Test func forObjCSetsTheLowBit() {
            // The factory ORs in the low bit, so start from a clean raw value.
            let cleanStorage: StoredPointer = 0xDEAD_BEEF_0000
            let reference = ProtocolDescriptorRef.forObjC(cleanStorage)
            #expect(reference.isObjC == true)
            #expect(reference.storage == cleanStorage | 0x1)
        }

        @Test func isObjC() {
            #expect(ProtocolDescriptorRef(storage: 0xDEAD_BEEF_0000).isObjC == false)
            #expect(ProtocolDescriptorRef(storage: 0xDEAD_BEEF_0001).isObjC == true)
        }

        @Test func dispatchStrategy() {
            let swiftReference = ProtocolDescriptorRef(storage: 0xDEAD_BEEF_0000)
            #expect(swiftReference.dispatchStrategy == .swift)
            #expect(swiftReference.dispatchStrategy.rawValue == 0x1)

            let objcReference = ProtocolDescriptorRef(storage: 0xDEAD_BEEF_0001)
            #expect(objcReference.dispatchStrategy.rawValue == 0x0)
        }
    }

    /// An opaque type descriptor whose kind-specific flags are zero has no
    /// underlying type arguments.
    @Suite struct OpaqueTypeDescriptorFlagsDecoding {
        @Test func zeroKindSpecificFlagsMeanNoUnderlyingTypeArguments() {
            let descriptor = OpaqueTypeDescriptor(
                layout: .init(
                    flags: .init(rawValue: UInt32(ContextDescriptorKind.opaqueType.rawValue)),
                    parent: .init(relativeOffsetPlusIndirect: 0)
                ),
                offset: 0
            )
            #expect(descriptor.layout.flags.kind == .opaqueType)
            #expect(descriptor.numUnderlyingTypeArguments == 0)
            #expect(descriptor.layout.flags.contains(.hasInvertibleProtocols) == false)
        }
    }

    @Suite struct MetadataKindDecoding {
        /// `Builtin.Borrow` metadata (Swift 6.4) carries kind 0x309; a
        /// `MetadataWrapper` reads it as `.borrow` only if the kind does.
        @Test func aBorrowKindReadsAsBorrow() {
            #expect(MetadataKind(rawValue: 0x309) == .borrow)
            let metadata = BorrowTypeMetadata(layout: .init(kind: 0x309, referent: .init(address: 0x42)), offset: 0)
            #expect(metadata.kind == .borrow)
            #expect(metadata.layout.referent.address == 0x42)
        }
    }
}
