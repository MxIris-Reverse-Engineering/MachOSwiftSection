import Foundation
import Testing
import MachOKit
import MachOFoundation
@testable import MachOSwiftSection
@testable import SwiftSectionTestingSupport
import SwiftSectionFixtureSupport

/// How the ABI records are laid out: the size of each layout struct, and the
/// relations between the positions and sizes a record reports. A wrong size
/// shifts every read that follows it; a wrong relation means the reader
/// slices a section or a trailing array wrong. None of these checks pins
/// where a record sits in the fixture.
@Suite
final class RecordLayoutRelationTests: MachOSwiftSectionFixtureTests, @unchecked Sendable {
    // MARK: - Metadata extent

    /// `ClassMetadataBounds::adjustForSubclass`: members in front of the
    /// address point start at the subclass's own negative end, members behind
    /// it where the superclass ended.
    @Test func aSubclassesMembersStartWhereTheRuntimePutsThem() {
        let superclassExtent = Class.MetadataExtent(negativeSize: 3, positiveSize: 10, immediateMembersOffset: 8)
        #expect(superclassExtent.extended(byMemberCount: 4, areNegative: true) == Class.MetadataExtent(negativeSize: 7, positiveSize: 10, immediateMembersOffset: -7))
        #expect(superclassExtent.extended(byMemberCount: 4, areNegative: false) == Class.MetadataExtent(negativeSize: 3, positiveSize: 14, immediateMembersOffset: 10))
    }

    // MARK: - Layout sizes

    @Test func layoutStructsHaveTheRuntimeSizes() {
        // A descriptor header of three words.
        #expect(MemoryLayout<CaptureDescriptor.Layout>.size == 12)
        // One relative pointer: the whole trailing-array arithmetic in
        // CaptureDescriptor depends on it.
        #expect(MemoryLayout<CaptureTypeRecord.Layout>.size == 4)
        #expect(MemoryLayout<MetadataSourceRecord.Layout>.size == 8)
        // Four relative pointers plus a flag word, no padding.
        #expect(MemoryLayout<AccessibleFunctionRecord.Layout>.size == 20)
        // Two words; a Swift struct that grew padding would silently shift
        // every read that follows it.
        #expect(MemoryLayout<AsyncFunctionPointer.Layout>.size == 8)
        // One relative pointer plus two half-words.
        #expect(MemoryLayout<GenericMetadataPartialPattern.Layout>.size == 8)
        // Three header words, two function pointers, the class flag word and
        // four half-words of interop offsets.
        #expect(MemoryLayout<GenericClassMetadataPattern.Layout>.size == 32)
        // Three header words plus the value witness pointer.
        #expect(MemoryLayout<GenericValueMetadataPattern.Layout>.size == 16)
        // Three function pointers, the class flag word and two interop
        // pointers.
        #expect(MemoryLayout<ResilientClassMetadataPattern.Layout>.size == 24)
    }

    /// The kind word comes first, so a struct metadata's descriptor pointer
    /// sits one pointer in.
    @Test func structMetadataDescriptorFollowsTheKindWord() {
        #expect(StructMetadata.descriptorOffset == MemoryLayout<UnsafeRawPointer>.size)
    }

    // MARK: - Capture descriptors

    /// The section is walked by size, so a wrong `actualSize` would desync
    /// every later descriptor rather than fail locally.
    @Test func consecutiveCaptureDescriptorsAreSpacedByTheirSize() throws {
        let descriptors = try machOFile.swift.captureDescriptors
        #expect(descriptors.count > 1)
        for (earlier, later) in zip(descriptors, descriptors.dropFirst()) {
            #expect(later.offset - earlier.offset == earlier.actualSize)
        }
    }

