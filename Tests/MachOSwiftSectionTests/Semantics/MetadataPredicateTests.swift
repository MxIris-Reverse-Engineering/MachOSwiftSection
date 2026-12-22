import Foundation
import Testing
import MachOKit
import MachOFoundation
@testable import MachOSwiftSection
@testable import SwiftSectionTestingSupport
import SwiftSectionFixtureSupport

/// Names, kinds and predicates whose answer follows from the fixture's
/// source declarations: `StructTest` is a struct with no stored fields,
/// `ClassTest` a pure Swift class, `Decimal` a C typedef, and so on.
@Suite
final class MetadataPredicateTests: MachOSwiftSectionFixtureTests, @unchecked Sendable {
    /// The metadata of a fixture type, built by calling its metadata
    /// accessor in this process and read through the image's context.
    private func metadataWrapper(of descriptor: some TypeContextDescriptorProtocol) throws -> MetadataWrapper {
        let accessor = try required(try descriptor.metadataAccessorFunction(in: imageContext))
        return try accessor(request: .init()).value.resolve(in: imageContext)
    }

    // MARK: - Struct metadata

    @Test func structTestsMetadataIsAStructPointingBackAtItsDescriptor() throws {
        let descriptor = try SemanticFixtureSubjects.structDescriptor(named: "StructTest", in: machOImage)
        let wrapper = try metadataWrapper(of: descriptor)
        #expect(wrapper.isStruct)
        #expect(wrapper.anyMetadata.kind == .struct)
        let metadata = try required(wrapper.struct)
        #expect(metadata.kind == .struct)
        #expect(metadata.layout.kind == StoredPointer(MetadataKind.struct.rawValue))
        #expect(metadata.isAnyExistentialType == false)
        #expect(try metadata.asMetadataWrapper(in: imageContext).isStruct)
        #expect(try metadata.asMetadata(in: imageContext).kind == .struct)
        #expect(try metadata.asFullMetadata(in: imageContext).layout.metadata.kind == StoredPointer(MetadataKind.struct.rawValue))
        #expect(try MetadataWrapper.resolve(at: metadata.offset, in: imageContext).isStruct)

        // Every path back to the descriptor lands on the one the image's
        // type list holds.
        #expect(try metadata.structDescriptor(in: imageContext).offset == descriptor.offset)
        #expect(try required(try metadata.descriptor(in: imageContext).struct).offset == descriptor.offset)
        #expect(try required(try required(try metadata.typeContextDescriptorWrapper(in: imageContext)).struct).offset == descriptor.offset)

        // `StructTest` declares only a computed `body`: no stored fields.
        #expect(try metadata.fieldOffsets(in: imageContext).isEmpty)
    }

    /// A metadata's offset is a position inside the image, not a pointer.
    @Test func aFixtureTypesMetadataOffsetIsRelativeToTheImage() throws {
        let descriptor = try SemanticFixtureSubjects.structDescriptor(named: "StructTest", in: machOImage)
        let metadata = try required(try metadataWrapper(of: descriptor).struct)
        #expect(metadata.offset > 0)
        #expect(metadata.offset < Int(bitPattern: machOImage.ptr))
    }

    /// The type layout a value witness table reports is the table's own
    /// size, stride and extra inhabitant count.
    @Test func aValueWitnessTablesTypeLayoutIsItsOwnFields() throws {
        let descriptor = try SemanticFixtureSubjects.structDescriptor(named: "StructTest", in: machOImage)
        let table = try required(try metadataWrapper(of: descriptor).struct).valueWitnesses(in: imageContext)
        #expect(table.layout.stride >= table.layout.size)
        #expect(table.layout.flags.alignment >= 1)
        #expect(table.typeLayout.size == table.layout.size)
        #expect(table.typeLayout.stride == table.layout.stride)
        #expect(table.typeLayout.extraInhabitantCount == table.layout.numExtraInhabitants)
    }

    /// A metadata built from a runtime metatype decodes its kind.
    @Test func intsMetadataIsAStruct() throws {
        #expect(try required(try StructMetadata.createInMachO(Int.self)).metadata.kind == .struct)
        let metadata = try Metadata.createInProcess(Int.self)
        #expect(metadata.kind == .struct)
        let recovered: Int.Type = try metadata.asMetatype()
        #expect(recovered == Int.self)
    }

    // MARK: - Enum metadata

    @Test func noPayloadEnumTestsMetadataIsAnEnumWithoutAPayloadSize() throws {
        let descriptor = try SemanticFixtureSubjects.enumDescriptor(named: "NoPayloadEnumTest", in: machOImage)
        let metadata = try required(try metadataWrapper(of: descriptor).enum)
        #expect(metadata.kind == .enum)
        #expect(try metadata.enumDescriptor(in: imageContext).offset == descriptor.offset)
        #expect(try required(try metadata.descriptor(in: imageContext).enum).offset == descriptor.offset)
        // No payload cases, so no payload size word.
        #expect(try metadata.payloadSize(in: imageContext) == nil)
    }

