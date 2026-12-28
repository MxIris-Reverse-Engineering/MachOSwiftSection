import MachOKit
import MachOSwiftSection
@_spi(Internals) import SwiftInspection
import Demangling

/// Whether the records of an image tell enough about a type to name bytes of it.
///
/// The layout engine works out sizes and offsets from field records, and two
/// kinds of record mislead it without a trace:
///
/// - **None at all.** A type whose storage was not recorded is taken for empty, so
///   the size of whatever stores it and the offset of all that follows it are
///   wrong. Such a type is refused, however deep it lies.
/// - **`OpaquePointer`.** The compiler records a C++ foreign reference as one
///   (`GenReflection.cpp`, `FieldTypeMetadataBuilder.addField`: "UFOs are opaque
///   pointers for now"). The first may hold any address but null, the second none
///   of the low 4 GiB, so they lend different numbers of extra inhabitants, and an
///   aggregate may lend another field's. Both readings are worked out, and an
///   answer is given when they agree.
///
/// The extra inhabitants themselves are `ExtraInhabitantBridge`'s.
extension StaticTypeLayoutResolver {
    /// A field or case payload recorded as `OpaquePointer`. Told apart by its
    /// record: an image compiled without reflection names gives every field the
    /// same, empty one.
    struct OpaquePointerField: Hashable {
        let image: ObjectIdentifier
        let recordOffset: Int
        /// For a message only.
        let name: String
    }

    /// A type as one image spells it. The image is part of it: a C type laid out
    /// from the record of one image may have none in another.
    struct StoredTypeKey: Hashable {
        let image: ObjectIdentifier
        let typeKey: String
    }

    // MARK: - Reading a record

    /// The type a field or case record names, its parameters still open.
    func recordedTypeNode(forMangledTypeName mangledTypeName: MangledName, in image: ImageReference<MachO>) throws -> Node {
        let typeNode: Node
        do {
            typeNode = try SymbolicDemangler.demangleType(for: mangledTypeName, in: image.machO.context)
        } catch {
            throw LayoutResolutionError.unknown(.demangleFailure)
        }
        guard readsOpaquePointerFieldsAsReferences, Self.isOpaquePointer(typeNode) else { return typeNode }
        return Node.create(kind: .type, children: [Node.create(kind: .builtinTypeName, text: "Builtin.NativeObject")])
    }

    private static func isOpaquePointer(_ typeNode: Node) -> Bool {
        let node = typeNode.kind == .type ? typeNode.firstChild ?? typeNode : typeNode
        return node.kind == .structure && LayoutTypeNaming.nominalQualifiedName(of: node) == "Swift.OpaquePointer"
    }

    // MARK: - Agreeing on an answer

    /// What `question` finds, when it is the same however the fields recorded as
    /// `OpaquePointer` are read.
    ///
    /// Extra inhabitants only ever grow from the first reading to the second, and
    /// a size only ever shrinks. So answers equal down to the number of extra
    /// inhabitants (`isSettled`) hold for every mixture of the two readings; with
    /// one such field there is no mixture, and it is enough that the answers say
    /// the same (`isSame`).
    /// The fields are to be found first (``opaquePointerFields(storedIn:in:)``),
    /// which refuses what `question` could go wrong or on for ever with.
    func answer<Answer>(
        readingOpaquePointerFields fields: Set<OpaquePointerField>,
        isSettled: (Answer, Answer) -> Bool,
        isSame: (Answer, Answer) -> Bool,
        _ question: (StaticTypeLayoutResolver<MachO>) throws -> Answer
    ) throws -> Answer {
        let answer = try question(self)
        guard !fields.isEmpty else { return answer }
        let otherAnswer = try question(referenceReadingResolver)
        guard isSettled(answer, otherAnswer) || (fields.count == 1 && isSame(answer, otherAnswer)) else {
            throw ExtraInhabitantError.ambiguousOpaquePointer(fields: fields.map(\.name).sorted())
        }
        return answer
    }

    // MARK: - Walking what is stored