    @Test func aCaptureDescriptorsSizeCoversItsTrailingRecords() throws {
        for (label, descriptor) in try SemanticFixtureSubjects.CaptureDescriptors(in: machOFile).all {
            #expect(
                descriptor.actualSize == MemoryLayout<CaptureDescriptor.Layout>.size
                    + Int(descriptor.layout.numberOfCaptureTypes) * MemoryLayout<CaptureTypeRecord.Layout>.size
                    + Int(descriptor.layout.numberOfMetadataSources) * MemoryLayout<MetadataSourceRecord.Layout>.size,
                "\(label)"
            )
            let captureTypeRecords = try descriptor.captureTypeRecords(in: fileContext)
            #expect(captureTypeRecords.count == Int(descriptor.layout.numberOfCaptureTypes), "\(label)")
            #expect(captureTypeRecords.first.map(\.offset) == (captureTypeRecords.isEmpty ? nil : descriptor.captureTypeRecordsOffset), "\(label)")
            #expect(try descriptor.metadataSourceRecords(in: fileContext).count == Int(descriptor.layout.numberOfMetadataSources), "\(label)")
        }
    }

    /// Zero, one and many: if the fixture ever stopped carrying all three,
    /// the trailing-array arithmetic would only be tested in one shape.
    @Test func theCaptureDescriptorsCoverZeroOneAndManyMetadataSources() throws {
        let descriptors = try SemanticFixtureSubjects.CaptureDescriptors(in: machOFile)
        #expect(Set(descriptors.all.map(\.descriptor.layout.numberOfMetadataSources)) == [0, 1, 2])
    }

    // MARK: - Field descriptors

    @Test func consecutiveFieldDescriptorsAreSpacedByTheirSize() throws {
        let descriptors = try machOFile.swift.fieldDescriptors
        #expect(descriptors.count > 1)
        for (earlier, later) in zip(descriptors, descriptors.dropFirst()) {
            #expect(later.offset - earlier.offset == earlier.actualSize)
        }
        // The descriptors a type points at are among the ones the walk finds.
        for name in ["GenericStructNonRequirement", "StructTest"] {
            let descriptor = try SemanticFixtureSubjects.structDescriptor(named: name, in: machOFile)
            let fieldDescriptor = try required(try descriptor.fieldDescriptor(in: fileContext))
            #expect(descriptors.contains { $0.offset == fieldDescriptor.offset }, "\(name)")
        }
    }

    @Test func aFieldDescriptorsSizeCoversItsRecords() throws {
        for name in ["GenericStructNonRequirement", "StructTest"] {
            let descriptor = try SemanticFixtureSubjects.structDescriptor(named: name, in: machOFile)
            let fieldDescriptor = try required(try descriptor.fieldDescriptor(in: fileContext))
            let records = try fieldDescriptor.records(in: fileContext)
            #expect(records.count == Int(fieldDescriptor.layout.numFields), "\(name)")
            #expect(
                fieldDescriptor.actualSize == MemoryLayout<FieldDescriptor.Layout>.size + records.count * Int(fieldDescriptor.layout.fieldRecordSize),
                "\(name)"
            )
        }
        // `StructTest` declares only a computed property: a header and nothing after it.
        let structTest = try SemanticFixtureSubjects.structDescriptor(named: "StructTest", in: machOFile)
        let emptyFieldDescriptor = try required(try structTest.fieldDescriptor(in: fileContext))
        #expect(emptyFieldDescriptor.actualSize == MemoryLayout<FieldDescriptor.Layout>.size)
        // `GenericStructNonRequirement` declares three stored fields.
        let generic = try SemanticFixtureSubjects.structDescriptor(named: "GenericStructNonRequirement", in: machOFile)
        #expect(try required(try generic.fieldDescriptor(in: fileContext)).records(in: fileContext).count == 3)
    }

    // MARK: - Accessible function records

    /// The section is a flat, gapless array: consecutive records are exactly
    /// one layout apart.
    @Test func consecutiveAccessibleFunctionRecordsAreOneLayoutApart() throws {
        let records = try machOFile.swift.accessibleFunctionRecords
        #expect(records.count > 1)
        for (earlier, later) in zip(records, records.dropFirst()) {
            #expect(later.offset - earlier.offset == MemoryLayout<AccessibleFunctionRecord.Layout>.size)
        }
    }

    /// The pair is only worth having if it genuinely differs in the one
    /// nullable pointer.
    @Test func exactlyOneAccessibleFunctionCarrierHasNoGenericEnvironment() throws {
        let records = try SemanticFixtureSubjects.AccessibleFunctionRecords(in: machOFile)
        #expect(records.all.filter { $0.record.resolvedDirectOffset(from: \.genericEnvironment) == nil }.count == 1)
        for (label, record) in records.all {
            #expect(try record.genericEnvironment(in: fileContext)?.offset == record.resolvedDirectOffset(from: \.genericEnvironment), "\(label)")
            #expect(record.isDistributed, "\(label)")
        }
    }

    /// A distributed target is `async`, so the record's `function` does not
    /// point at code either: it points at that function's async function
    /// pointer record, which points at the code.
    @Test func anAccessibleFunctionPointsAtAnAsyncRecordNotAtCode() throws {
        for (label, record) in try SemanticFixtureSubjects.AccessibleFunctionRecords(in: machOFile).all {
            let functionOffset = try #require(record.resolvedDirectOffset(from: \.function), "\(label)")
            #expect(try record.functionAddress(in: fileContext).map { Int($0) } == functionOffset, "\(label)")
            let asyncRecord = try AsyncFunctionPointer.resolve(at: functionOffset, in: fileContext)
            let entryPoint = try #require(asyncRecord.resolvedDirectOffset(from: \.function), "\(label)")
            #expect(entryPoint != functionOffset, "\(label)")
        }
    }

    // MARK: - Property descriptors

    @Test func aPropertyDescriptorsBodyFollowsItsHeader() throws {
        for (label, descriptor) in try SemanticFixtureSubjects.PropertyDescriptors(in: machOFile).all {
            #expect(descriptor.size == MemoryLayout<PropertyDescriptor.Layout>.size + descriptor.bodySize, "\(label)")
            #expect(descriptor.bodyOffset == descriptor.offset + MemoryLayout<PropertyDescriptor.Layout>.size, "\(label)")
            #expect(descriptor.header == descriptor.layout.header, "\(label)")
        }
    }

    /// Exactly one of the four carriers is the shared trivial descriptor; if
    /// that stopped being true the symbols would name other records.
    @Test func exactlyOnePropertyDescriptorCarrierIsTrivial() throws {
        let descriptors = try SemanticFixtureSubjects.PropertyDescriptors(in: machOFile)
        #expect(descriptors.all.filter(\.descriptor.isTrivial).count == 1)
        #expect(descriptors.trivial.isTrivial)
        #expect(descriptors.trivial.bodySize == 0)
    }

    // MARK: - Key path computed property body

    /// The body is three words — identifier, getter, setter — and each
    /// pointer resolves from its own word.
    @Test func aComputedPropertyBodysWordsFollowOneAnother() throws {
        let descriptor = try SemanticFixtureSubjects.PropertyDescriptors(in: machOFile).computedSettable
        let body = try required(try descriptor.computedPropertyBody(in: fileContext))
        #expect(body.header.kind == .computed)
        #expect(body.header.isComputedSettable)
        #expect(body.offset == descriptor.bodyOffset)
        #expect(body.identifierFieldOffset == body.offset)
        #expect(body.getterFieldOffset == body.offset + 4)
        #expect(body.setterFieldOffset == body.offset + 8)
        #expect(body.getterOffset == body.getterFieldOffset + Int(body.getter.relativeOffset))
        let setter = try #require(body.setter)
        #expect(body.setterOffset == body.offset + 8 + Int(setter.relativeOffset))

        // The identifier resolves to a location only because this component
        // identifies its property by pointer; a stored-property encoding
        // reports `nil` instead of treating the word as an offset.
        #expect(body.header.computedIdentifierKind == .pointer)
        #expect(body.identifierOffset != nil)
        let byStoredProperty = KeyPathComputedPropertyBody(
            header: KeyPathComponentHeader(rawValue: 0x0220_0000),
            offset: body.offset,
            rawIdentifier: body.rawIdentifier,
            getter: body.getter,
            setter: body.setter
        )
        #expect(byStoredProperty.identifierOffset == nil)

        // A body with no setter word reports no setter location at all,
        // rather than reading whatever follows the getter.
        let getOnly = KeyPathComputedPropertyBody(
            header: KeyPathComponentHeader(rawValue: 0x0200_0000),
            offset: body.offset,
            rawIdentifier: body.rawIdentifier,
            getter: body.getter,
            setter: nil
        )
        #expect(getOnly.setterFieldOffset == nil)
        #expect(getOnly.setterOffset == nil)
    }

    // MARK: - Async function pointers

    @Test func anAsyncFunctionPointersFunctionIsRelativeToItsOwnStart() throws {
        for (label, record) in try SemanticFixtureSubjects.AsyncFunctionPointers(in: machOFile).all {
            let functionOffset = try #require(record.resolvedDirectOffset(from: \.function), "\(label)")
            #expect(Int(record.layout.function.relativeOffset) == functionOffset - record.offset, "\(label)")
            #expect(try record.functionAddress(in: fileContext).map { Int($0) } == functionOffset, "\(label)")
            // The record never points at itself: the whole reason it exists
            // is that it is NOT the entry point.
            #expect(functionOffset != record.offset, "\(label)")
        }
    }

    /// The context size is what the record is for, and the reason the
    /// carriers are not interchangeable: a distributed thunk's frame is an
    /// order of magnitude larger than a plain async function's.
    @Test func aDistributedThunkNeedsALargerAsyncContextThanAPlainFunction() throws {
        let records = try SemanticFixtureSubjects.AsyncFunctionPointers(in: machOFile)
        #expect(records.distributedThunk.layout.expectedContextSize > records.globalFunction.layout.expectedContextSize)
    }

    // MARK: - Metadata patterns

    @Test func aClassPatternCountsItsTrailingPartialPatterns() throws {
        let pattern = try SemanticFixtureSubjects.genericClassMetadataPattern(in: machOFile)
        #expect(pattern.numberOfTrailingPartialPatterns == (pattern.hasExtraDataPattern ? 1 : 0) + (pattern.hasImmediateMembersPattern ? 1 : 0))
        // This carrier has an extra-data pattern and no immediate-members
        // one; the accessor must answer nil rather than hand back the
        // extra-data one.
        #expect(pattern.hasImmediateMembersPattern == false)
        #expect(try pattern.immediateMembersPattern(in: fileContext) == nil)
        let partialPatterns = try pattern.partialPatterns(in: fileContext)
        #expect(partialPatterns.count == 1)
        #expect(partialPatterns.first?.offset == pattern.partialPatternsOffset)
        #expect(try pattern.extraDataPattern(in: fileContext)?.offset == pattern.partialPatternsOffset)
    }

    /// Bit 31 means "an immediate-members pattern trails" on a class pattern
    /// and "top bit of the metadata kind" on a value pattern. Reading it on
    /// the wrong one is how a trailing-array walk goes off the end.
    @Test func aValuePatternNeverCountsTheClassOnlyBit() throws {
        let pattern = try SemanticFixtureSubjects.genericValueMetadataPattern(in: machOFile)
        #expect(pattern.patternFlags.valueMetadataKindRawValue != 0, "the value carrier must actually have bits set in the overlapping region")
        #expect(pattern.numberOfTrailingPartialPatterns == (pattern.hasExtraDataPattern ? 1 : 0))
        #expect(pattern.metadataKind == .struct)
        // The two readings are mutually exclusive: an indirect pointer names
        // no offset within this image.
        #expect(pattern.valueWitnessesOffset == nil || !pattern.valueWitnessesIsIndirect)
    }

    /// The value and class carriers differ in whether an extra-data pattern
    /// trails, which is what makes the trailing arithmetic testable in both
    /// states.
    @Test func theValueAndClassPatternsDifferInTheirExtraDataPattern() throws {
        let valuePattern = try SemanticFixtureSubjects.genericValueMetadataPattern(in: machOFile)
        let classPattern = try SemanticFixtureSubjects.genericClassMetadataPattern(in: machOFile)
        #expect(Set([valuePattern.hasExtraDataPattern, classPattern.hasExtraDataPattern]) == [false, true])
        #expect(try valuePattern.partialPatterns(in: fileContext).isEmpty)
        #expect(try valuePattern.extraDataPattern(in: fileContext) == nil)
    }

    /// Both quantities of a partial pattern are counted in words, and the
    /// block it describes is not empty.
    @Test func aPartialPatternDescribesANonEmptyBlock() throws {
        let classPattern = try SemanticFixtureSubjects.genericClassMetadataPattern(in: machOFile)
        let partialPattern = try required(try classPattern.partialPatterns(in: fileContext).first)
        #expect(partialPattern.layout.sizeInWords > 0)
        #expect(partialPattern.resolvedDirectOffset(from: \.pattern) != nil)
    }
}
