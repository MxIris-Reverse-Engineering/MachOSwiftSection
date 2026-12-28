import MachOSwiftSection
@_spi(Internals) import SwiftInspection
import Demangling

/// The public entry point: computes Swift struct/class stored-property field
/// offsets statically from a Mach-O file, without loading the process or
/// calling the runtime.
///
/// Resolution degrades per field: a field whose type cannot be resolved (a
/// cross-module resilient type, an unsupported kind, an unsubstituted generic
/// parameter) is reported as `unknown` rather than failing the whole type, so
/// callers (e.g. ABI diffing) can still consume the offsets that *are* known.
public struct StaticLayoutCalculator<MachO: MachOSwiftSectionRepresentableWithCache> {
    let imageUniverse: ImageUniverse<MachO>
    let resolver: StaticTypeLayoutResolver<MachO>

    /// Builds a single-image calculator over `machO`.
    public init(machO: MachO) throws {
        let universe = try ImageUniverse.singleImage(machO)
        self.imageUniverse = universe
        self.resolver = StaticTypeLayoutResolver(imageUniverse: universe)
    }

    /// Builds a calculator over an existing image universe (used by later
    /// dependency-closure phases).
    public init(imageUniverse: ImageUniverse<MachO>) {
        self.imageUniverse = imageUniverse
        self.resolver = StaticTypeLayoutResolver(imageUniverse: imageUniverse)
    }

    /// Computes the per-field layout of a struct or class type. Enums (which
    /// have no stored-property field-offset vector) return an empty field list.
    public func fieldLayout(of typeDescriptor: TypeContextDescriptorWrapper) throws -> AggregateFieldLayout {
        try fieldLayout(of: typeDescriptor, in: imageUniverse.rootImage, environment: .empty)
    }

    /// Computes the per-field layout of a *concrete generic instantiation* of
    /// `typeDescriptor` (e.g. `Foo<Int>`), substituting the type's depth-0
    /// generic parameters with `genericArguments`.
    ///
    /// `genericArguments` are the concrete type arguments as demangled,
    /// `.type`-wrapped `Node`s, in declaration order. Arguments that cannot be
    /// modelled statically (value / pack arguments, or a count that does not
    /// cover a referenced parameter) degrade the dependent fields to `.unknown`
    /// rather than yield a wrong offset — matching the engine's per-field
    /// degradation. An enum descriptor reports no fields (enums carry no
    /// field-offset vector); use `typeLayout(...)` for an enum's whole-type
    /// size.
    public func fieldLayout(
        of typeDescriptor: TypeContextDescriptorWrapper,
        genericArguments: [Node]
    ) throws -> AggregateFieldLayout {
        let environment = GenericArgumentEnvironment.make(forDepthZeroTypeArguments: genericArguments)
        return try fieldLayout(of: typeDescriptor, in: imageUniverse.rootImage, environment: environment)
    }

    /// Computes the per-field layout of a concrete generic instantiation given
    /// its bound-generic mangled name (e.g. a `Foo<Int>` type reference read
    /// from a binary). The instantiation's type descriptor is resolved by
    /// qualified name within the image universe — so a cross-module
    /// instantiation lays out against its defining image — and its depth-0
    /// arguments are captured from the bound-generic node. Throws `unknown` for
    /// a name that does not demangle, is not a bound-generic nominal type, or
    /// whose descriptor cannot be found.
    public func fieldLayout(forInstantiationMangledName mangledTypeName: MangledName) throws -> AggregateFieldLayout {
        let typeNode: Node
        do {
            typeNode = try SymbolicDemangler.demangleType(for: mangledTypeName, in: imageUniverse.rootImage.machO.context)
        } catch {
            throw LayoutResolutionError.unknown(.demangleFailure)
        }
        let node = typeNode.kind == .type ? (typeNode.firstChild ?? typeNode) : typeNode
        guard let qualifiedTypeName = LayoutTypeNaming.nominalQualifiedName(of: node) else {
            throw LayoutResolutionError.unknown(.demangleFailure)
        }
        guard let resolved = imageUniverse.resolveType(byQualifiedTypeName: qualifiedTypeName) else {
            throw LayoutResolutionError.unknown(imageUniverse.unresolvedTypeReason(forQualifiedTypeName: qualifiedTypeName))
        }
        let environment = GenericArgumentEnvironment.make(forInstantiatedTypeNode: node)
        return try fieldLayout(of: resolved.descriptor, in: resolved.image, environment: environment)
    }

