import MachOSwiftSection
@_spi(Internals) import SwiftInspection
import Demangling

/// Enum layout for the resolver: no-payload (tag-only), single-payload
/// (including `Optional`), and multi-payload enums, with the size formulas
/// ported from the Swift runtime's `EnumImpl`. Multi-payload enums are computed
/// structurally by reusing `SwiftInspection.EnumLayoutCalculator` (the
/// reference port of `GenEnum.cpp` / `TypeLowering.cpp`) — the fallback when no
/// `__swift5_builtin` whole-type descriptor is available.
extension StaticTypeLayoutResolver {
    func enumLayout(forNode node: Node, in originImage: ImageReference<MachO>) throws -> StaticTypeLayout {
        guard let qualifiedTypeName = LayoutTypeNaming.nominalQualifiedName(of: node) else {
            throw LayoutResolutionError.unknown(.demangleFailure)
        }
        // `Optional<T>` is a single-payload enum whose descriptor lives in the
        // standard library (not this image); compute it directly from the
        // payload type rather than resolving a descriptor.
        if qualifiedTypeName == "Swift.Optional" {
            return try optionalLayout(forNode: node, in: originImage)
        }
        // A frozen stdlib enum whose layout is argument-independent resolves by
        // its bare name through the frozen table — checked before the generic
        // instantiation cache key (below) can bypass it.
        if let known = KnownLayoutTable.layout(forFullyQualifiedTypeName: qualifiedTypeName) {
            return known
        }
        // For a concrete generic instantiation (`MyEnum<Int>`, or a nested
        // `Parent<Int>.Inner` whose arguments ride the parent chain) capture
        // the per-level arguments; payload field records reference these by
        // `dependentGenericParamType` and are substituted during payload
        // reading.
        let environment = GenericArgumentEnvironment.make(forInstantiatedTypeNode: node)
        // An enum whose layout reflection cannot derive structurally —
        // multi-payload, indirect, `@objc` raw — carries its whole-type layout
        // in the using image's `__swift5_builtin` descriptor. The compiler
        // emits the record exactly when the enum's layout is statically fixed;
        // for a *generic* enum that means argument-independent (the complete
        // value-witness table is baked into the generic metadata pattern and
        // the runtime never recomputes it — `Swift.Dictionary.Iterator._Variant`
        // is the canonical case), so the generic-argument-free key is valid
        // for the unbound form and every instantiation alike, and an
        // argument-dependent generic enum never has a record to hit.
        // Single-/no-payload enums the engine computes itself emit no builtin
        // descriptor and fall through below.
        if node.kind == .enum || node.kind == .boundGenericEnum,
           let builtinLayout = originImage.builtinLayoutIndex.layout(forTypeName: qualifiedTypeName) {
            return builtinLayout
        }
        let compute: () throws -> StaticTypeLayout = {
            guard let resolved = self.imageUniverse.resolveType(byQualifiedTypeName: qualifiedTypeName) else {
                throw LayoutResolutionError.unknown(self.imageUniverse.unresolvedTypeReason(forQualifiedTypeName: qualifiedTypeName))
            }
            guard let enumDescriptor = resolved.descriptor.enum else {
                throw LayoutResolutionError.unknown(.unsupportedTypeKind(nodeKindName: "non-enum:\(qualifiedTypeName)"))
            }
            // A cross-image enum's record lives in its *declaring* image (enum
            // builtin records are emitted per declaring module, unlike the
            // per-referencing-image imported-C records), so consult the
            // defining image's index before computing structurally — this also
            // covers a fixed enum whose spare-bit mask was too large for a
            // `__swift5_mpenum` record (the >16k fallback), where the
            // structural path below would wrongly append a tag byte.
            if let definingBuiltinLayout = resolved.image.builtinLayoutIndex.layout(forTypeName: qualifiedTypeName) {
                return definingBuiltinLayout
            }
            if enumDescriptor.hasForeignMetadataInitialization,
               let importedTypeLayout = self.imageUniverse.recordedLayout(ofImportedTypeNamed: qualifiedTypeName) {
                return importedTypeLayout
            }
            return try self.computeEnumLayout(enumDescriptor, node: node, in: resolved.image, environment: environment)
        }
        if environment.isEmpty {
            return try memoizedNominalLayout(forQualifiedTypeName: qualifiedTypeName, compute: compute)
        }
        return try memoizedInstantiationLayout(
            forInstantiationKey: Self.instantiationKey(of: node, qualifiedTypeName: qualifiedTypeName),
            compute: compute
        )
    }

