import Foundation
import MachOKit
import MachOFoundation
@testable import MachOSwiftSection

/// The SymbolTestsCore records the semantic tests read, found by name.
///
/// Every lookup works on either reader, so a test can take the same subject
/// from the file and from the loaded image. The names are source names from
/// `Tests/Projects/SymbolTests/SymbolTestsCore`; each is unique within the
/// fixture.
enum SemanticFixtureSubjects {
    // MARK: - Type descriptors

    static func structDescriptor(
        named name: String,
        in machO: some MachOSwiftSectionRepresentableWithCache
    ) throws -> StructDescriptor {
        try required(
            try machO.swift.typeContextDescriptors.compactMap(\.struct).first(where: { descriptor in
                try descriptor.name(in: machO.context) == name && !descriptor.isCImportedContextDescriptor(in: machO.context)
            })
        )
    }

    static func enumDescriptor(
        named name: String,
        in machO: some MachOSwiftSectionRepresentableWithCache
    ) throws -> EnumDescriptor {
        try required(
            try machO.swift.typeContextDescriptors.compactMap(\.enum).first(where: { descriptor in
                try descriptor.name(in: machO.context) == name
            })
        )
    }

    static func classDescriptor(
        named name: String,
        in machO: some MachOSwiftSectionRepresentableWithCache
    ) throws -> ClassDescriptor {
        try required(
            try machO.swift.typeContextDescriptors.compactMap(\.class).first(where: { descriptor in
                try descriptor.name(in: machO.context) == name
            })
        )
    }

    static func protocolDescriptor(
        named name: String,
        in machO: some MachOSwiftSectionRepresentableWithCache
    ) throws -> ProtocolDescriptor {
        try required(
            try machO.swift.protocolDescriptors.first(where: { descriptor in
                try descriptor.name(in: machO.context) == name
            })
        )
    }

    /// The foreign struct the fixture emits for Foundation's `Decimal`: the
    /// C typedef `NSDecimal`, imported under the name `Decimal`.
    static func importedDecimalDescriptor(
        in machO: some MachOSwiftSectionRepresentableWithCache
    ) throws -> StructDescriptor {
        try required(
            try machO.swift.typeContextDescriptors.compactMap(\.struct).first(where: { descriptor in
                try descriptor.name(in: machO.context) == "Decimal" && descriptor.isCImportedContextDescriptor(in: machO.context)
            })
        )
    }

    /// The `__swift5_mpenum` descriptor of the enum named `enumName`: the one
    /// whose mangled type name refers back to that enum's descriptor.
    static func multiPayloadEnumDescriptor(
        ofEnumNamed enumName: String,
        in machO: some MachOSwiftSectionRepresentableWithCache
    ) throws -> MultiPayloadEnumDescriptor {
        let enumDescriptorOffset = try enumDescriptor(named: enumName, in: machO).offset
        return try required(
            try machO.swift.multiPayloadEnumDescriptors.first(where: { descriptor in
                try descriptor.mangledTypeName(in: machO.context).lookupElements.contains { lookup in
                    guard case .relative(let relative) = lookup.reference else { return false }
                    return lookup.offset + Int(relative.relativeOffset) == enumDescriptorOffset
                }
            })
        )
    }

    // MARK: - Conformances and protocols

    /// The first conformance that carries resilient witnesses.
    static func firstConformanceWithResilientWitnesses(
        in machO: some MachOSwiftSectionRepresentableWithCache
    ) throws -> ProtocolConformance {
        try required(
            try machO.swift.protocolConformances.first(where: { conformance in
                conformance.descriptor.flags.hasResilientWitnesses && !conformance.resilientWitnesses.isEmpty
            })
        )
    }

    /// The Objective-C protocol `ObjCInheritingProtocolTest` inherits from,
    /// as its requirement signature names it.
    static func inheritedObjCProtocolPrefix(
        in machO: some MachOSwiftSectionRepresentableWithCache
    ) throws -> ObjCProtocolPrefix {
        let descriptor = try protocolDescriptor(named: "ObjCInheritingProtocolTest", in: machO)
        let protocolType = try MachOSwiftSection.`Protocol`(descriptor: descriptor, in: machO.context)
        for requirementInSignature in protocolType.requirementInSignatures {
            if case .protocol(let symbolOrElement) = requirementInSignature.content,
               case .element(let descriptorWithObjCInterop) = symbolOrElement,
               case .objc(let objcPrefix) = descriptorWithObjCInterop {
                return objcPrefix
            }
        }
        throw RequiredError.requiredNonOptional
    }

