import MachOBase
import MachOSwiftSection

/// Emits the contexts of a ``Swift4_2ContextGraph`` in the Swift 5 layout, and
/// then points at them what pointed at the old records.
final class Swift4_2ContextRewriter {
    private let image: LegacyImage
    private let graph: Swift4_2ContextGraph
    private let names: Swift4_2MangledNames
    private let reflectionRecords: Swift4_2ReflectionRecords
    private let protocols: Swift4_2ProtocolTable
    private let emitter: ContextEmitter
    private let skippedRecords: SkippedRecordList

    /// The new records, by the address of the old one. Several old modules of
    /// one name have one new record, and an anonymous context that a type goes
    /// by the address of is still its own.
    private(set) var newAddresses: [UInt64: UInt64] = [:]
    /// What turned out to be nowhere in the file.
    private(set) var unrecordedFacts: UnrecordedSwiftFacts = []

    /// Descriptors whose superclass may get its new record after them.
    private var pendingSuperclassReferences: [(address: UInt64, superclass: UInt64)] = []
    /// The anonymous contexts that stay where they are, and the new record
    /// each is to be declared in.
    private var pendingAnonymousContexts: [(address: UInt64, parent: UInt64)] = []
    /// Slots with the address of an old record.
    private var slots: Set<UInt64> = []

    init(
        graph: Swift4_2ContextGraph,
        names: Swift4_2MangledNames,
        reflectionRecords: Swift4_2ReflectionRecords,
        protocols: Swift4_2ProtocolTable,
        emitter: ContextEmitter,
        skippedRecords: SkippedRecordList
    ) {
        image = emitter.image
        self.graph = graph
        self.names = names
        self.reflectionRecords = reflectionRecords
        self.protocols = protocols
        self.emitter = emitter
        self.skippedRecords = skippedRecords
    }

    // MARK: - Emitting

    /// Appends the new records. The old ones and everything else in the file
    /// are left as they are, and can still be read.
    func emitContexts() throws {
        for context in graph.contextsInOrder {
            newAddresses[context.address] = try emit(context)
        }
    }

    private func emit(_ context: Swift4_2Context) throws -> UInt64 {
        if case .module(let name) = context.content {
            return try emitter.module(named: name)
        }
        let parent = try newParent(of: context)
        switch context.content {
        case .module(let name):
            return try emitter.module(named: name)
        case .extension(let extendedTypeName):
            return try emitter.extensionContext(parent: parent, extendedTypeName: names.name(at: extendedTypeName).address, isUnique: context.isUnique, genericSignature: signature(of: context))
        case .anonymous:
            return try emitAnonymousContext(context, parent: parent)
        case .type(let typeDescriptor):
            return try emit(typeDescriptor, of: context, parent: parent)
        }
    }

    private func newParent(of context: Swift4_2Context) throws -> EmittedReference {
        switch graph.parent(of: context) {
        case .externalSlot(let slot):
            return .indirect(throughSlotAt: slot)
        case .context(let parentAddress):
            // The graph has the parent first.
            guard let newAddress = newAddresses[parentAddress] else { throw image.outOfBounds(parentAddress) }
            return .direct(newAddress)
        case .none:
            throw image.outOfBounds(context.address)
        }
    }

    private func emitAnonymousContext(_ context: Swift4_2Context, parent: EmittedReference) throws -> UInt64 {
        guard let enclosure = graph.enclosures[context.address] else {
            return try emitter.anonymousContext(parent: parent, genericSignature: signature(of: context))
        }
        if !enclosure.isRecorded {
            unrecordedFacts.insert(.enclosingTypes)
        }
        let surroundingContext = if case .extension(let extendedTypeName) = enclosure.surroundings {
            try EmittedReference.direct(emitter.extensionContext(parent: parent, extendedTypeName: emitter.address(ofString: extendedTypeName)))
        } else {
            parent
        }
        switch enclosure.naming {
        case .declaredName:
            return try emitter.anonymousContext(parent: surroundingContext)
        case .mangledName(let mangledName):
            return try emitter.anonymousContext(parent: surroundingContext, mangledName: emitter.address(ofString: mangledName))
        case .position:
            // Two anonymous contexts around a type are how Swift 5 has a local
            // one, which readers without a symbol naming the function call
            // after the address of the inner. That one stays, so that the name
            // has an address of the original file.
            try pendingAnonymousContexts.append((context.address, emitter.anonymousContext(parent: surroundingContext)))
            return context.address
        }
    }