    /// The resolved whole-type layout of a struct field type. Convenience for
    /// callers that want size/stride rather than per-field offsets.
    public func typeLayout(ofStruct structDescriptor: StructDescriptor) throws -> StaticTypeLayout {
        // Foreign (C-imported) structs: the builtin whole-type record is
        // authoritative; the structural path cannot see C bitfields/padding.
        if structDescriptor.hasForeignMetadataInitialization,
           let builtinLayout = foreignBuiltinLayout(of: structDescriptor, in: imageUniverse.rootImage) {
            return builtinLayout
        }
        return try resolver.computeStructLayout(structDescriptor, in: imageUniverse.rootImage).asStaticTypeLayout()
    }

    /// The resolved whole-type layout of any field type given by its mangled
    /// name (struct/class/enum/tuple/…), as the resolver would lay it out when
    /// reached as a stored field. Used by renderers that need a field type's
    /// size/extra-inhabitants (e.g. enum payload sizing) without a descriptor in
    /// hand.
    public func typeLayout(forMangledTypeName mangledTypeName: MangledName) throws -> StaticTypeLayout {
        try resolver.layout(forMangledTypeName: mangledTypeName, in: imageUniverse.rootImage)
    }

    /// The resolved whole-type layout of any struct/class/enum descriptor, as the
    /// resolver would lay it out. Demangles the descriptor's context to a node and
    /// resolves it (a class yields a single pointer). Used for enum whole-type
    /// sizing in renderers that hold a descriptor rather than a mangled name.
    public func typeLayout(forDescriptor typeDescriptor: TypeContextDescriptorWrapper) throws -> StaticTypeLayout {
        let node = try SymbolicDemangler.demangleContext(for: typeDescriptor.asContextDescriptorWrapper, in: imageUniverse.rootImage.machO.context)
        return try resolver.layout(forTypeNode: node, in: imageUniverse.rootImage)
    }

    /// The resolved whole-type layout of a field type given by its mangled
    /// name, lowered **in the context of** `contextDescriptor` — the descriptor
    /// whose field/payload record carries that mangled name. The context
    /// supplies what the bare mangled name alone cannot: the requirement
    /// signature's class-bound parameters (an unsubstituted `Element` payload of
    /// `enum Content<Element: AnyObject>` resolves as one object reference) and
    /// concrete same-type pins (`Value == Date`). For a non-generic descriptor
    /// this is exactly `typeLayout(forMangledTypeName:)`.
    public func typeLayout(
        forMangledTypeName mangledTypeName: MangledName,
        inContextOfDescriptor contextDescriptor: TypeContextDescriptorWrapper
    ) throws -> StaticTypeLayout {
        let image = imageUniverse.rootImage
        let environment = GenericArgumentEnvironment.empty.augmented(
            withRequirementFacts: ClassBoundGenericParameterAnalysis.layoutFacts(
                of: contextDescriptor.typeContextDescriptor,
                in: image,
                imageUniverse: imageUniverse
            )
        )
        return try resolver.layout(forMangledTypeName: mangledTypeName, in: image, environment: environment)
    }

    /// The per-case projection layout of an enum descriptor (payload/tag
    /// regions and per-case tag values), computed statically — including for
    /// generic enums whose layout is determined without arguments (class-bound
    /// payload parameters, or payloads not using any parameter). Returns `nil`
    /// for a non-enum descriptor, a no-payload enum, or an enum whose payload
    /// types cannot be resolved.
    public func enumCaseLayoutResult(forDescriptor typeDescriptor: TypeContextDescriptorWrapper) -> EnumLayoutCalculator.LayoutResult? {
        guard let enumDescriptor = typeDescriptor.enum else { return nil }
        return try? resolver.enumCaseLayoutResult(of: enumDescriptor, in: imageUniverse.rootImage)
    }