    private func computeEnumLayout(
        _ descriptor: EnumDescriptor,
        node: Node,
        in image: ImageReference<MachO>,
        environment: GenericArgumentEnvironment = .empty
    ) throws -> StaticTypeLayout {
        // Class-bound parameters lay out as one object reference even without
        // a substitution.
        let environment = environment.augmented(
            withRequirementFacts: ClassBoundGenericParameterAnalysis.layoutFacts(of: descriptor, in: image, imageUniverse: imageUniverse)
        )
        let payloadCaseCount = descriptor.numberOfPayloadCases
        let emptyCaseCount = descriptor.numberOfEmptyCases
        if payloadCaseCount == 0 {
            // An `@objc` enum has no records either, but a layout record, and is
            // as large as its raw value: with neither, this may be one.
            if emptyCaseCount > 0 { try requireFieldRecords(of: .enum(descriptor), in: image) }
            return Self.noPayloadEnumLayout(emptyCaseCount: emptyCaseCount)
        }
        if payloadCaseCount == 1 {
            let payload = try singlePayloadType(descriptor: descriptor, node: node, in: image, environment: environment)
            return Self.singlePayloadEnumLayout(payload: payload, emptyCaseCount: emptyCaseCount)
        }
        return try multiPayloadEnumLayout(descriptor, node: node, in: image, environment: environment)
    }

    /// Computes a multi-payload enum's whole-type layout structurally — the
    /// fallback reached when `enumLayout` found no `__swift5_builtin` whole-type
    /// descriptor (the primary, compiler-exact source). Reuses
    /// `EnumLayoutCalculator` (the `GenEnum.cpp` / `TypeLowering.cpp` port): the
    /// payload area is the largest payload case, tags are encoded in the common
    /// spare bits (from the enum's `MultiPayloadEnumDescriptor`) or, failing
    /// that, in appended extra tag bytes.
    ///
    /// Whole-type `size`/`stride`/`alignment` are derived here; the extra
    /// inhabitants come exact from `LayoutResult` (unused tag values, per
    /// strategy — see `LayoutResult.extraInhabitantCount`), so an
    /// `Optional<MPE>` wrapper spends an inhabitant instead of appending a tag
    /// byte even on this fallback path. Note the official offline
    /// implementation (RemoteInspection `TypeLowering.cpp`) never derives
    /// spare-bits XI structurally — without the builtin descriptor it falls
    /// back to the tagged formula outright. A payload type that cannot be
    /// resolved (a generic parameter) propagates as `.unknown`, degrading the
    /// field.
    func multiPayloadEnumLayout(
        _ descriptor: EnumDescriptor,
        node: Node,
        in image: ImageReference<MachO>,
        environment: GenericArgumentEnvironment = .empty
    ) throws -> StaticTypeLayout {
        let payloadCaseCount = descriptor.numberOfPayloadCases
        let emptyCaseCount = descriptor.numberOfEmptyCases
        // The size comes from a projection of every case.
        guard EnumLayoutCalculator.canProjectCases(numPayloadCases: payloadCaseCount, numEmptyCases: emptyCaseCount) else {
            throw LayoutResolutionError.unknown(.unsupportedTypeKind(nodeKindName: "enum declaring \(payloadCaseCount) payload and \(emptyCaseCount) empty cases"))
        }
        let payloadArea = try multiPayloadArea(of: descriptor, in: image, environment: environment)
        let payloadSize = payloadArea.size
        let payloadAlignmentMask = payloadArea.alignmentMask
        let isBitwiseTakable = payloadArea.isBitwiseTakable
        let isBitwiseBorrowable = payloadArea.isBitwiseBorrowable
        let isAddressableForDependencies = payloadArea.isAddressableForDependencies

        let qualifiedTypeName = LayoutTypeNaming.nominalQualifiedName(of: node)
        let result: EnumLayoutCalculator.LayoutResult
        if
            // Spare bits apply exactly when the compiler recorded a spare-bit
            // mask: a `__swift5_mpenum` record exists only for a
            // statically-fixed multi-payload enum — for a *generic* one that
            // means argument-independent layout, baked into the metadata
            // pattern with the spare-bits strategy for the unbound form and
            // every instantiation alike. An argument-dependent generic enum
            // gets no record and takes the runtime's tagged
            // `swift_initEnumMetadataMultiPayload` formula below; a fixed enum
            // whose payloads share no spare bits (`usesPayloadSpareBits`
            // false — e.g. class-bound-archetype payloads, which may hold ObjC
            // tagged pointers) lands on the same appended-tag-byte numbers
            // through either branch.
            let qualifiedTypeName,
            let multiPayloadDescriptor = multiPayloadEnumDescriptor(forQualifiedTypeName: qualifiedTypeName, in: image),
            multiPayloadDescriptor.usesPayloadSpareBits
        {
            // Spare-bits strategy: the descriptor carries the common spare-bit
            // mask the compiler computed across all payloads.
            let spareBytes = try multiPayloadDescriptor.payloadSpareBits(in: image.machO.context)
            let spareBytesOffset = Int(try multiPayloadDescriptor.payloadSpareBitMaskByteOffset(in: image.machO.context))
            result = EnumLayoutCalculator.calculateMultiPayload(
                payloadSize: payloadSize,
                spareBytes: spareBytes,
                spareBytesOffset: spareBytesOffset,
                numPayloadCases: payloadCaseCount,
                numEmptyCases: emptyCaseCount
            )
        } else {
            // No common spare bits (or no descriptor): tags occupy appended
            // extra tag bytes.
            result = EnumLayoutCalculator.calculateTaggedMultiPayload(
                payloadSize: payloadSize,
                numPayloadCases: payloadCaseCount,
                numEmptyCases: emptyCaseCount
            )
        }

        // `LayoutResult` exposes no size/stride: derive them. Extra tag bytes (if
        // any) are the tag region that begins at/after the payload area; tags
        // encoded purely in spare bits leave a region *within* the payload.
        var extraTagByteCount = 0
        if let tagRegion = result.tagRegion, tagRegion.range.lowerBound >= payloadSize {
            extraTagByteCount = tagRegion.range.upperBound - payloadSize
        }
        let size = payloadSize + extraTagByteCount
        let stride = max(1, (size + payloadAlignmentMask) & ~payloadAlignmentMask)
        return StaticTypeLayout(
            size: size,
            stride: stride,
            alignmentMask: payloadAlignmentMask,
            extraInhabitantCount: result.extraInhabitantCount,
            isBitwiseTakable: isBitwiseTakable,
            isBitwiseBorrowable: isBitwiseBorrowable,
            isAddressableForDependencies: isAddressableForDependencies
        )
    }