    private func emit(_ typeDescriptor: Swift4_2Context.TypeDescriptor, of context: Swift4_2Context, parent: EmittedReference) throws -> UInt64 {
        let fieldDescriptor = reflectionRecords.fieldDescriptor(of: context, in: graph)
        if fieldDescriptor == nil, typeDescriptor.hasReflectableFields {
            unrecordedFacts.insert(.fieldTypes)
        }
        let genericContext = signature(of: context).map { signature in
            TypeDescriptorSpecification.GenericContext(
                signature: signature,
                instantiationCache: context.genericSignature?.instantiationCache,
                defaultInstantiationPattern: context.genericSignature?.instantiationPattern
            )
        }
        let kind: TypeDescriptorSpecification.Kind = switch typeDescriptor.kind {
        case .structure(let fieldCount, let fieldOffsetVectorOffset):
            .structure(fieldCount: fieldCount, fieldOffsetVectorOffset: fieldOffsetVectorOffset)
        case .enumeration(let payloadCaseCountAndPayloadSizeOffset, let emptyCaseCount):
            .enumeration(payloadCaseCountAndPayloadSizeOffset: payloadCaseCountAndPayloadSizeOffset, emptyCaseCount: emptyCaseCount)
        case .class(let classDescriptor):
            try .class(classSpecification(of: classDescriptor, flags: typeDescriptor.flags, of: context, fieldDescriptor: fieldDescriptor))
        }
        let newAddress = try emitter.typeDescriptor(TypeDescriptorSpecification(
            kind: kind,
            isUnique: context.isUnique,
            // The old name of a type from C is the C declaration's, so there is
            // no other to record beside it.
            name: typeDescriptor.name,
            importInfo: TypeDescriptorSpecification.ImportInfo(isCTypedef: typeDescriptor.flags.isCTypedef, relatedEntityName: typeDescriptor.relatedEntityName),
            parent: parent,
            accessFunction: typeDescriptor.accessFunction,
            fieldDescriptor: fieldDescriptor?.address,
            genericContext: genericContext
        ))
        if typeDescriptor.flags.hasResilientSuperclass, case .class(let classDescriptor) = typeDescriptor.kind, case .context(let superclass) = classDescriptor.superclass {
            pendingSuperclassReferences.append((emitter.resilientSuperclassAddress(ofClassAt: newAddress, genericContext: genericContext), superclass))
        }
        return newAddress
    }

    // MARK: - Classes

    private func classSpecification(
        of classDescriptor: Swift4_2Context.ClassDescriptor,
        flags: Swift4_2TypeDescriptorFlags,
        of context: Swift4_2Context,
        fieldDescriptor: Swift4_2ReflectionRecords.FieldDescriptor?
    ) throws -> ClassSpecification {
        let bounds: ClassSpecification.Bounds
        if flags.hasResilientSuperclass {
            let (superclassKind, superclass) = resilientSuperclass(of: classDescriptor)
            bounds = .resilient(boundsAddress: classDescriptor.boundsAddress, superclassKind: superclassKind, superclass: superclass)
        } else {
            bounds = .fixed(negativeSizeInWords: classDescriptor.negativeSizeInWords, positiveSizeInWords: classDescriptor.positiveSizeInWords)
        }
        return ClassSpecification(
            superclassName: try superclassName(of: classDescriptor, of: context, fieldDescriptor: fieldDescriptor),
            bounds: bounds,
            areImmediateMembersNegative: flags.areImmediateMembersNegative,
            immediateMemberCount: classDescriptor.immediateMemberCount,
            fieldCount: classDescriptor.fieldCount,
            fieldOffsetVectorOffset: classDescriptor.fieldOffsetVectorOffset,
            vTable: classDescriptor.vTable
        )
    }