    // MARK: - Instantiations bound by a binding (evolution proposal `offline-generic-specialization`)

    /// `node` with every member of a concrete type projected through the
    /// witness records of this calculator's images — the images its layouts
    /// are computed over, so a field type projected here and the layout
    /// printed beside it read the same records.
    public func projectingConcreteMembers(in node: Node) -> Node {
        imageUniverse.projectingConcreteMembers(in: node)
    }

    /// The per-field layout of the instantiation `binding` makes of
    /// `typeDescriptor` — every depth of its generic signature bound, so a
    /// nested type of a specialized parent (`Outer<Int>.Inner<String>`)
    /// lays out too, which the depth-0 `genericArguments:` form cannot. An
    /// enum reports no fields.
    public func fieldLayout(
        of typeDescriptor: TypeContextDescriptorWrapper,
        genericArgumentBinding binding: GenericArgumentBinding
    ) throws -> AggregateFieldLayout {
        try fieldLayout(of: typeDescriptor, in: imageUniverse.rootImage, environment: .make(forBinding: binding))
    }

    /// The whole-type layout of a field or payload type, lowered in the
    /// context of `contextDescriptor` instantiated by `binding`: the
    /// binding's arguments first, then the requirement signature's facts for
    /// any parameter it leaves open.
    public func typeLayout(
        forMangledTypeName mangledTypeName: MangledName,
        inContextOfDescriptor contextDescriptor: TypeContextDescriptorWrapper,
        genericArgumentBinding binding: GenericArgumentBinding
    ) throws -> StaticTypeLayout {
        let image = imageUniverse.rootImage
        let environment = GenericArgumentEnvironment.make(forBinding: binding).augmented(
            withRequirementFacts: ClassBoundGenericParameterAnalysis.layoutFacts(
                of: contextDescriptor.typeContextDescriptor,
                in: image,
                imageUniverse: imageUniverse
            )
        )
        return try resolver.layout(forMangledTypeName: mangledTypeName, in: image, environment: environment)
    }

    /// The per-case projection layout of the instantiation `binding` makes
    /// of an enum descriptor: payloads that depend on the arguments resolve
    /// through them. `nil` as for the unbound form.
    public func enumCaseLayoutResult(
        forDescriptor typeDescriptor: TypeContextDescriptorWrapper,
        genericArgumentBinding binding: GenericArgumentBinding
    ) -> EnumLayoutCalculator.LayoutResult? {
        guard let enumDescriptor = typeDescriptor.enum else { return nil }
        return try? resolver.enumCaseLayoutResult(of: enumDescriptor, in: imageUniverse.rootImage, environment: .make(forBinding: binding))
    }

    // MARK: - Descriptor dispatch

    private func fieldLayout(
        of typeDescriptor: TypeContextDescriptorWrapper,
        in image: ImageReference<MachO>,
        environment: GenericArgumentEnvironment
    ) throws -> AggregateFieldLayout {
        if let structDescriptor = typeDescriptor.struct {
            return try fieldLayout(ofStruct: structDescriptor, in: image, environment: environment)
        }
        if let classDescriptor = typeDescriptor.class {
            return try fieldLayout(ofClass: classDescriptor, in: image, environment: environment)
        }
        // Enums carry no field-offset vector; report no fields.
        return AggregateFieldLayout(fields: [], size: 0, stride: 1, alignment: 1, extraInhabitantCount: 0)
    }

    // MARK: - Struct