    /// The payload area of a multi-payload enum: the largest payload case's
    /// size; alignment and bitwise-takability are the maxima/conjunction over
    /// all payload cases. An indirect case boxes its payload behind a single
    /// heap pointer. Payload types are read through the generic environment so
    /// a concrete `MyEnum<Int>` substitutes its payload parameters.
    func multiPayloadArea(
        of descriptor: EnumDescriptor,
        in image: ImageReference<MachO>,
        environment: GenericArgumentEnvironment
    ) throws -> (size: Int, alignmentMask: Int, isBitwiseTakable: Bool, isBitwiseBorrowable: Bool, isAddressableForDependencies: Bool) {
        var payloadSize = 0
        var payloadAlignmentMask = 0
        var isBitwiseTakable = true
        var isBitwiseBorrowable = true
        var isAddressableForDependencies = false
        let mayLackPayloadTypes = image.machO.mayLackFieldTypes
        for (recordIndex, record) in try fieldRecords(of: .enum(descriptor), in: image).enumerated() {
            let isIndirect = record.layout.flags.contains(.isIndirectCase)
            let mangledTypeName = try record.mangledTypeName(in: image.machO.context)
            guard isIndirect || !mangledTypeName.isEmpty else {
                // The payload cases come first. A file from before Swift 5.0
                // may name them and not say what they hold, which leaves the
                // size of the area open.
                guard !mayLackPayloadTypes || recordIndex >= descriptor.numberOfPayloadCases else {
                    throw LayoutResolutionError.unknown(.unsupportedTypeKind(nodeKindName: "multiPayloadNoType"))
                }
                continue // empty case
            }
            let payloadLayout = isIndirect
                ? StaticTypeLayout.pointerSized
                : try layout(forMangledTypeName: mangledTypeName, in: image, environment: environment)
            payloadSize = max(payloadSize, payloadLayout.size)
            payloadAlignmentMask = max(payloadAlignmentMask, payloadLayout.alignmentMask)
            isBitwiseTakable = isBitwiseTakable && payloadLayout.isBitwiseTakable
            // `swift_initEnumMetadataMultiPayload`: borrowability is the AND of
            // the payloads, addressable-for-dependencies the OR (Swift 6.4).
            isBitwiseBorrowable = isBitwiseBorrowable && payloadLayout.isBitwiseBorrowable
            isAddressableForDependencies = isAddressableForDependencies || payloadLayout.isAddressableForDependencies
        }
        return (payloadSize, payloadAlignmentMask, isBitwiseTakable, isBitwiseBorrowable, isAddressableForDependencies)
    }