    /// The fields recorded as `OpaquePointer` a value of the type stores inline,
    /// however deep. Throws when it stores something the image keeps no record of,
    /// or something whose record does not tell its layout.
    ///
    /// Stops where a layout comes from a table or a record of its own, and at every
    /// pointer.
    func opaquePointerFields(storedIn typeNode: Node, in originImage: ImageReference<MachO>) throws -> Set<OpaquePointerField> {
        let node = unwrappedType(typeNode)
        switch node.kind {
        case .structure, .boundGenericStructure, .enum, .boundGenericEnum, .typeAlias:
            guard let qualifiedTypeName = LayoutTypeNaming.nominalQualifiedName(of: node) else { return [] }
            let environment = GenericArgumentEnvironment.make(forInstantiatedTypeNode: node)
            let key = StoredTypeKey(
                image: ObjectIdentifier(originImage),
                typeKey: environment.isEmpty ? qualifiedTypeName : Self.instantiationKey(of: node, qualifiedTypeName: qualifiedTypeName)
            )
            if let knownFields = opaquePointerFieldsByTypeKey[key] { return knownFields }
            // A type that stores itself, or itself with ever longer arguments, is a
            // malformed image's, and went on until the stack ran out: with a record
            // of its own the layout engine never walks into it, and does not notice.
            guard storedTypeKeysInProgress.count < Self.maximumStoredTypeDepth, storedTypeKeysInProgress.insert(key).inserted else {
                throw LayoutResolutionError.unknown(.cyclicLayout)
            }
            defer { storedTypeKeysInProgress.remove(key) }
            let foundFields = try opaquePointerFields(storedInNominalTypeNode: node, qualifiedTypeName: qualifiedTypeName, environment: environment, in: originImage)
            opaquePointerFieldsByTypeKey[key] = foundFields
            return foundFields
        case .tuple:
            return try node.children.compactMap { $0.first(of: .type) }.reduce(into: []) { fields, elementTypeNode in
                fields.formUnion(try opaquePointerFields(storedIn: elementTypeNode, in: originImage))
            }
        case .builtinFixedArray:
            return try opaquePointerFields(storedInArrayOf: node.children.at(1), countNode: node.firstChild, in: originImage)
        case .builtinBorrow:
            // Either the referent itself or a pointer to it, by attributes of the
            // referent (`borrowLayout(referentTypeNode:in:)`): a raw layout, for
            // one, is always borrowed by pointer, and a record does not say that
            // a type has one.
            throw ExtraInhabitantError.unsupportedTypeKind(nodeKindName: String(describing: node.kind))
        case .dependentMemberType:
            return try withAssociatedTypeWitness(forNode: node) { witnessNode, witnessImage in
                try opaquePointerFields(storedIn: witnessNode, in: witnessImage)
            }
        default:
            // A pointer, a function, an existential or a builtin type.
            return []
        }
    }

    /// An array of no elements stores none, whatever they are.
    private func opaquePointerFields(storedInArrayOf elementTypeNode: Node?, countNode: Node?, in originImage: ImageReference<MachO>) throws -> Set<OpaquePointerField> {
        guard let elementTypeNode, let count = countNode.map({ unwrappedType($0) }),
              count.kind != .negativeInteger, count.index != 0
        else { return [] }
        return try opaquePointerFields(storedIn: elementTypeNode, in: originImage)
    }

    private func opaquePointerFields(
        storedInNominalTypeNode node: Node,
        qualifiedTypeName: String,
        environment: GenericArgumentEnvironment,
        in originImage: ImageReference<MachO>
    ) throws -> Set<OpaquePointerField> {
        if let wrappedTypeNode = wrappedTypeNode(ofOptional: node) {
            return try opaquePointerFields(storedIn: wrappedTypeNode, in: originImage)
        }
        guard KnownLayoutTable.layout(forFullyQualifiedTypeName: qualifiedTypeName) == nil else { return [] }
        if qualifiedTypeName == "Swift.InlineArray" {
            let typeList = node.children.first { $0.kind == .typeList }
            return try opaquePointerFields(
                storedInArrayOf: typeList?.children.at(1).map { GenericArgumentEnvironment.markingMetatypesThick(in: $0) },
                countNode: typeList?.firstChild,
                in: originImage
            )
        }
        guard let resolved = imageUniverse.resolveType(byQualifiedTypeName: qualifiedTypeName) else {
            // Two types of one image share the name, and a record found by it may
            // be the other's.
            if case .ambiguousTypeName = imageUniverse.unresolvedTypeReason(forQualifiedTypeName: qualifiedTypeName) {
                throw LayoutResolutionError.unknown(.ambiguousTypeName(qualifiedTypeName: qualifiedTypeName))
            }
            // A C type laid out from its record, or one the layout engine reports.
            return []
        }
        if case .class = resolved.descriptor { return [] }
        let hasRecordOfItsOwn = originImage.builtinLayoutIndex.layout(forTypeName: qualifiedTypeName) != nil
            || resolved.image.builtinLayoutIndex.layout(forTypeName: qualifiedTypeName) != nil
        guard !resolved.descriptor.typeContextDescriptor.hasForeignMetadataInitialization else {
            // A C type, whose fields and cases do not tell its layout.
            guard hasRecordOfItsOwn || imageUniverse.recordedLayout(ofImportedTypeNamed: qualifiedTypeName) != nil else {
                throw ExtraInhabitantError.importedType(qualifiedTypeName: qualifiedTypeName)
            }
            return []
        }
        // Of an enum with several payloads no byte is named but the tag byte behind
        // it, and an `@objc` one, which has no field descriptor, is its raw value:
        // the size is all that matters, and the record gives it. Of any other type
        // with a record the fields are looked at all the same: which of them lends
        // its extra inhabitants, and where it lies, is still computed.
        if hasRecordOfItsOwn, let enumDescriptor = resolved.descriptor.enum,
           enumDescriptor.numberOfPayloadCases > 1 || enumDescriptor.layout.fieldDescriptor.relativeOffset == 0 {
            return []
        }
        return try opaquePointerFields(
            storedByFieldsOf: resolved.descriptor,
            qualifiedTypeName: qualifiedTypeName,
            hasRecordOfItsOwn: hasRecordOfItsOwn,
            environment: environment,
            in: resolved.image
        )
    }

