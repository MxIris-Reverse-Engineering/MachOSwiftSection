import MachOKit
import MachOSwiftSection
@_spi(Internals) import SwiftInspection
import Demangling

/// Which bytes a type's extra inhabitants are written in, for the resolver —
/// `layout(forTypeNode:in:)` only counts them.
///
/// The rules are IRGen's (`getFixedExtraInhabitantValue` of each type info),
/// which the runtime's value witnesses repeat; they are part of the ABI, the same
/// from Swift 5.0 on. This walks the type a second time instead of carrying the
/// bytes along in `StaticTypeLayout`, and answers only when it counts as many as
/// the layout does. That catches a leaf rule that does not fit its type, on either
/// side. It does **not** catch a layout that is wrong itself: field offsets and
/// the choice of the field that lends its extra inhabitants come from the layout,
/// and move with it. Nor does it catch a type whose compiler disagrees with itself
/// (`referenceStorageRun(forNode:in:)`), or one that stores something no record
/// describes (`refuseUnrecordedStorage(inTypeNode:in:)`); those are refused by
/// name.
extension StaticTypeLayoutResolver {
    /// The extra inhabitants of a type, `nil` for one that has none. Throws an
    /// `ExtraInhabitantError` or a `LayoutResolutionError` when they are not known.
    func extraInhabitantRun(forTypeNode typeNode: Node, in originImage: ImageReference<MachO>) throws -> ExtraInhabitantRun? {
        let cpuType = originImage.machO.header.cpuType
        guard Self.layoutEngineCovers(cpuType) else { throw ExtraInhabitantError.unsupportedArchitecture }
        let layoutCount = try layout(forTypeNode: typeNode, in: originImage).extraInhabitantCount
        try refuseUnrecordedStorage(inTypeNode: typeNode, in: originImage)
        guard layoutCount > 0 else { return nil }
        guard cpuType == .arm64 else { throw ExtraInhabitantError.unsupportedArchitecture }
        let run = try derivedRun(forNode: unwrappedType(typeNode), in: originImage)
        guard let run, run.count == layoutCount else {
            throw ExtraInhabitantError.countMismatch(derivedCount: run?.count ?? 0, layoutCount: layoutCount)
        }
        return run
    }

    /// The layout engine counts a word as eight bytes.
    static func layoutEngineCovers(_ cpuType: CPUType?) -> Bool {
        cpuType == .arm64 || cpuType == .x86_64
    }

    private func derivedRun(forNode node: Node, in originImage: ImageReference<MachO>) throws -> ExtraInhabitantRun? {
        switch node.kind {
        case .builtinTypeName:
            return try builtinRun(forNode: node)
        case .class, .boundGenericClass, .cFunctionPointer, .objCBlock, .escapingObjCBlock:
            return .managedPointer
        case .functionType:
            // The function pointer; the context word behind it is not looked at.
            return .managedPointer
        case .metatype, .existentialMetatype:
            // One with storage, or it would have no extra inhabitant: the
            // metadata pointer comes first.
            return .managedPointer
        case .structure, .boundGenericStructure:
            return try structureRun(forNode: node, in: originImage)
        case .enum, .boundGenericEnum:
            return try enumRun(forNode: node, in: originImage)
        case .typeAlias:
            return try cImportedTypeAliasRun(forNode: node)
        case .tuple:
            return try tupleRun(forNode: node, in: originImage)
        case .protocolList, .protocolListWithAnyObject, .protocolListWithClass, .constrainedExistential:
            return try existentialRun(forNode: node, in: originImage)
        case .symbolicExtendedExistentialType:
            guard let existentialType = ExtendedExistentialTypeResolution.existentialType(of: node) else {
                throw ExtraInhabitantError.unsupportedTypeKind(nodeKindName: "extendedExistential(no-shape)")
            }
            return try extraInhabitantRun(forTypeNode: existentialType, in: originImage)
        case .unowned, .unmanaged, .weak:
            return try referenceStorageRun(forNode: node, in: originImage)
        case .builtinFixedArray:
            // The first element's, at the array's start.
            guard let elementTypeNode = node.children.at(1) else { return nil }
            return try extraInhabitantRun(forTypeNode: elementTypeNode, in: originImage)
        case .dependentMemberType:
            return try withAssociatedTypeWitness(forNode: node) { witnessNode, witnessImage in
                try extraInhabitantRun(forTypeNode: witnessNode, in: witnessImage)
            }
        default:
            throw ExtraInhabitantError.unsupportedTypeKind(nodeKindName: String(describing: node.kind))
        }
    }

    // MARK: - Storage without a record