    /// Finds the `MultiPayloadEnumDescriptor` (`__swift5_mpenum`) for an enum by
    /// matching its mangled type name to `qualifiedTypeName`. Scanned on demand
    /// because this is a rare fallback path; an absent section yields `nil`.
    private func multiPayloadEnumDescriptor(
        forQualifiedTypeName qualifiedTypeName: String,
        in image: ImageReference<MachO>
    ) -> MultiPayloadEnumDescriptor? {
        guard let descriptors = try? image.machO.swift.multiPayloadEnumDescriptors else { return nil }
        for descriptor in descriptors {
            guard
                let mangledTypeName = try? descriptor.mangledTypeName(in: image.machO.context),
                let node = try? SymbolicDemangler.demangleType(for: mangledTypeName, in: image.machO.context),
                LayoutTypeNaming.nominalQualifiedName(of: node) == qualifiedTypeName
            else { continue }
            return descriptor
        }
        return nil
    }

    /// `Optional<T>`: a single-payload enum with exactly one empty case
    /// (`.none`), its payload being the bound generic argument. The payload's
    /// metatype-thinness is decided by its own syntactic instance kind (a
    /// concrete `Int.Type` payload is thin ⇒ `Optional<Int.Type>` is 1 byte; a
    /// `T.Type` payload is thick ⇒ 8 bytes), so no special context is needed
    /// here.
    private func optionalLayout(forNode node: Node, in image: ImageReference<MachO>) throws -> StaticTypeLayout {
        guard
            let typeList = node.first(of: .typeList),
            let payloadType = typeList.first(of: .type)
        else {
            throw LayoutResolutionError.unknown(.genericParameterUnsubstituted)
        }
        let payload = try layout(forTypeNode: payloadType, in: image)
        return Self.singlePayloadEnumLayout(payload: payload, emptyCaseCount: 1)
    }

    /// Resolves the payload type of a single-payload enum from its field
    /// record, substituting the enum's generic arguments via `environment`.
    /// So `enum Box<A> { case some(A) }` instantiated `Box<Int>` reads the
    /// record's `A` and substitutes `Int`; `enum E<First, Second> { case a(Second) }`
    /// correctly picks `Second` — unlike the previous shortcut, which blindly
    /// took the *first* bound-generic argument regardless of which parameter the
    /// payload used.
    private func singlePayloadType(
        descriptor: EnumDescriptor,
        node: Node,
        in image: ImageReference<MachO>,
        environment: GenericArgumentEnvironment = .empty
    ) throws -> StaticTypeLayout {
        switch try singlePayload(of: descriptor, in: image, environment: environment) {
        case .indirect: .pointerSized
        case .type(let payloadTypeNode): try layout(forTypeNode: payloadTypeNode, in: image)
        }
    }

    /// What the one payload case of an enum stores.
    enum SinglePayload {
        /// A pointer to the box an `indirect` case keeps its payload in.
        case indirect
        /// The payload's type, the enum's generic arguments substituted.
        case type(Node)
    }

    func singlePayload(
        of descriptor: EnumDescriptor,
        in image: ImageReference<MachO>,
        environment: GenericArgumentEnvironment
    ) throws -> SinglePayload {
        let context = image.machO.context
        for record in try fieldRecords(of: .enum(descriptor), in: image) {
            if record.layout.flags.contains(.isIndirectCase) { return .indirect }
            let mangledTypeName = try record.mangledTypeName(in: context)
            guard !mangledTypeName.isEmpty else { continue }
            let payloadTypeNode = try recordedTypeNode(forMangledTypeName: mangledTypeName, in: image)
            return .type(environment.substitutingForLayout(in: payloadTypeNode))
        }
        throw LayoutResolutionError.unknown(.unsupportedTypeKind(nodeKindName: "singlePayloadNoType"))
    }