    // MARK: - Class metadata

    @Test func classTestsMetadataIsSwiftTypeMetadataPointingBackAtItsDescriptor() throws {
        let descriptor = try SemanticFixtureSubjects.classDescriptor(named: "ClassTest", in: machOImage)
        let metadata = try required(try metadataWrapper(of: descriptor).class)
        // `ClassTest` is a pure Swift class.
        #expect(metadata.isPureObjC == false)
        #expect(metadata.isTypeMetadata == true)
        // A Swift class has an implicit Swift root above it.
        #expect(try metadata.superclass(in: imageContext) != nil)
        #expect(try metadata.descriptor(in: imageContext)?.offset == descriptor.offset)
        #expect(try metadata.layout.descriptor.resolve(in: imageContext)?.offset == descriptor.offset)
        let asFinal: ClassMetadataObjCInterop = try metadata.asFinalClassMetadata(in: imageContext)
        #expect(asFinal.offset == metadata.offset)
        // `ClassTest` declares only computed properties.
        let fieldOffsets: [StoredPointer] = try metadata.fieldOffsets(in: imageContext)
        #expect(fieldOffsets.isEmpty)
    }

    // MARK: - Descriptor wrappers

    /// A struct descriptor, wrapped or resolved as any of the wrapper sum
    /// types, is the `.struct` case holding that descriptor.
    @Test func aStructDescriptorIsTheStructCaseOfEveryWrapper() throws {
        let fileDescriptor = try SemanticFixtureSubjects.structDescriptor(named: "StructTest", in: machOFile)
        let imageDescriptor = try SemanticFixtureSubjects.structDescriptor(named: "StructTest", in: machOImage)

        let contextWrapper: ContextDescriptorWrapper = try ContextDescriptorWrapper.resolve(at: fileDescriptor.offset, in: fileContext)
        #expect(contextWrapper.isStruct)
        #expect(contextWrapper.contextDescriptor.offset == fileDescriptor.offset)

        let typeWrapper: TypeContextDescriptorWrapper = try TypeContextDescriptorWrapper.resolve(at: fileDescriptor.offset, in: fileContext)
        #expect(typeWrapper.isStruct)
        #expect(typeWrapper.contextDescriptor.offset == fileDescriptor.offset)
        #expect(typeWrapper.asContextDescriptorWrapper.contextDescriptor.offset == fileDescriptor.offset)

        let valueWrapper: ValueTypeDescriptorWrapper = try ValueTypeDescriptorWrapper.resolve(at: fileDescriptor.offset, in: fileContext)
        #expect(valueWrapper.isStruct)
        #expect(valueWrapper.asTypeContextDescriptorWrapper.isStruct)
        #expect(valueWrapper.contextDescriptor.offset == fileDescriptor.offset)

        let typeContextWrapper = try TypeContextWrapper.forTypeContextDescriptorWrapper(.struct(fileDescriptor), in: fileContext)
        #expect(typeContextWrapper.isStruct)
        #expect(typeContextWrapper.typeContextDescriptorWrapper.contextDescriptor.offset == fileDescriptor.offset)

        // The pointer form for the loaded image keeps the case.
        #expect(TypeContextDescriptorWrapper.struct(imageDescriptor).asPointerWrapper(in: machOImage).isStruct)
        let imageTypeContextWrapper = try TypeContextWrapper.forTypeContextDescriptorWrapper(.struct(imageDescriptor), in: imageContext)
        #expect(try imageTypeContextWrapper.asPointerWrapper(in: machOImage).isStruct)
    }

    // MARK: - Imported types

    /// The C-imported `Decimal` is the typedef `NSDecimal`; a Swift struct
    /// carries no import info.
    @Test func importedDecimalIsACTypedefNamedNSDecimal() throws {
        let structTest = try SemanticFixtureSubjects.structDescriptor(named: "StructTest", in: machOFile)
        #expect(try structTest.typeImportInfo(in: fileContext) == nil)

        let decimal = try SemanticFixtureSubjects.importedDecimalDescriptor(in: machOFile)
        let importInfo = try #require(try decimal.typeImportInfo(in: fileContext))
        #expect(importInfo.abiName == "NSDecimal")
        #expect(importInfo.symbolNamespace == "t")
        #expect(importInfo.relatedEntityName == nil)
        #expect(importInfo.isCTypedef == true)
        #expect(importInfo.isRelatedEntity == false)
    }