    /// Refuses a type that stores, however deep, something the image keeps no
    /// record of. The layout engine takes it for empty, so its own size and the
    /// offset of all that follows it are wrong, and with them any byte named here.
    ///
    /// Walks what the layout walked — the caller laid the type out before — and
    /// stops where a layout comes from a table or a record of its own.
    private func refuseUnrecordedStorage(inTypeNode typeNode: Node, in originImage: ImageReference<MachO>) throws {
        let node = unwrappedType(typeNode)
        switch node.kind {
        case .structure, .boundGenericStructure, .enum, .boundGenericEnum, .typeAlias:
            guard let qualifiedTypeName = LayoutTypeNaming.nominalQualifiedName(of: node) else { return }
            let environment = GenericArgumentEnvironment.make(forInstantiatedTypeNode: node)
            let key = environment.isEmpty ? qualifiedTypeName : Self.instantiationKey(of: node, qualifiedTypeName: qualifiedTypeName)
            // Entered before the walk, so that a malformed type storing itself
            // ends it, and withdrawn when the type is refused.
            guard fullyRecordedTypeKeys.insert(key).inserted else { return }
            do {
                try refuseUnrecordedStorage(inNominalTypeNode: node, qualifiedTypeName: qualifiedTypeName, environment: environment, in: originImage)
            } catch {
                fullyRecordedTypeKeys.remove(key)
                throw error
            }
        case .tuple:
            for elementTypeNode in node.children.compactMap({ $0.first(of: .type) }) {
                try refuseUnrecordedStorage(inTypeNode: elementTypeNode, in: originImage)
            }
        case .builtinFixedArray:
            try refuseUnrecordedStorage(inArrayOf: node.children.at(1), countNode: node.firstChild, in: originImage)
        case .builtinBorrow:
            // Either the referent itself or a pointer to it, by attributes of the
            // referent (`borrowLayout(referentTypeNode:in:)`): a raw layout, for
            // one, is always borrowed by pointer, and a record does not say that
            // a type has one.
            throw ExtraInhabitantError.unsupportedTypeKind(nodeKindName: String(describing: node.kind))
        case .dependentMemberType:
            try withAssociatedTypeWitness(forNode: node) { witnessNode, witnessImage in
                try refuseUnrecordedStorage(inTypeNode: witnessNode, in: witnessImage)
            }
        default:
            // A pointer, a function, an existential or a builtin type.
            return
        }
    }

    /// An array of no elements stores none, whatever they are.
    private func refuseUnrecordedStorage(inArrayOf elementTypeNode: Node?, countNode: Node?, in originImage: ImageReference<MachO>) throws {
        guard let elementTypeNode, let count = countNode.map({ unwrappedType($0) }),
              count.kind != .negativeInteger, count.index != 0
        else { return }
        try refuseUnrecordedStorage(inTypeNode: elementTypeNode, in: originImage)
    }