    // MARK: - Case-projection layout (for renderers)

    /// The per-case projection layout (`EnumLayoutCalculator.LayoutResult`:
    /// payload/tag regions and per-case tag values) of an enum descriptor,
    /// computed statically — the renderer-facing counterpart of the whole-type
    /// `computeEnumLayout`. Returns `nil` for a no-payload enum (nothing to
    /// project) and throws when a payload type cannot be resolved, or its records
    /// leave its layout open (`StoredFieldRecords.swift`).
    ///
    /// Works for generic enums too: class-bound parameters resolve through the
    /// requirement-signature analysis, and the strategy follows the compiler's
    /// own record — a statically-fixed (argument-independent) generic
    /// multi-payload enum projects the spare-bits strategy its
    /// `__swift5_mpenum` mask describes, identical for the unbound form and
    /// every instantiation, while an argument-dependent one (no record)
    /// projects the runtime's tagged strategy. Either way an unspecialized
    /// projection matches every instantiation.
    ///
    /// `environment` binds an instantiation's arguments — an offline
    /// specialization's (evolution proposal `offline-generic-specialization`)
    /// — so an enum whose payload depends on them projects too.
    func enumCaseLayoutResult(
        of descriptor: EnumDescriptor,
        in image: ImageReference<MachO>,
        environment: GenericArgumentEnvironment = .empty
    ) throws -> EnumLayoutCalculator.LayoutResult? {
        let environment = environment.augmented(
            withRequirementFacts: ClassBoundGenericParameterAnalysis.layoutFacts(of: descriptor, in: image, imageUniverse: imageUniverse)
        )
        let payloadCaseCount = descriptor.numberOfPayloadCases
        let emptyCaseCount = descriptor.numberOfEmptyCases
        guard payloadCaseCount > 0, EnumLayoutCalculator.canProjectCases(numPayloadCases: payloadCaseCount, numEmptyCases: emptyCaseCount) else { return nil }

        let node = try SymbolicDemangler.demangleContext(for: .type(.enum(descriptor)), in: image.machO.context)
        let pointerFields = try opaquePointerFields(
            storedByFieldsOf: .enum(descriptor),
            qualifiedTypeName: LayoutTypeNaming.nominalQualifiedName(of: node) ?? "",
            hasRecordOfItsOwn: false,
            environment: environment,
            in: image
        )
        // Several payloads matter by their sizes alone, one by the extra
        // inhabitants it lends too.
        return try answer(
            readingOpaquePointerFields: pointerFields,
            isSettled: { (ownAnswer: ProjectionAnswer, otherAnswer: ProjectionAnswer) in
                ownAnswer.hasSameCases(as: otherAnswer) && ownAnswer.payloadRun == otherAnswer.payloadRun
            },
            isSame: { (ownAnswer: ProjectionAnswer, otherAnswer: ProjectionAnswer) in ownAnswer.hasSameCases(as: otherAnswer) }
        ) { resolver in
            ProjectionAnswer(
                projection: try resolver.projectedCases(of: descriptor, node: node, in: image, environment: environment),
                payloadSize: try resolver.multiPayloadArea(of: descriptor, in: image, environment: environment).size,
                payloadRun: payloadCaseCount == 1 ? (try? resolver.payloadRun(of: descriptor, in: image, environment: environment)) : nil
            )
        }.projection
    }