    // MARK: - Records reached by symbol

    /// The offset of the record a mangled symbol names. The symbol table
    /// spells it with a leading underscore, and a Release build carries
    /// debugging entries of the same name whose value is zero, which must be
    /// skipped.
    static func offset(
        forSymbolNamed symbolName: String,
        in machO: some MachOSwiftSectionRepresentableWithCache
    ) throws -> Int {
        let underscoredSymbolName = "_" + symbolName
        let matched = try required(
            machO.symbols.first(where: { symbol in
                symbol.nlist.flags?.stab == nil
                    && (symbol.name == symbolName || symbol.name == underscoredSymbolName)
            })
        )
        return matched.offset
    }

    /// The four forms a property descriptor takes, each picked by its `…vpMV`
    /// symbol: property descriptors sit in no `__swift5_*` section.
    struct PropertyDescriptors {
        /// `StaticMembers.StaticMemberStructTest.storedConstant` — the
        /// module's shared trivial descriptor.
        let trivial: PropertyDescriptor
        /// `MarkerProtocols.MarkerConformingStructTest.value` — a stored
        /// property whose offset is inline in the header.
        let inlineStoredOffset: PropertyDescriptor
        /// `Attributes.PropertyWrapperStruct.wrappedValue` — a stored
        /// property of a generic struct: the header holds the
        /// `unresolvedFieldOffset` sentinel.
        let unresolvedFieldOffset: PropertyDescriptor
        /// `CodableTests.CodableClassTest.identifier` — a settable computed
        /// component with identifier, getter and setter.
        let computedSettable: PropertyDescriptor

        var all: [(label: String, descriptor: PropertyDescriptor)] {
            [
                ("trivial", trivial),
                ("inlineStoredOffset", inlineStoredOffset),
                ("unresolvedFieldOffset", unresolvedFieldOffset),
                ("computedSettable", computedSettable),
            ]
        }

        init(in machO: some MachOSwiftSectionRepresentableWithCache) throws {
            func descriptor(_ symbolName: String) throws -> PropertyDescriptor {
                try PropertyDescriptor.resolve(at: SemanticFixtureSubjects.offset(forSymbolNamed: symbolName, in: machO), in: machO.context)
            }
            trivial = try descriptor("$s15SymbolTestsCore13StaticMembersO0D16MemberStructTestV14storedConstantSivpZMV")
            inlineStoredOffset = try descriptor("$s15SymbolTestsCore15MarkerProtocolsO0D20ConformingStructTestV5valueSivpMV")
            unresolvedFieldOffset = try descriptor("$s15SymbolTestsCore10AttributesO21PropertyWrapperStructV12wrappedValuexvpMV")
            computedSettable = try descriptor("$s15SymbolTestsCore07CodableB0O0D9ClassTestC10identifierSivpMV")
        }
    }

    /// Three async function pointer records, each picked by its `…Tu` symbol.
    struct AsyncFunctionPointers {
        /// `globalAsyncFunction()` — a top-level `async` function.
        let globalFunction: AsyncFunctionPointer
        /// `VTableEntryVariants.VTableBaseTest.asyncMethod()` — the record a
        /// vtable slot points at.
        let vtableMethod: AsyncFunctionPointer
        /// The distributed thunk of
        /// `DistributedActors.DistributedActorTest.parameterizedMethod(label:count:)`
        /// — the largest async context in the fixture.
        let distributedThunk: AsyncFunctionPointer

        var all: [(label: String, record: AsyncFunctionPointer)] {
            [("globalFunction", globalFunction), ("vtableMethod", vtableMethod), ("distributedThunk", distributedThunk)]
        }

        init(in machO: some MachOSwiftSectionRepresentableWithCache) throws {
            func record(_ symbolName: String) throws -> AsyncFunctionPointer {
                try AsyncFunctionPointer.resolve(at: SemanticFixtureSubjects.offset(forSymbolNamed: symbolName, in: machO), in: machO.context)
            }
            globalFunction = try record("$s15SymbolTestsCore19globalAsyncFunctionSiyYaFTu")
            vtableMethod = try record("$s15SymbolTestsCore19VTableEntryVariantsO0D8BaseTestC11asyncMethodSiyYaFTu")
            distributedThunk = try record("$s15SymbolTestsCore17DistributedActorsO0D9ActorTestC19parameterizedMethod5label5countS2S_SitYaKFTETu")
        }
    }