    private func refuseUnrecordedStorage(
        inNominalTypeNode node: Node,
        qualifiedTypeName: String,
        environment: GenericArgumentEnvironment,
        in originImage: ImageReference<MachO>
    ) throws {
        if let wrappedTypeNode = wrappedTypeNode(ofOptional: node) {
            return try refuseUnrecordedStorage(inTypeNode: wrappedTypeNode, in: originImage)
        }
        guard KnownLayoutTable.layout(forFullyQualifiedTypeName: qualifiedTypeName) == nil else { return }
        if qualifiedTypeName == "Swift.InlineArray" {
            let typeList = node.children.first { $0.kind == .typeList }
            return try refuseUnrecordedStorage(
                inArrayOf: typeList?.children.at(1).map { GenericArgumentEnvironment.markingMetatypesThick(in: $0) },
                countNode: typeList?.firstChild,
                in: originImage
            )
        }
        // One that does not resolve was laid out from the record of a C type.
        guard let resolved = imageUniverse.resolveType(byQualifiedTypeName: qualifiedTypeName) else { return }
        if case .class = resolved.descriptor { return }
        let descriptor = resolved.descriptor.typeContextDescriptor
        let hasRecordOfItsOwn = originImage.builtinLayoutIndex.layout(forTypeName: qualifiedTypeName) != nil
            || resolved.image.builtinLayoutIndex.layout(forTypeName: qualifiedTypeName) != nil
        guard !descriptor.hasForeignMetadataInitialization else {
            // A C type, whose fields and cases do not tell its layout.
            guard hasRecordOfItsOwn else { throw ExtraInhabitantError.importedType(qualifiedTypeName: qualifiedTypeName) }
            return
        }
        // An enum with one is laid out from it whole. A struct's fields are looked
        // at all the same: which of them lends its extra inhabitants, and where it
        // lies, is still computed.
        if hasRecordOfItsOwn, resolved.descriptor.isEnum { return }
        // Compiled without reflection metadata. An `@objc` enum has none either
        // way, and is one of those above.
        guard descriptor.layout.fieldDescriptor.relativeOffset != 0 else {
            throw resolved.descriptor.isEnum
                ? ExtraInhabitantError.missingFieldDescriptor(qualifiedTypeName: qualifiedTypeName)
                : ExtraInhabitantError.unrecordedStorage(qualifiedTypeName: qualifiedTypeName)
        }
        let context = resolved.image.machO.context
        let records = try descriptor.fieldDescriptor(in: context).records(in: context)
        // A generic struct that suppresses a protocol, `Copyable` as a rule, and
        // lists no field may be empty, and may be a `@_rawLayout` type: before
        // Swift 6.4 the compiler recorded nothing of a generic one's storage
        // unless its size was fixed, and it still does not for `likeArrayOf:`.
        if resolved.descriptor.isStruct, records.isEmpty, !hasRecordOfItsOwn,
           descriptor.layout.flags.isGeneric, descriptor.layout.flags.hasInvertibleProtocols {
            throw ExtraInhabitantError.unrecordedStorage(qualifiedTypeName: qualifiedTypeName)
        }
        let fieldEnvironment = environment.augmented(
            withRequirementFacts: ClassBoundGenericParameterAnalysis.layoutFacts(of: descriptor, in: resolved.image, imageUniverse: imageUniverse)
        )
        for record in records where !record.layout.flags.contains(.isIndirectCase) {
            // Raw storage is what the record says, not what the type it is like is.
            if hasRecordOfItsOwn, try Self.isRawLayoutStorageRecord(record, in: resolved.image) { continue }
            let mangledTypeName = try record.mangledTypeName(in: context)
            guard !mangledTypeName.isEmpty else { continue }
            let storedTypeNode = fieldEnvironment.substitutingForLayout(in: try SymbolicDemangler.demangleType(for: mangledTypeName, in: context))
            try refuseUnrecordedStorage(inTypeNode: storedTypeNode, in: resolved.image)
        }
    }

    // MARK: - Leaves

    /// `Builtin.Job` and `Builtin.RawUnsafeContinuation` are left out: IRGen
    /// takes them for aligned pointers, the runtime's own witness tables for raw
    /// ones.
    private func builtinRun(forNode node: Node) throws -> ExtraInhabitantRun {
        switch node.text {
        case "Builtin.Int1": .bool
        case "Builtin.NativeObject", "Builtin.BridgeObject", "Builtin.UnknownObject": .managedPointer
        case "Builtin.RawPointer": .nonNullPointer
        default: throw ExtraInhabitantError.unsupportedTypeKind(nodeKindName: "builtin:\(node.text ?? "?")")
        }
    }

    /// The standard library types `KnownLayoutTable` answers by name.
    private static func frozenStandardLibraryRun(forQualifiedTypeName qualifiedTypeName: String) -> ExtraInhabitantRun? {
        switch qualifiedTypeName {
        case "Swift.Bool":
            .bool
        case "Swift.String", "Swift.Character":
            .string
        case "Swift.Array", "Swift.ContiguousArray", "Swift.Dictionary", "Swift.Set", "Swift.Unmanaged":
            .managedPointer
        case "Swift.UnsafeRawPointer", "Swift.UnsafeMutableRawPointer", "Swift.OpaquePointer",
             "Swift.UnsafePointer", "Swift.UnsafeMutablePointer", "Swift.AutoreleasingUnsafeMutablePointer",
             "Swift.CVaListPointer":
            .nonNullPointer
        default:
            nil
        }
    }

    /// `unowned` storage of one word holds only null besides a reference, and
    /// `unowned(unsafe)` whatever a plain reference does.
    ///
    /// Two shapes are refused. An **optional** `unowned(unsafe)` reference has
    /// spent the null address on its own `nil`, and the compiler disagrees with
    /// itself on what is left: a constant counts from 1 (`GenHeap.cpp`,
    /// `UNCHECKED_REF_STORAGE`, `index + IsOptional`), a value witness from 0. An
    /// existential with witness tables spreads the pattern over both words.
    private func referenceStorageRun(forNode node: Node, in originImage: ImageReference<MachO>) throws -> ExtraInhabitantRun {
        let referent = node.firstChild.map { unwrappedType($0) }
        let isOptional = referent.flatMap { LayoutTypeNaming.nominalQualifiedName(of: $0) } == "Swift.Optional"
        let isSingleWord = try layout(forTypeNode: node, in: originImage).size == 8
        guard isSingleWord, node.kind != .weak, !(isOptional && node.kind == .unmanaged) else {
            throw ExtraInhabitantError.unsupportedTypeKind(nodeKindName: "\(node.kind)\(isOptional ? "(optional)" : "")")
        }
        return node.kind == .unmanaged ? .managedPointer : .nonNullPointer
    }