    private func projectedCases(
        of descriptor: EnumDescriptor,
        node: Node,
        in image: ImageReference<MachO>,
        environment: GenericArgumentEnvironment
    ) throws -> EnumLayoutCalculator.LayoutResult {
        let payloadCaseCount = descriptor.numberOfPayloadCases
        let emptyCaseCount = descriptor.numberOfEmptyCases
        let layoutResult: EnumLayoutCalculator.LayoutResult
        if payloadCaseCount == 1 {
            let payload = try singlePayloadType(descriptor: descriptor, node: node, in: image, environment: environment)
            layoutResult = EnumLayoutCalculator.calculateSinglePayload(
                payloadSize: payload.size,
                numEmptyCases: emptyCaseCount,
                numExtraInhabitants: payload.extraInhabitantCount
            ).applyingExactCasePatterns(emptyCasePatterns(of: descriptor, payloadSize: payload.size, in: image, environment: environment))
        } else {
            let payloadArea = try multiPayloadArea(of: descriptor, in: image, environment: environment)
            if
                // Same discriminator as `multiPayloadEnumLayout`: the
                // `__swift5_mpenum` mask exists exactly for statically-fixed
                // enums (argument-independent when generic), so record
                // presence — not genericity — picks the strategy.
                let qualifiedTypeName = LayoutTypeNaming.nominalQualifiedName(of: node),
                let multiPayloadDescriptor = multiPayloadEnumDescriptor(forQualifiedTypeName: qualifiedTypeName, in: image),
                multiPayloadDescriptor.usesPayloadSpareBits
            {
                let spareBytes = try multiPayloadDescriptor.payloadSpareBits(in: image.machO.context)
                let spareBytesOffset = Int(try multiPayloadDescriptor.payloadSpareBitMaskByteOffset(in: image.machO.context))
                layoutResult = EnumLayoutCalculator.calculateMultiPayload(
                    payloadSize: payloadArea.size,
                    spareBytes: spareBytes,
                    spareBytesOffset: spareBytesOffset,
                    numPayloadCases: payloadCaseCount,
                    numEmptyCases: emptyCaseCount
                )
            } else {
                layoutResult = EnumLayoutCalculator.calculateTaggedMultiPayload(
                    payloadSize: payloadArea.size,
                    numPayloadCases: payloadCaseCount,
                    numEmptyCases: emptyCaseCount
                )
            }
        }
        // Attach the source-level case names (field records store payload
        // cases first, then empty cases — the projections' tag order).
        if let records = try? fieldRecords(of: .enum(descriptor), in: image),
           let declaredCaseNames = try? records.map({ try $0.fieldName(in: image.machO.context) }) {
            return layoutResult.attachingDeclaredCaseNames(declaredCaseNames)
        }
        return layoutResult
    }

    /// The bytes of the empty cases written as extra inhabitants of the payload,
    /// by case index; none when those are not known. The tag bytes the overflow
    /// of a longer list of empty cases appends are zero for them
    /// (`storeEnumTagSinglePayloadImpl`).
    private func emptyCasePatterns(
        of descriptor: EnumDescriptor,
        payloadSize: Int,
        in image: ImageReference<MachO>,
        environment: GenericArgumentEnvironment
    ) -> [Int: [Int: UInt8]] {
        guard let run = try? payloadRun(of: descriptor, in: image, environment: environment) else { return [:] }
        let overflowCaseCount = descriptor.numberOfEmptyCases - run.count
        let tagByteCount = overflowCaseCount > 0
            ? Self.enumTagCounts(payloadSize: payloadSize, emptyCaseCount: overflowCaseCount, payloadCaseCount: 1).numTagBytes
            : 0
        var patternsByCaseIndex: [Int: [Int: UInt8]] = [:]
        for index in 0 ..< min(run.count, descriptor.numberOfEmptyCases) {
            guard let pattern = try? run.pattern(at: index) else { continue }
            var fixedBytes = Dictionary(uniqueKeysWithValues: pattern.bytes.map { ($0.offset, $0.value) })
            for tagByteIndex in 0 ..< tagByteCount {
                fixedBytes[payloadSize + tagByteIndex] = 0
            }
            // The payload case comes first.
            patternsByCaseIndex[index + 1] = fixedBytes
        }
        return patternsByCaseIndex
    }

    // MARK: - Layout formulas (ported from the Swift runtime EnumImpl)

    /// A single-payload enum reuses the payload's extra inhabitants to encode
    /// empty cases; only the overflow needs extra tag bytes appended after the
    /// payload.
    static func singlePayloadEnumLayout(payload: StaticTypeLayout, emptyCaseCount: Int) -> StaticTypeLayout {
        let payloadExtraInhabitants = payload.extraInhabitantCount
        let size: Int
        let usedExtraInhabitants: Int
        if emptyCaseCount <= payloadExtraInhabitants {
            size = payload.size
            usedExtraInhabitants = emptyCaseCount
        } else {
            let spilledCaseCount = emptyCaseCount - payloadExtraInhabitants
            let tagCounts = enumTagCounts(payloadSize: payload.size, emptyCaseCount: spilledCaseCount, payloadCaseCount: 1)
            size = payload.size + tagCounts.numTagBytes
            usedExtraInhabitants = payloadExtraInhabitants
        }
        let alignmentMask = payload.alignmentMask
        let stride = max(1, (size + alignmentMask) & ~alignmentMask)
        let remainingExtraInhabitants = max(0, payloadExtraInhabitants - usedExtraInhabitants)
        return StaticTypeLayout(
            size: size,
            stride: stride,
            alignmentMask: alignmentMask,
            extraInhabitantCount: remainingExtraInhabitants,
            isBitwiseTakable: payload.isBitwiseTakable,
            isBitwiseBorrowable: payload.isBitwiseBorrowable,
            isAddressableForDependencies: payload.isAddressableForDependencies
        )
    }