    /// The kind of reference and its target; `nil` for one written later.
    private func resilientSuperclass(of classDescriptor: Swift4_2Context.ClassDescriptor) -> (kind: TypeReferenceKind, target: UInt64?) {
        switch classDescriptor.superclass {
        case .context, nil:
            return (.directTypeDescriptor, nil)
        case .slot(let slot, _):
            slots.insert(slot)
            return (.indirectTypeDescriptor, slot)
        case .externalSlot(let slot):
            return (.indirectTypeDescriptor, slot)
        case .objectiveCClass(_, let slot):
            return (.indirectObjCClass, slot)
        }
    }

    /// The superclass as a mangled name. The field descriptor has it with its
    /// generic arguments; what the class descriptor refers to is the superclass
    /// without them.
    private func superclassName(
        of classDescriptor: Swift4_2Context.ClassDescriptor,
        of context: Swift4_2Context,
        fieldDescriptor: Swift4_2ReflectionRecords.FieldDescriptor?
    ) throws -> UInt64? {
        var recordedNameProblem: String?
        if let recordedName = fieldDescriptor?.superclassName {
            do {
                return try graph.rewritableName(at: recordedName).address
            } catch {
                recordedNameProblem = SkippedRecordList.reason(of: error)
            }
        }
        switch classDescriptor.superclass {
        case nil:
            // Either both records have one or neither, in a file that is
            // whole.
            return recordedNameProblem.flatMap { skipSuperclass(of: context, reason: $0) }
        case .context(let superclass), .slot(_, let superclass):
            guard graph.contexts[superclass] != nil else {
                return skipSuperclass(of: context, reason: "the superclass at \(superclass.hexadecimalDescription) cannot be read")
            }
            return try names.appendReference(to: superclass, isIndirect: false)
        case .externalSlot(let slot):
            return try names.appendReference(to: slot, isIndirect: true)
        case .objectiveCClass(let name, _):
            guard let nameAddress = try emitter.address(ofObjectiveCClassNamed: name) else {
                return skipSuperclass(of: context, reason: "the superclass has the name '\(name)', which has no spelling here")
            }
            return nameAddress
        }
    }

    /// Without its superclass a class looks like one that never had any, which
    /// a reader draws conclusions from.
    private func skipSuperclass(of context: Swift4_2Context, reason: String) -> UInt64? {
        unrecordedFacts.insert(.superclasses)
        skippedRecords.append(section: graph.section(leadingTo: context), address: context.address, reason: "the class is kept without its superclass: \(reason)")
        return nil
    }

    // MARK: - Generic signatures

    private func signature(of context: Swift4_2Context) -> GenericSignatureSpecification? {
        guard let genericSignature = context.genericSignature else { return nil }
        return GenericSignatureSpecification(
            parameters: genericSignature.parameters.map { .init(hasKeyArgument: $0.hasKeyArgument || $0.hasExtraArgument) },
            requirements: requirements(
                at: genericSignature.requirementAddresses,
                section: graph.section(leadingTo: context),
                parameterMangling: graph.parameterMangling(for: context)
            ),
            keyArgumentCount: genericSignature.argumentCount
        )
    }

    /// The constraints of a `where` clause, also of a conformance's. One that
    /// cannot be read is left out, and the clause then says less than the
    /// source does.
    func requirements(at addresses: some Sequence<UInt64>, section: String, parameterMangling: GenericParameterMangling) -> [GenericRequirementSpecification] {
        addresses.compactMap { requirementAddress in
            let specification = skippedRecords.reading(section: section, address: requirementAddress) {
                try requirement(at: requirementAddress, parameterMangling: parameterMangling)
            }
            if specification == nil {
                unrecordedFacts.insert(.genericRequirements)
            }
            return specification
        }
    }