    private func existentialRun(forNode node: Node, in originImage: ImageReference<MachO>) throws -> ExtraInhabitantRun {
        let composition = try existentialComposition(of: node, in: originImage)
        return composition.isError || composition.isClassBound ? .managedPointer : .opaqueExistential
    }

    /// A CF class is an object reference; any other C typedef is a C type.
    private func cImportedTypeAliasRun(forNode node: Node) throws -> ExtraInhabitantRun {
        guard let qualifiedTypeName = LayoutTypeNaming.nominalQualifiedName(of: node) else {
            throw LayoutResolutionError.unknown(.demangleFailure)
        }
        guard case .class? = imageUniverse.resolveType(byQualifiedTypeName: qualifiedTypeName)?.descriptor else {
            throw ExtraInhabitantError.importedType(qualifiedTypeName: qualifiedTypeName)
        }
        return .managedPointer
    }

    // MARK: - Aggregates

    private func structureRun(forNode node: Node, in originImage: ImageReference<MachO>) throws -> ExtraInhabitantRun? {
        guard let qualifiedTypeName = LayoutTypeNaming.nominalQualifiedName(of: node) else {
            throw LayoutResolutionError.unknown(.demangleFailure)
        }
        if let frozenRun = Self.frozenStandardLibraryRun(forQualifiedTypeName: qualifiedTypeName) { return frozenRun }
        // Laid out like its only field, whose descriptor a single-image scope
        // does not reach.
        if qualifiedTypeName == "Swift.InlineArray",
           let elementTypeNode = node.children.first(where: { $0.kind == .typeList })?.children.at(1) {
            return try extraInhabitantRun(forTypeNode: GenericArgumentEnvironment.markingMetatypesThick(in: elementTypeNode), in: originImage)
        }
        guard let resolved = imageUniverse.resolveType(byQualifiedTypeName: qualifiedTypeName) else {
            // Laid out all the same, so from the record the using image keeps of
            // a C type.
            throw ExtraInhabitantError.importedType(qualifiedTypeName: qualifiedTypeName)
        }
        guard let descriptor = resolved.descriptor.struct, !descriptor.hasForeignMetadataInitialization else {
            throw ExtraInhabitantError.importedType(qualifiedTypeName: qualifiedTypeName)
        }
        let environment = GenericArgumentEnvironment.make(forInstantiatedTypeNode: node).augmented(
            withRequirementFacts: ClassBoundGenericParameterAnalysis.layoutFacts(of: descriptor, in: resolved.image, imageUniverse: imageUniverse)
        )
        let context = resolved.image.machO.context
        var fieldTypeNodes: [Node] = []
        for record in try descriptor.fieldDescriptor(in: context).records(in: context) {
            guard try !Self.isRawLayoutStorageRecord(record, in: resolved.image) else { return nil }
            fieldTypeNodes.append(environment.substitutingForLayout(in: try SymbolicDemangler.demangleType(for: record.mangledTypeName(in: context), in: context)))
        }
        let fieldOffsets = try computeStructLayout(descriptor, in: resolved.image, environment: environment).fieldOffsets
        return try providingFieldRun(fieldTypeNodes: fieldTypeNodes, fieldOffsets: fieldOffsets, in: resolved.image)
    }

    private func tupleRun(forNode node: Node, in originImage: ImageReference<MachO>) throws -> ExtraInhabitantRun? {
        let elementTypeNodes = node.children.compactMap { $0.first(of: .type) }
        let elementLayouts = try elementTypeNodes.map { try layout(forTypeNode: $0, in: originImage) }
        let elementOffsets = try BasicLayout.computeOrUnknown(startOffset: 0, startAlignmentMask: 0, fieldLayouts: elementLayouts).fieldOffsets
        return try providingFieldRun(fieldTypeNodes: elementTypeNodes, fieldOffsets: elementOffsets, in: originImage)
    }