    // MARK: - Section records picked by shape

    /// Three capture descriptors whose metadata source arrays have zero, one
    /// and several entries.
    struct CaptureDescriptors {
        /// A non-generic closure's context: captured values only.
        let withoutMetadataSources: CaptureDescriptor
        /// A closure inside a one-parameter generic function.
        let withSingleMetadataSource: CaptureDescriptor
        /// A closure inside a two-parameter generic function.
        let withMultipleMetadataSources: CaptureDescriptor

        var all: [(label: String, descriptor: CaptureDescriptor)] {
            [
                ("withoutMetadataSources", withoutMetadataSources),
                ("withSingleMetadataSource", withSingleMetadataSource),
                ("withMultipleMetadataSources", withMultipleMetadataSources),
            ]
        }

        init(in machO: some MachOSwiftSectionRepresentableWithCache) throws {
            let descriptors = try machO.swift.captureDescriptors
            withoutMetadataSources = try required(descriptors.first { $0.numberOfMetadataSources == 0 && $0.numberOfCaptureTypes > 0 })
            withSingleMetadataSource = try required(descriptors.first { $0.numberOfMetadataSources == 1 })
            withMultipleMetadataSources = try required(descriptors.first { $0.numberOfMetadataSources > 1 })
        }
    }

    /// The two `__swift5_acfuncs` records worth telling apart: the
    /// non-generic `DistributedActorTest.remoteMethod(value:)` and the one
    /// distributed target with a generic signature.
    struct AccessibleFunctionRecords {
        let nonGeneric: AccessibleFunctionRecord
        let generic: AccessibleFunctionRecord

        var all: [(label: String, record: AccessibleFunctionRecord)] {
            [("nonGeneric", nonGeneric), ("generic", generic)]
        }

        init(in machO: some MachOSwiftSectionRepresentableWithCache) throws {
            let records = try machO.swift.accessibleFunctionRecords
            nonGeneric = try required(
                try records.first { record in
                    try record.name(in: machO.context).contains("remoteMethod") && record.resolvedDirectOffset(from: \.genericEnvironment) == nil
                }
            )
            generic = try required(records.first { $0.resolvedDirectOffset(from: \.genericEnvironment) != nil })
        }
    }

    // MARK: - Metadata patterns

    /// The value metadata pattern of `GenericStructNonRequirement<A>`,
    /// reached through the type's generic context header.
    static func genericValueMetadataPattern(
        in machO: some MachOSwiftSectionRepresentableWithCache
    ) throws -> GenericValueMetadataPattern {
        let descriptor = try structDescriptor(named: "GenericStructNonRequirement", in: machO)
        let genericContext = try required(try descriptor.typeGenericContext(in: machO.context))
        let patternOffset = try required(genericContext.header.resolvedDirectOffset(from: \.defaultInstantiationPattern))
        return try GenericValueMetadataPattern.resolve(at: patternOffset, in: machO.context)
    }

    /// The class metadata pattern of `GenericClassNonRequirement<A>`.
    static func genericClassMetadataPattern(
        in machO: some MachOSwiftSectionRepresentableWithCache
    ) throws -> GenericClassMetadataPattern {
        let descriptor = try classDescriptor(named: "GenericClassNonRequirement", in: machO)
        let genericContext = try required(try descriptor.typeGenericContext(in: machO.context))
        let patternOffset = try required(genericContext.header.resolvedDirectOffset(from: \.defaultInstantiationPattern))
        return try GenericClassMetadataPattern.resolve(at: patternOffset, in: machO.context)
    }

    /// The resilient class pattern of `ResilientClassFixtures.ResilientChild`,
    /// which hangs off its singleton metadata initialization record.
    static func resilientClassMetadataPattern(
        in machO: some MachOSwiftSectionRepresentableWithCache
    ) throws -> ResilientClassMetadataPattern {
        let descriptor = try classDescriptor(named: "ResilientChild", in: machO)
        let resilientChild = try Class(descriptor: descriptor, in: machO.context)
        let initialization = try required(resilientChild.singletonMetadataInitialization)
        let patternOffset = try required(initialization.resolvedDirectOffset(from: \.incompleteMetadata))
        return try ResilientClassMetadataPattern.resolve(at: patternOffset, in: machO.context)
    }
}