    func fieldLayout(
        ofStruct descriptor: StructDescriptor,
        in image: ImageReference<MachO>,
        environment: GenericArgumentEnvironment
    ) throws -> AggregateFieldLayout {
        // Class-bound parameters lay out as one object reference even without
        // a substitution, so an unspecialized dump still resolves their fields.
        let environment = environment.augmented(
            withRequirementFacts: ClassBoundGenericParameterAnalysis.layoutFacts(of: descriptor, in: image, imageUniverse: imageUniverse)
        )
        let records = try resolver.fieldRecords(of: .struct(descriptor), in: image)
        let structural = try accumulateFieldLayout(
            records: records,
            startOffset: 0,
            startAlignmentMask: 0,
            in: image,
            environment: environment
        )
        // A C-imported (foreign) struct's Swift field records omit C-only
        // layout (bitfields, padding), so the structural accumulation is only
        // trustworthy when it reproduces the compiler-embedded
        // `__swift5_builtin` whole-type record — the same record the
        // field-type resolution path consults before ever accumulating. On
        // contradiction the builtin wins and every field degrades: a confident
        // wrong offset (`__C.NSDecimal._mantissa` at 0, really 4; `__C.PathData`
        // as a size-0 aggregate) is worse than an honest unknown. Without a
        // builtin record there is nothing to check against and the structural
        // result stands.
        if descriptor.hasForeignMetadataInitialization,
           let builtinLayout = foreignBuiltinLayout(of: descriptor, in: image) {
            let structuralMatchesBuiltin = structural.size == builtinLayout.size
                && structural.stride == builtinLayout.stride
                && structural.alignment == builtinLayout.alignment
            guard structuralMatchesBuiltin else {
                // Not a full agreement — but the offsets can still be proven
                // when both layouts are the same tight packing: if every
                // structurally-resolved field sits at the running sum of the
                // preceding fields' sizes and that sum equals the builtin
                // whole-type size, neither layout has room for any padding,
                // hidden storage, or bitfield the records cannot see, so both
                // are forced to the identical cumulative-sum offsets. This is
                // exactly a `#pragma pack` struct whose fields happen to be
                // naturally aligned anyway — `__C.CMTime` (8+4+4+8 == 24,
                // aggregate alignment 4 vs the structural natural 8; issue
                // #116). `Decimal` (records sum 16, builtin 20) and
                // `PathData` (no records) still fail the proof and degrade.
                // The whole-type facts always come from the builtin record.
                if fieldOffsetsProvenByTightPacking(structural: structural, builtinSize: builtinLayout.size) {
                    return AggregateFieldLayout(
                        fields: structural.fields,
                        size: builtinLayout.size,
                        stride: builtinLayout.stride,
                        alignment: builtinLayout.alignment,
                        extraInhabitantCount: builtinLayout.extraInhabitantCount
                    )
                }
                let degradedFields = structural.fields.map { field in
                    FieldLayoutEntry(
                        fieldName: field.fieldName,
                        offset: 0,
                        typeMangledName: field.typeMangledName,
                        layout: field.layout,
                        resolution: .unknown(reason: .foreignTypeFieldOffsetsUnavailable)
                    )
                }
                return AggregateFieldLayout(
                    fields: degradedFields,
                    size: builtinLayout.size,
                    stride: builtinLayout.stride,
                    alignment: builtinLayout.alignment,
                    extraInhabitantCount: builtinLayout.extraInhabitantCount
                )
            }
            // Agreement: the records are complete, keep the per-field offsets;
            // the extra-inhabitant count still comes from the builtin record
            // (the authoritative value for a C type).
            return AggregateFieldLayout(
                fields: structural.fields,
                size: structural.size,
                stride: structural.stride,
                alignment: structural.alignment,
                extraInhabitantCount: builtinLayout.extraInhabitantCount
            )
        }
        return structural
    }

    /// Whether a foreign struct's structurally-accumulated field offsets are
    /// proven correct despite a whole-type mismatch with the builtin record:
    /// every field must be resolved, sit exactly at the running sum of the
    /// preceding fields' sizes (no structural padding), and the total sum must
    /// equal the builtin whole-type size (no C-side padding or hidden storage
    /// either). Both layouts are then the same forced tight packing — C never
    /// reorders fields — so the per-field offsets cannot differ. Aggregate
    /// alignment plays no part: `#pragma pack` changes it without moving any
    /// field of such a struct.
    private func fieldOffsetsProvenByTightPacking(structural: AggregateFieldLayout, builtinSize: Int) -> Bool {
        guard !structural.fields.isEmpty else { return false }
        var runningOffset = 0
        for field in structural.fields {
            guard
                case .computed = field.resolution,
                let fieldTypeLayout = field.layout,
                field.offset == runningOffset
            else { return false }
            runningOffset += fieldTypeLayout.size
        }
        return runningOffset == builtinSize
    }