    /// A no-payload enum is a plain tag occupying the fewest bytes that can
    /// represent every case.
    static func noPayloadEnumLayout(emptyCaseCount: Int) -> StaticTypeLayout {
        let size: Int
        if emptyCaseCount <= 1 {
            size = 0
        } else if emptyCaseCount <= 0x100 {
            size = 1
        } else if emptyCaseCount <= 0x1_0000 {
            size = 2
        } else {
            size = 4
        }
        let alignmentMask = max(0, size - 1)
        let stride = max(1, size)
        let extraInhabitantCount: Int
        if emptyCaseCount == 0 {
            // An uninhabited enum (zero cases — `Never`, or a caseless
            // namespace enum) is a `SingletonEnumImplStrategy` with no
            // singleton: `getFixedExtraInhabitantCount` returns 0 (GenEnum.cpp;
            // the runtime value-witness table agrees), not the `2^0 − 0 = 1`
            // the tag formula below would produce.
            extraInhabitantCount = 0
        } else {
            let totalRepresentableValues: Int
            if size == 0 {
                totalRepresentableValues = 1
            } else {
                totalRepresentableValues = 1 << (size * 8)
            }
            // NoPayloadEnumImplStrategy::getFixedExtraInhabitantCount saturates
            // at ValueWitnessFlags::MaxNumExtraInhabitants — relevant for the
            // 4-byte tag (> 65536 cases), where the raw count exceeds the cap.
            extraInhabitantCount = min(
                max(0, totalRepresentableValues - emptyCaseCount),
                EnumLayoutCalculator.maximumExtraInhabitantCount
            )
        }
        return StaticTypeLayout(
            size: size,
            stride: stride,
            alignmentMask: alignmentMask,
            extraInhabitantCount: extraInhabitantCount,
            isBitwiseTakable: true
        )
    }

    /// Ported from the runtime's `getEnumTagCounts`: how many tag bytes are
    /// needed to distinguish `payloadCaseCount + (spilled) empty cases` given a
    /// payload of `payloadSize` bytes.
    static func enumTagCounts(
        payloadSize: Int,
        emptyCaseCount: Int,
        payloadCaseCount: Int
    ) -> (numTagBytes: Int, numTags: Int) {
        var numTags = payloadCaseCount
        if emptyCaseCount > 0 {
            if payloadSize >= 4 {
                numTags += 1
            } else {
                let bitCount = payloadSize * 8
                let casesPerTagBitValue = 1 << bitCount
                numTags += (emptyCaseCount + (casesPerTagBitValue - 1)) >> bitCount
            }
        }
        let numTagBytes: Int
        if numTags <= 1 {
            numTagBytes = 0
        } else if numTags < 256 {
            numTagBytes = 1
        } else if numTags < 65536 {
            numTagBytes = 2
        } else {
            numTagBytes = 4
        }
        return (numTagBytes, numTags)
    }
}

private struct ProjectionAnswer {
    let projection: EnumLayoutCalculator.LayoutResult
    /// Where a tag byte goes, and what the explanation of a case spells out.
    let payloadSize: Int
    let payloadRun: ExtraInhabitantRun?

    /// Whether both write every case as the same bytes of a value of the same size.
    func hasSameCases(as other: ProjectionAnswer) -> Bool {
        payloadSize == other.payloadSize
            && projection.cases.count == other.projection.cases.count
            && zip(projection.cases, other.projection.cases).allSatisfy { ownCase, otherCase in
                ownCase.memoryChanges == otherCase.memoryChanges
                    && ownCase.fixedBitMasks == otherCase.fixedBitMasks
                    && ownCase.patternResolution == otherCase.patternResolution
            }
    }
}