    /// `ObjCInheritingProtocolTest` inherits `NSObjectProtocol`, whose
    /// Objective-C runtime name is `NSObject`.
    @Test func theInheritedObjCProtocolIsNSObject() throws {
        #expect(try SemanticFixtureSubjects.inheritedObjCProtocolPrefix(in: machOFile).name(in: fileContext) == "NSObject")
        #expect(try SemanticFixtureSubjects.inheritedObjCProtocolPrefix(in: machOImage).name(in: imageContext) == "NSObject")
    }

    // MARK: - Generic contexts

    private func typeGenericContext(ofStructNamed name: String) throws -> TypeGenericContext {
        try required(try SemanticFixtureSubjects.structDescriptor(named: name, in: machOFile).typeGenericContext(in: fileContext))
    }

    /// `GenericStructLayoutRequirement<A: AnyObject>`: one parameter, one
    /// layout requirement, nothing inherited.
    @Test func aTopLevelGenericStructHasOnlyItsOwnParametersAndRequirements() throws {
        let genericContext = try typeGenericContext(ofStructNamed: "GenericStructLayoutRequirement")
        #expect(genericContext.depth == 0)
        #expect(genericContext.parameters.count == 1)
        #expect(Int(genericContext.header.layout.numParams) == 1)
        #expect(genericContext.requirements.count == 1)
        #expect(genericContext.parentParameters.isEmpty)
        #expect(genericContext.parentRequirements.isEmpty)
        #expect(genericContext.currentParameters.count == 1)
        #expect(genericContext.currentRequirements.count == 1)
        #expect(genericContext.uniqueCurrentRequirements(in: fileContext).count == 1)
        #expect(genericContext.typePackHeader == nil)
        #expect(genericContext.valueHeader == nil)

        // Projecting down to the base generic context keeps the counts.
        let projection = genericContext.asGenericContext()
        #expect(projection.offset == genericContext.offset)
        #expect(projection.parameters.count == genericContext.parameters.count)
        #expect(projection.requirements.count == genericContext.requirements.count)
    }

    @Test func aParameterPackStructHasATypePackHeader() throws {
        let genericContext = try typeGenericContext(ofStructNamed: "ParameterPackRequirementTest")
        #expect(genericContext.typePackHeader != nil)
        #expect(!genericContext.typePacks.isEmpty)
        #expect(genericContext.currentTypePacks.count == genericContext.typePacks.count)
    }

    // The counter-examples below use a three-level nested generic fixture
    // (`NestedGenericThreeLevelConstraintTest.MiddleConstrainedTest.InnerMostConstrainedTest`)
    // — chosen because cumulative-parent storage and per-level-newly-introduced
    // entries diverge starting at depth 2 — and assert values derived from the
    // source declaration.

    private func nestedThreeLevelContext() throws -> TypeGenericContext {
        try typeGenericContext(ofStructNamed: "InnerMostConstrainedTest")
    }

    @Test("parameters is cumulative across the parent chain (3-level fixture)")
    func nestedThreeLevelParametersIsCumulative() throws {
        let genericContext = try nestedThreeLevelContext()
        // Outer + Middle + InnerMost cumulative = 3; numParams in the binary
        // header matches.
        #expect(genericContext.parameters.count == 3)
        #expect(Int(genericContext.header.layout.numParams) == 3)
    }

    @Test("requirements is cumulative across the parent chain (3-level fixture)")
    func nestedThreeLevelRequirementsIsCumulative() throws {
        // One protocol constraint per level: Outer: Hashable, Middle:
        // Equatable, InnerMost: Comparable.
        #expect(try nestedThreeLevelContext().requirements.count == 3)
    }

    @Test("parentParameters stores cumulative counts per level — counter-example to a per-level-new interpretation")
    func nestedThreeLevelParentParametersAreCumulative() throws {
        // Outer scope cumulative = [Outer]; Middle scope cumulative = [Outer,
        // Middle]. Per-level-new would be [1, 1].
        #expect(try nestedThreeLevelContext().parentParameters.map(\.count) == [1, 2])
    }

    @Test("parentRequirements stores cumulative counts per level — counter-example to a per-level-new interpretation")
    func nestedThreeLevelParentRequirementsAreCumulative() throws {
        #expect(try nestedThreeLevelContext().parentRequirements.map(\.count) == [1, 2])
    }

    @Test("currentParameters drops only the immediate-parent's cumulative count")
    func nestedThreeLevelCurrentParameters() throws {
        // InnerMost adds exactly one new parameter.
        #expect(try nestedThreeLevelContext().currentParameters.count == 1)
    }