    /// `hasRecordOfItsOwn` says that the image records the layout of the type
    /// itself (`__swift5_builtin`).
    func opaquePointerFields(
        storedByFieldsOf typeDescriptor: TypeContextDescriptorWrapper,
        qualifiedTypeName: String,
        hasRecordOfItsOwn: Bool,
        environment: GenericArgumentEnvironment,
        in image: ImageReference<MachO>
    ) throws -> Set<OpaquePointerField> {
        let descriptor = typeDescriptor.typeContextDescriptor
        // Compiled without reflection metadata. An `@objc` enum has none either
        // way, but a record of its own.
        guard descriptor.layout.fieldDescriptor.relativeOffset != 0 else {
            throw typeDescriptor.isEnum
                ? ExtraInhabitantError.missingFieldDescriptor(qualifiedTypeName: qualifiedTypeName)
                : ExtraInhabitantError.unrecordedStorage(qualifiedTypeName: qualifiedTypeName)
        }
        let context = image.machO.context
        let records = try descriptor.fieldDescriptor(in: context).records(in: context)
        // A generic struct that suppresses a protocol, `Copyable` as a rule, and
        // lists no field may be empty, and may be a `@_rawLayout` type: before
        // Swift 6.4 the compiler recorded nothing of a generic one's storage
        // unless its size was fixed, and it still does not for `likeArrayOf:`.
        if typeDescriptor.isStruct, records.isEmpty, !hasRecordOfItsOwn,
           descriptor.layout.flags.isGeneric, descriptor.layout.flags.hasInvertibleProtocols {
            throw ExtraInhabitantError.unrecordedStorage(qualifiedTypeName: qualifiedTypeName)
        }
        let fieldEnvironment = environment.augmented(
            withRequirementFacts: ClassBoundGenericParameterAnalysis.layoutFacts(of: descriptor, in: image, imageUniverse: imageUniverse)
        )
        var fields: Set<OpaquePointerField> = []
        for (recordIndex, record) in records.enumerated() where !record.layout.flags.contains(.isIndirectCase) {
            // Raw storage is what the record says, not what the type it is like is.
            if hasRecordOfItsOwn, try Self.isRawLayoutStorageRecord(record, in: image) { continue }
            let mangledTypeName = try record.mangledTypeName(in: context)
            guard !mangledTypeName.isEmpty else { continue }
            let typeNode = try recordedTypeNode(forMangledTypeName: mangledTypeName, in: image)
            if Self.isOpaquePointer(typeNode) {
                let fieldName = try record.fieldName(in: context)
                fields.insert(OpaquePointerField(
                    image: ObjectIdentifier(image),
                    recordOffset: record.offset,
                    name: "\(qualifiedTypeName).\(fieldName.isEmpty ? "#\(recordIndex)" : fieldName)"
                ))
            } else {
                fields.formUnion(try opaquePointerFields(storedIn: fieldEnvironment.substitutingForLayout(in: typeNode), in: image))
            }
        }
        return fields
    }

    /// Deeper than values nest: a SwiftUI view goes one deeper per modifier.
    private static var maximumStoredTypeDepth: Int { 128 }
}