    /// The `__swift5_builtin` whole-type layout of a foreign (C-imported)
    /// struct, keyed by its demangled qualified name in the image that carries
    /// the descriptor, or else in any other image in scope. `nil` when none
    /// embeds a builtin record for it.
    private func foreignBuiltinLayout(of descriptor: StructDescriptor, in image: ImageReference<MachO>) -> StaticTypeLayout? {
        guard
            let node = try? SymbolicDemangler.demangleContext(
                for: TypeContextDescriptorWrapper.struct(descriptor).asContextDescriptorWrapper,
                in: image.machO.context
            ),
            let qualifiedTypeName = LayoutTypeNaming.nominalQualifiedName(of: node)
        else { return nil }
        return image.builtinLayoutIndex.layout(forTypeName: qualifiedTypeName)
            ?? imageUniverse.recordedLayout(ofImportedTypeNamed: qualifiedTypeName)
    }

    // MARK: - Class

    private func fieldLayout(
        ofClass descriptor: ClassDescriptor,
        in image: ImageReference<MachO>,
        environment: GenericArgumentEnvironment
    ) throws -> AggregateFieldLayout {
        // Class-bound parameters lay out as one object reference even without
        // a substitution — applied before the superclass computation so
        // `class Sub<Element: AnyObject>: Base<Element>` resolves its start.
        let environment = environment.augmented(
            withRequirementFacts: ClassBoundGenericParameterAnalysis.layoutFacts(of: descriptor, in: image, imageUniverse: imageUniverse)
        )
        let records = try resolver.fieldRecords(of: .class(descriptor), in: image)
        do {
            let start = try resolver.superclassStartLayout(of: descriptor, in: image, environment: environment)
            // The maximum own-field alignment drives the ObjC ivar-slide
            // rounding (see `classFieldStartOffset`). Unresolvable fields are
            // skipped — their offsets degrade below anyway, so an understated
            // mask only affects an already-degraded region.
            let ownFieldAlignmentMask = records.reduce(into: 0) { mask, record in
                guard
                    let mangledTypeName = try? record.mangledTypeName(in: image.machO.context),
                    let fieldLayout = try? resolver.layout(forMangledTypeName: mangledTypeName, in: image, environment: environment)
                else { return }
                mask = max(mask, fieldLayout.alignmentMask)
            }
            let startOffset = resolver.classFieldStartOffset(
                of: descriptor,
                in: image,
                superclassInstanceSize: start.instanceSize,
                ownFieldAlignmentMask: ownFieldAlignmentMask
            )
            return try accumulateFieldLayout(
                records: records,
                startOffset: startOffset,
                startAlignmentMask: start.alignmentMask,
                in: image,
                environment: environment
            )
        } catch let LayoutResolutionError.unknown(reason) {
            // The superclass instance size is unknown, so no field offset in
            // this class is trustworthy: mark them all unknown. Each field's
            // *own* type layout is still resolved where possible — offsets need
            // the superclass start, per-type size/stride does not.
            let unresolvedFields = try records.map { record in
                let mangledTypeName = try record.mangledTypeName(in: image.machO.context)
                return FieldLayoutEntry(
                    fieldName: (try? record.fieldName(in: image.machO.context)) ?? "",
                    offset: 0,
                    typeMangledName: mangledTypeName.typeString,
                    layout: try? resolver.layout(forMangledTypeName: mangledTypeName, in: image, environment: environment),
                    resolution: .unknown(reason: reason)
                )
            }
            return AggregateFieldLayout(fields: unresolvedFields, size: 0, stride: 1, alignment: 1, extraInhabitantCount: 0)
        }
    }

    // MARK: - Shared accumulation with per-field degradation