    private func requirement(at address: UInt64, parameterMangling: GenericParameterMangling) throws -> GenericRequirementSpecification {
        let fields = RecordFields<Swift4_2Layout.GenericRequirement>(at: address)
        let flags = Swift4_2GenericRequirementFlags(rawValue: try image.uint32(at: fields.address(of: \.flags)))
        let contentAddress = fields.address(of: \.content)
        let subject = try self.subject(at: fields.address(of: \.parameter), parameterMangling: parameterMangling)
        let constraint: GenericRequirementSpecification.Constraint
        switch GenericRequirementKind(rawValue: flags.kind) {
        case .protocol:
            constraint = .conformance(try protocols.reference(at: contentAddress))
        case .sameType:
            constraint = .sameType(nameAddress: try constrainingTypeName(at: contentAddress))
        case .baseClass:
            constraint = .superclass(nameAddress: try constrainingTypeName(at: contentAddress))
        case .layout:
            let layout = try image.uint32(at: contentAddress)
            guard let layoutKind = GenericRequirementLayoutKind(rawValue: layout) else {
                throw UnreadableRecordError(reason: "the constraint asks for an unknown layout, \(layout)")
            }
            constraint = .layout(layoutKind)
        case .sameConformance, .sameShape, .invertedProtocols, nil:
            throw UnreadableRecordError(reason: "\(flags.kind) is no kind of constraint Swift 4.2 writes")
        }
        return GenericRequirementSpecification(subject: subject, constraint: constraint, hasKeyArgument: flags.hasKeyArgument || flags.hasExtraArgument)
    }

    private func constrainingTypeName(at address: UInt64) throws -> UInt64 {
        guard let nameAddress = try image.relativeTarget(at: address) else {
            throw UnreadableRecordError(reason: "the constraint does not name a type")
        }
        return try graph.rewritableName(at: nameAddress).address
    }

    /// The constrained parameter, or the associated type reached from it.
    private func subject(at address: UInt64, parameterMangling: GenericParameterMangling) throws -> String {
        let associatedTypePathFlag: UInt32 = 1
        var parameterWord = try image.uint32(at: address)
        var associatedTypes: [GenericParameterMangling.AssociatedType] = []
        if parameterWord & associatedTypePathFlag != 0 {
            guard let pathAddress = try image.relativeTarget(at: address, flagMask: associatedTypePathFlag) else {
                throw UnreadableRecordError(reason: "the constraint does not say what it constrains")
            }
            parameterWord = try image.uint32(at: pathAddress)
            let longestPath = 64
            var step = RecordFields<Swift4_2Layout.AssociatedTypeReference>(at: pathAddress + UInt64(MemoryLayout<UInt32>.size))
            while try image.uint32(at: step.address) != 0 {
                guard associatedTypes.count < longestPath else {
                    throw UnreadableRecordError(reason: "the path to the constrained associated type has no end")
                }
                associatedTypes.append(try protocols.associatedType(at: step))
                step = RecordFields(at: step.end)
            }
        }
        // Both forms have the index shifted out of the way of the flag.
        let parameterIndex = Int(parameterWord >> 1)
        guard let subject = parameterMangling.mangledName(ofParameterAt: parameterIndex, associatedTypes: associatedTypes) else {
            throw UnreadableRecordError(reason: "the constraint is on parameter \(parameterIndex)\(associatedTypes.map { ".\($0.name)" }.joined()), which has no spelling")
        }
        return subject
    }

    // MARK: - Moving references

    /// Points what refers to an old record at the new one: the symbolic
    /// references in mangled names, the slots some of them go through, and the
    /// metadata of the image's classes. The old records can no longer be found
    /// from anywhere afterwards.
    func moveReferences() throws {
        for (address, superclass) in pendingSuperclassReferences {
            try image.setRelativeReference(at: address, to: newAddresses[superclass])
        }
        for (address, parent) in pendingAnonymousContexts {
            try emitter.rewriteAnonymousContext(at: address, parent: .direct(parent))
        }
        for name in names.readableNames where name.referencedContexts.allSatisfy({ newAddresses[$0] != nil }) {
            for reference in name.references {
                switch reference.target {
                case .context(let context): try image.setRelativeReference(at: reference.address, to: newAddresses[context])
                case .slot(let slot, _): slots.insert(slot)
                case .externalSlot: break
                }
            }
        }
        for slot in slots {
            try moveSlot(at: slot)
        }
        try moveClassMetadata()
    }

    private func moveSlot(at slot: UInt64) throws {
        guard case .address(let oldAddress)? = try? image.pointerSlot(at: slot), let newAddress = newAddresses[oldAddress] else { return }
        try image.setUInt64(newAddress, at: slot)
    }

    private func moveClassMetadata() throws {
        for classMetadata in try image.swiftClassMetadata() {
            try moveSlot(at: classMetadata.address(of: \.descriptor))
        }
    }
}