    @Test("currentRequirements must drop only the immediate-parent's count, not parentRequirements.flatMap.count")
    func nestedThreeLevelCurrentRequirements() throws {
        // InnerMost adds exactly one new requirement (`InnerMost:
        // Comparable`). Using `parentRequirements.flatMap { $0 }.count`
        // (= 3) instead of `parentRequirements.last?.count` (= 2) would drop
        // everything and return 0.
        #expect(
            try nestedThreeLevelContext().currentRequirements.count == 1,
            "currentRequirements should be [InnerMost: Comparable]; flatMap-over-cumulative-parents over-drops at depth ≥ 2."
        )
    }

    @Test("flatMap-over-parents and last-of-parents diverge at depth ≥ 2 — invariant guarding the currentRequirements formula")
    func nestedThreeLevelFlatMapVersusLastDivergence() throws {
        let genericContext = try nestedThreeLevelContext()
        let flatMapCount = genericContext.parentRequirements.flatMap { $0 }.count
        let lastCount = genericContext.parentRequirements.last?.count ?? 0
        #expect(flatMapCount == 3)
        #expect(lastCount == 2)
    }

    @Test("uniqueCurrentRequirements deduplicates by content even when parents are cumulative")
    func nestedThreeLevelUniqueCurrentRequirements() throws {
        #expect(try nestedThreeLevelContext().uniqueCurrentRequirements(in: fileContext).count == 1)
    }

    @Test("allParameters and allRequirements have one entry per nesting level (parents + own)")
    func nestedThreeLevelAllEntriesPerLevel() throws {
        let genericContext = try nestedThreeLevelContext()
        // Two parent levels plus the current scope. If currentRequirements
        // regressed to empty, allRequirements would collapse to the parents'
        // two entries.
        #expect(genericContext.allParameters.count == 3)
        #expect(genericContext.allRequirements.count == 3)
    }

    // MARK: - Generic requirements

    /// The kind of each requirement follows from how the generic parameter
    /// is constrained in source.
    @Test func eachGenericRequirementHasTheKindItsDeclarationSays() throws {
        let expectedKinds: [(structName: String, kind: String)] = [
            ("GenericStructLayoutRequirement", "layout"),
            ("GenericStructSwiftProtocolRequirement", "protocol"),
            ("GenericStructObjCProtocolRequirement", "protocol"),
            ("BaseClassRequirementTest", "type"),
            ("SameTypeRequirementTest", "type"),
        ]
        for (structName, expectedKind) in expectedKinds {
            let requirement = try required(try typeGenericContext(ofStructNamed: structName).currentRequirements.first)
            #expect(Self.kindName(of: requirement.content) == expectedKind, "\(structName)")
            #expect(Self.kindName(of: try requirement.resolvedContent(in: fileContext)) == expectedKind, "\(structName)")
            #expect(requirement.isContentEqual(to: requirement, in: fileContext), "\(structName)")
        }
    }

    private static func kindName(of content: GenericRequirementContent?) -> String {
        switch content {
        case .type: "type"
        case .protocol: "protocol"
        case .layout: "layout"
        case .conformance: "conformance"
        case .invertedProtocols: "invertedProtocols"
        case nil: "unknown"
        }
    }

    private static func kindName(of content: ResolvedGenericRequirementContent) -> String {
        switch content {
        case .type: "type"
        case .protocol: "protocol"
        case .layout: "layout"
        case .conformance: "conformance"
        case .invertedProtocols: "invertedProtocols"
        }
    }

    // MARK: - Capture metadata sources

    /// The two metadata sources of a closure in a two-parameter generic
    /// function bind different parameters, so their recipes differ.
    @Test func aClosuresMetadataSourcesBindDifferentParameters() throws {
        let descriptor = try SemanticFixtureSubjects.CaptureDescriptors(in: machOFile).withMultipleMetadataSources
        let recipes = try descriptor.metadataSourceRecords(in: fileContext).map { try $0.mangledMetadataSource(in: fileContext).rawString }
        #expect(recipes.count > 1)
        #expect(Set(recipes).count == recipes.count)
    }

    // MARK: - Mangled names

    /// A multi-payload enum descriptor names its enum through one symbolic
    /// reference, and resolving the name at the field's target gives the
    /// same name.
    @Test func aMultiPayloadEnumDescriptorNamesItsEnumThroughASymbolicReference() throws {
        let descriptor = try SemanticFixtureSubjects.multiPayloadEnumDescriptor(ofEnumNamed: "MultiPayloadEnumTests", in: machOFile)
        let mangledName = try descriptor.mangledTypeName(in: fileContext)
        #expect(mangledName.isEmpty == false)
        #expect(mangledName.lookupElements.count == 1)
        #expect(mangledName.symbolString.isEmpty == false)
        #expect(mangledName.typeString.isEmpty == false)
        #expect(mangledName.description.contains("******************************************"))

        let nameOffset = descriptor.offset(of: \.mangledTypeName) + Int(descriptor.layout.mangledTypeName.relativeOffset)
        let resolved = try MangledName.resolve(at: nameOffset, in: fileContext)
        #expect(resolved.rawString == mangledName.rawString)
        #expect(resolved.lookupElements.count == mangledName.lookupElements.count)
    }
}