    private func accumulateFieldLayout(
        records: [FieldRecord],
        startOffset: Int,
        startAlignmentMask: Int,
        in image: ImageReference<MachO>,
        environment: GenericArgumentEnvironment
    ) throws -> AggregateFieldLayout {
        var offsetAccumulator = startOffset
        var alignmentMask = startAlignmentMask
        var isBitwiseTakable = true
        var extraInhabitantCount = 0
        var entries: [FieldLayoutEntry] = []
        entries.reserveCapacity(records.count)
        var accumulatorIsTrustworthy = true

        for record in records {
            let fieldName = (try? record.fieldName(in: image.machO.context)) ?? ""
            let mangledTypeName = try record.mangledTypeName(in: image.machO.context)
            let typeNameString = mangledTypeName.typeString

            guard accumulatorIsTrustworthy else {
                // The offset is untrustworthy, but the field's *own* type
                // layout usually is not — resolve it so renderers can still
                // report the type's size/stride behind an unresolved field.
                entries.append(FieldLayoutEntry(
                    fieldName: fieldName,
                    offset: offsetAccumulator,
                    typeMangledName: typeNameString,
                    layout: try? resolver.layout(forMangledTypeName: mangledTypeName, in: image, environment: environment),
                    resolution: .unknown(reason: .precedingFieldUnresolved)
                ))
                continue
            }

            do {
                let resolvedLayout = try resolver.layout(forMangledTypeName: mangledTypeName, in: image, environment: environment)
                // A `@_rawLayout(like:)` struct's artificial record describes
                // opaque storage: like-type size and alignment, no extra
                // inhabitants (see `StaticTypeLayoutResolver.rawLayoutStorage`).
                let fieldLayout = try StaticTypeLayoutResolver<MachO>.isRawLayoutStorageRecord(record, in: image)
                    ? StaticTypeLayoutResolver<MachO>.rawLayoutStorage(likeTypeLayout: resolvedLayout)
                    : resolvedLayout
                let fieldAlignmentMask = fieldLayout.alignmentMask
                // An offset past `Int.max` is a malformed binary's: the field
                // reads as unknown instead of trapping.
                let alignedOffset: Int
                let nextOffset: Int
                do {
                    alignedOffset = try BasicLayout.alignedUp(offsetAccumulator, toAlignmentMask: fieldAlignmentMask)
                    nextOffset = try BasicLayout.adding(alignedOffset, fieldLayout.size)
                } catch {
                    throw LayoutResolutionError(error)
                }
                // A zero-sized field occupies no storage, and the
                // compiler-emitted field-offset vector reports 0 for it (IRGen
                // `ElementLayout::completeEmpty` zeroes the reported
                // `ByteOffset`, tracking the running layout position
                // separately) — mirror that rather than the accumulator
                // position. Runtime-instantiated metadata
                // (`performBasicLayout`) would report the accumulator instead;
                // the difference is inert for a field without storage.
                let reportedOffset = fieldLayout.size == 0 ? 0 : alignedOffset
                entries.append(FieldLayoutEntry(
                    fieldName: fieldName,
                    offset: reportedOffset,
                    typeMangledName: typeNameString,
                    layout: fieldLayout,
                    resolution: .computed
                ))
                offsetAccumulator = nextOffset
                alignmentMask = max(alignmentMask, fieldAlignmentMask)
                isBitwiseTakable = isBitwiseTakable && fieldLayout.isBitwiseTakable
                // Value-aggregate rule: extra inhabitants come from the field
                // with the most (`swift_initStructMetadata`).
                extraInhabitantCount = max(extraInhabitantCount, fieldLayout.extraInhabitantCount)
            } catch let LayoutResolutionError.unknown(reason) {
                accumulatorIsTrustworthy = false
                entries.append(FieldLayoutEntry(
                    fieldName: fieldName,
                    offset: offsetAccumulator,
                    typeMangledName: typeNameString,
                    layout: nil,
                    resolution: .unknown(reason: reason)
                ))
            }
        }

        let size = offsetAccumulator
        // Every field's offset fit an `Int`; only the trailing padding of one
        // ending within an alignment of `Int.max` may not.
        let stride = max(1, (try? BasicLayout.alignedUp(size, toAlignmentMask: alignmentMask)) ?? size)
        return AggregateFieldLayout(
            fields: entries,
            size: size,
            stride: stride,
            alignment: alignmentMask + 1,
            extraInhabitantCount: extraInhabitantCount
        )
    }
}