    /// The extra inhabitants of the field an aggregate lends: the one with the
    /// **most**, the earliest of several with as many — a tie is common, every
    /// pointer having the same saturated number (IRGen's
    /// `getFixedExtraInhabitantProvidingField`; the runtime's
    /// `swift_initStructMetadata` and `TupleCacheEntry`).
    private func providingFieldRun(fieldTypeNodes: [Node], fieldOffsets: [Int], in image: ImageReference<MachO>) throws -> ExtraInhabitantRun? {
        var provider: (typeNode: Node, offset: Int, count: Int)?
        for (fieldTypeNode, fieldOffset) in zip(fieldTypeNodes, fieldOffsets) {
            let count = try layout(forTypeNode: fieldTypeNode, in: image).extraInhabitantCount
            if count > provider?.count ?? 0 {
                provider = (fieldTypeNode, fieldOffset, count)
            }
        }
        guard let provider else { return nil }
        return try extraInhabitantRun(forTypeNode: provider.typeNode, in: image)?.shifted(byFieldOffset: provider.offset)
    }

    // MARK: - Enums

    /// The type inside an `Optional`, `nil` for any other type.
    func wrappedTypeNode(ofOptional typeNode: Node) -> Node? {
        let node = unwrappedType(typeNode)
        guard node.kind == .boundGenericEnum, LayoutTypeNaming.nominalQualifiedName(of: node) == "Swift.Optional" else { return nil }
        return node.children.first { $0.kind == .typeList }?.firstChild
    }

    private func enumRun(forNode node: Node, in originImage: ImageReference<MachO>) throws -> ExtraInhabitantRun? {
        guard let qualifiedTypeName = LayoutTypeNaming.nominalQualifiedName(of: node) else {
            throw LayoutResolutionError.unknown(.demangleFailure)
        }
        if qualifiedTypeName == "Swift.Optional" {
            guard let wrappedTypeNode = wrappedTypeNode(ofOptional: node) else {
                throw LayoutResolutionError.unknown(.genericParameterUnsubstituted)
            }
            return try extraInhabitantRun(forTypeNode: wrappedTypeNode, in: originImage)?.droppingFirst(1)
        }
        guard let resolved = imageUniverse.resolveType(byQualifiedTypeName: qualifiedTypeName) else {
            throw LayoutResolutionError.unknown(imageUniverse.unresolvedTypeReason(forQualifiedTypeName: qualifiedTypeName))
        }
        guard let descriptor = resolved.descriptor.enum, !descriptor.hasForeignMetadataInitialization else {
            throw ExtraInhabitantError.importedType(qualifiedTypeName: qualifiedTypeName)
        }
        let environment = GenericArgumentEnvironment.make(forInstantiatedTypeNode: node).augmented(
            withRequirementFacts: ClassBoundGenericParameterAnalysis.layoutFacts(of: descriptor, in: resolved.image, imageUniverse: imageUniverse)
        )
        return try enumRun(of: descriptor, qualifiedTypeName: qualifiedTypeName, in: resolved.image, environment: environment)
    }

    private func enumRun(
        of descriptor: EnumDescriptor,
        qualifiedTypeName: String,
        in image: ImageReference<MachO>,
        environment: GenericArgumentEnvironment
    ) throws -> ExtraInhabitantRun? {
        // An `@objc` enum is its raw value and has no extra inhabitant; nothing
        // in its descriptor says so, but the compiler never gives it a field
        // descriptor (`GenReflection.cpp`, `isReflectable`).
        guard descriptor.layout.fieldDescriptor.relativeOffset != 0 else {
            throw ExtraInhabitantError.missingFieldDescriptor(qualifiedTypeName: qualifiedTypeName)
        }
        switch descriptor.numberOfPayloadCases {
        case 0:
            let layout = Self.noPayloadEnumLayout(emptyCaseCount: descriptor.numberOfEmptyCases)
            return ExtraInhabitantRun(
                byteOffset: 0,
                byteCount: layout.size,
                firstValue: UInt64(descriptor.numberOfEmptyCases),
                count: layout.extraInhabitantCount
            )
        case 1:
            return try payloadRun(of: descriptor, in: image, environment: environment)?.droppingFirst(descriptor.numberOfEmptyCases)
        default:
            throw ExtraInhabitantError.multiPayloadEnum(qualifiedTypeName: qualifiedTypeName)
        }
    }

    /// The extra inhabitants of the payload of an enum with one payload case —
    /// the ones its empty cases are written as. `environment` binds the
    /// parameters its payload names.
    func payloadRun(
        of descriptor: EnumDescriptor,
        in image: ImageReference<MachO>,
        environment: GenericArgumentEnvironment
    ) throws -> ExtraInhabitantRun? {
        switch try singlePayload(of: descriptor, in: image, environment: environment) {
        case .indirect: .managedPointer
        case .type(let payloadTypeNode): try extraInhabitantRun(forTypeNode: payloadTypeNode, in: image)
        }
    }
}
