import Foundation
import FoundationToolbox
import Semantic
@_spi(Internals) import Demangling
import MachOKit
import MachOSwiftSection
import SwiftLayout
import SwiftSectionUtilities
@_spi(Internals) import SwiftInspection

/// `MachOImage` renders field comments from **in-process runtime metadata**.
extension MachOImage: FieldLayoutRenderable {
    public static func makeStaticFieldLayoutProvider(machO: MachOImage, resolution: StaticLayoutDependencyResolution) -> (any StaticFieldLayoutProvider)? {
        // The in-process path renders from runtime metadata, not SwiftLayout.
        nil
    }

    public static func precomputedStaticAggregateFieldLayout(for type: TypeContextWrapper, genericArgumentBinding: GenericArgumentBinding?, machO: MachOImage, configuration: DeclarationRenderConfiguration) -> AggregateFieldLayout? {
        // The runtime path reads offsets from materialized metadata, not from a
        // statically-precomputed aggregate.
        nil
    }

    public static func renderFieldOffsets(_ state: FieldLayoutRenderState, machO: MachOImage) -> [Int]? {
        RuntimeFieldLayoutBackend(state, machO: machO).fieldOffsets
    }

    public static func renderStoredFieldComments(_ state: FieldLayoutRenderState, machO: MachOImage, forFieldAtIndex index: Int, mangledTypeName: MangledName, fieldOffsets: [Int]?) async throws -> SemanticString {
        try await RuntimeFieldLayoutBackend(state, machO: machO).storedFieldComments(forFieldAtIndex: index, mangledTypeName: mangledTypeName, fieldOffsets: fieldOffsets)
    }

    public static func renderEnumLayout(_ state: FieldLayoutRenderState, machO: MachOImage) async -> EnumLayoutCalculator.LayoutResult? {
        await RuntimeFieldLayoutBackend(state, machO: machO).enumLayout
    }

    public static func renderEnumPrefixComments(_ state: FieldLayoutRenderState, machO: MachOImage, enumLayout: EnumLayoutCalculator.LayoutResult?) async -> SemanticString {
        await RuntimeFieldLayoutBackend(state, machO: machO).enumPrefixComments(enumLayout: enumLayout)
    }

    public static func renderEnumCaseComments(_ state: FieldLayoutRenderState, machO: MachOImage, forCaseAtIndex index: Int, mangledTypeName: MangledName, enumLayout: EnumLayoutCalculator.LayoutResult?) async throws -> SemanticString {
        try await RuntimeFieldLayoutBackend(state, machO: machO).enumCaseComments(forCaseAtIndex: index, mangledTypeName: mangledTypeName, enumLayout: enumLayout)
    }
}

/// The **runtime** (in-process) backend, used when the Mach-O reader is a
/// `MachOImage`. It materializes metadata in-process — `StructMetadata.createInProcess`,
/// value-witness tables, and `RuntimeFunctions.getTypeByMangledNameInContext` —
/// so it works only for an image loaded into the running process (e.g.
/// RuntimeViewer). Behaviour is the pre-split implementation, verbatim; the
/// convenience forwarders below let the method bodies reference `machO` /
/// `metadata` / `type` / `configuration` / `isGeneric` / `enumValue` unchanged.
///
/// The `@Loggable` subsystem/category strings deliberately keep their
/// pre-split `TypedDumper` values so existing log filters keep matching the
/// depth-limit diagnostic after the engine's move out of `SwiftDump`.
@Loggable(.package, subsystem: "com.machoswiftsection.swift-dump", category: "TypedDumper.nestedFieldOffsetExpansion")
struct RuntimeFieldLayoutBackend {
    let state: FieldLayoutRenderState
    let machO: MachOImage

    init(_ state: FieldLayoutRenderState, machO: MachOImage) {
        self.state = state
        self.machO = machO
    }

    private var type: TypeContextWrapper { state.type }
    private var metadata: MetadataWrapper? { state.metadata }
    private var configuration: DeclarationRenderConfiguration { state.configuration }
    private var isGeneric: Bool { state.isGeneric }
    private var enumValue: Enum? { state.enumValue }

    /// `MachOContext` for non-generic types, `InProcessContext.shared` for
    /// specialized generic metadata — mirrors `TypeContextWrapper.dumper`'s
    /// reading-context selection so `fieldOffsets(for:in:)` reads from the
    /// right backing store.
    private var readingContext: any ReadingContext {
        isGeneric ? InProcessContext.shared : MachOContext(machO)
    }

    // MARK: - Field offsets (struct / class)

    /// The resolved field-offset vector for a struct or class, or `nil` when
    /// offsets are disabled, no metadata is available, or the type is not a
    /// stored-field aggregate.
    var fieldOffsets: [Int]? {
        guard configuration.producesContent(for: .printFieldOffset), let metadata else { return nil }
        switch type {
        case .struct(let structType):
            guard let structMetadata = metadata.struct else { return nil }
            return try? structMetadata.fieldOffsets(for: structType.descriptor, in: readingContext).map { $0.cast() }
        case .class(let classType):
            guard let classMetadata = metadata.class else { return nil }
            return try? classMetadata.fieldOffsets(for: classType.descriptor, in: readingContext).map { $0.cast() }
        case .enum:
            return nil
        }
    }

    @SemanticStringBuilder
    func storedFieldComments(
        forFieldAtIndex index: Int,
        mangledTypeName: MangledName,
        fieldOffsets: [Int]?
    ) async throws -> SemanticString {
        let startOffset = fieldOffsets?[safe: index]
        let nextFieldOffset = fieldOffsets?[safe: index + 1]
        let expandsFieldOffsets = configuration.producesContent(for: .printFieldOffset) && configuration.producesContent(for: .printExpandedFieldOffsets)
        // Three consumers below may need the field's metatype — the last
        // field's end offset, the expansion and the type layout. Resolved once,
        // and only when one of them is going to run.
        let needsFieldMetatype = (startOffset != nil && (nextFieldOffset == nil || expandsFieldOffsets)) || configuration.producesContent(for: .printTypeLayout)
        let fieldMetatype = needsFieldMetatype ? resolveFieldMetatype(for: mangledTypeName, in: machO) : nil

        if let startOffset {
            let endOffset: Int?
            if let nextFieldOffset {
                endOffset = nextFieldOffset
            } else if let fieldMetatype,
                      let typeLayout = try? StructMetadata.createInProcess(fieldMetatype).asMetadataWrapper(in: .inProcess).valueWitnessTable(in: .inProcess).typeLayout {
                endOffset = startOffset + Int(typeLayout.size)
            } else {
                endOffset = nil
            }
            await configuration.optionalContent(.printFieldOffset) {
                // The tree belongs to the field offset's region, so a host
                // folds it under that line.
                await configuration.commentRegion(.fieldOffset) {
                    configuration.fieldOffsetComment(startOffset: startOffset, endOffset: endOffset)
                    // Expanded offsets hang off the field offset: printed only
                    // when both are on. A field whose specialized resolution
                    // failed may still resolve by its bare name, so the expansion
                    // keeps that second try — for a name that needs no generic
                    // arguments.
                    await configuration.optionalContent(.printExpandedFieldOffsets) {
                        await expandedFieldOffsets(
                            of: fieldMetatype ?? metatypeIndependentOfGenericArguments(for: mangledTypeName),
                            baseOffset: startOffset,
                            baseIndentation: configuration.indentation,
                            ancestors: []
                        )
                    }
                }
            }
        }

        if configuration.producesContent(for: .printTypeLayout),
           let fieldMetatype,
           let resolvedMetadata = try? StructMetadata.createInProcess(fieldMetatype) {
            let referenceStorage = referenceStorage(ofFieldNamed: mangledTypeName, storing: fieldMetatype)
            try await configuration.optionalContent(.printTypeLayout) {
                try await resolvedMetadata.asMetadataWrapper(in: .inProcess).dumpTypeLayout(using: configuration, storedAs: referenceStorage)
            }
        }
    }

    /// How a `weak` or `unowned` field stores its reference, or `nil` for a
    /// field that stores its type as it is — an `unowned(unsafe)` one too,
    /// whose storage is laid out like a plain reference.
    ///
    /// The runtime resolves such a field's name to the type of the reference
    /// alone: the qualifier comes back beside the metadata from the lookup
    /// inside, and the entry point drops it.
    private func referenceStorage(ofFieldNamed mangledTypeName: MangledName, storing referenceMetatype: Any.Type) -> ReferenceStorage? {
        guard var typeNode = try? SymbolicDemangler.demangleTypeUncached(for: mangledTypeName, in: machO.context) else { return nil }
        while typeNode.kind == .type, let child = typeNode.firstChild { typeNode = child }
        switch typeNode.kind {
        case .weak: return .weak
        case .unowned:
            return .unowned(isBitwiseTakable: !isGenericParameter(referentOf: typeNode) && isReferenceCountedBySwiftAlone(referenceMetatype))
        default: return nil
        }
    }

    /// Whether an `unowned` field's type node says no more of the referent
    /// than a generic parameter does. The compiler chose the storage from the
    /// declaration, and there it could be any object — unless the parameter
    /// is confined to a Swift class's subclasses, which the name does not say.
    private func isGenericParameter(referentOf storageNode: Node) -> Bool {
        var referentNode = storageNode.firstChild
        while let node = referentNode {
            switch node.kind {
            case .type:
                referentNode = node.firstChild
            case .boundGenericEnum:
                // `Optional`, the one enum there can be here.
                referentNode = node.children.at(1)?.firstChild
            case .dependentGenericParamType, .dependentMemberType:
                return true
            default:
                return false
            }
        }
        return false
    }

    /// Whether every object a reference of the type can refer to is counted
    /// by Swift's own runtime, and none by the Objective-C one: a class that
    /// does not descend from an Objective-C class, or an existential confined
    /// to such a class's subclasses. An `Optional` answers for its payload.
    private func isReferenceCountedBySwiftAlone(_ metatype: Any.Type) -> Bool {
        if let optionalMetatype = metatype as? any WrappingMetatype.Type {
            return isReferenceCountedBySwiftAlone(optionalMetatype.wrappedMetatype)
        }
        guard let metadata = try? StructMetadata.createInProcess(metatype).asMetadataWrapper(in: .inProcess) else { return false }
        return isReferenceCountedBySwiftAlone(metadata)
    }

    private func isReferenceCountedBySwiftAlone(_ metadata: MetadataWrapper) -> Bool {
        switch metadata {
        case .class(let classMetadata):
            return ClassFlags(rawValue: classMetadata.layout.flags).contains(.usesSwiftRefcounting)
        case .existential(let existentialMetadata):
            guard let superclassMetadata = try? existentialMetadata.superclassConstraint(in: .inProcess)?.resolve(in: .inProcess).asMetadataWrapper(in: .inProcess) else { return false }
            return isReferenceCountedBySwiftAlone(superclassMetadata)
        default:
            return false
        }
    }

    // MARK: - Enum cases

    @SemanticStringBuilder
    func enumCaseComments(
        forCaseAtIndex index: Int,
        mangledTypeName: MangledName,
        enumLayout: EnumLayoutCalculator.LayoutResult?
    ) async throws -> SemanticString {
        var isTypeLayoutPrinted = false

        if !mangledTypeName.isEmpty,
           configuration.producesContent(for: .printTypeLayout),
           let resolvedMetatype = resolveFieldMetatype(for: mangledTypeName, in: machO),
           let resolvedMetadata = try? StructMetadata.createInProcess(resolvedMetatype) {
            try await configuration.optionalContent(.printTypeLayout) {
                try await resolvedMetadata.asMetadataWrapper(in: .inProcess).dumpTypeLayout(using: configuration)
            }
            isTypeLayoutPrinted = true
        }

        if let caseProjection = enumLayout?.cases[safe: index] {
            configuration.optionalContent(.printEnumLayout) {
                // The line between the two blocks exists only when both do.
                if isTypeLayoutPrinted {
                    configuration.optionalContent(.printTypeLayout) {
                        BreakLine()
                    }
                }
                configuration.commentRegion(.enumLayoutCase) {
                    configuration.indentString
                    configuration.comment(.enumLayoutCaseHeading, as: nil)
                    BreakLine()
                    configuration.enumLayoutCaseComment(caseProjection: caseProjection)
                }
            }
        }
    }

    // MARK: - Field metatype resolution

    /// Resolves a field's mangled type name to a concrete `Any.Type`. Non-generic
    /// types resolve the bare name; generic types substitute against the type's
    /// specialized in-process metadata. Mirrors the constrained
    /// `TypedDumper.resolveFieldMetatype` implementations (which were identical
    /// for value and class metadata).
    func resolveFieldMetatype(for mangledTypeName: MangledName, in machOImage: MachOImage) -> Any.Type? {
        if !isGeneric {
            return try? RuntimeFunctions.getTypeByMangledNameInContext(mangledTypeName, in: machOImage)
        }
        if let structMetadata = metadata?.struct {
            return try? RuntimeFunctions.getTypeByMangledNameInContext(mangledTypeName, specializedFrom: structMetadata, in: machOImage)
        }
        if let enumMetadata = metadata?.enum ?? metadata?.optional {
            return try? RuntimeFunctions.getTypeByMangledNameInContext(mangledTypeName, specializedFrom: enumMetadata, in: machOImage)
        }
        if let classMetadata = metadata?.class {
            return try? RuntimeFunctions.getTypeByMangledNameInContext(mangledTypeName, specializedFrom: classMetadata, in: machOImage)
        }
        return nil
    }

    /// The type a field's bare name resolves to, or `nil` for a name the
    /// runtime cannot resolve without the generic arguments of the type
    /// declaring the field.
    ///
    /// `nil` too for a generic type's name that is a reference to an accessor
    /// thunk: the runtime runs the thunk on the argument vector it is given,
    /// here a null one, and a thunk whose type names a parameter reads it.
    private func metatypeIndependentOfGenericArguments(for mangledTypeName: MangledName) -> Any.Type? {
        guard let node = try? SymbolicDemangler.demangleTypeUncached(for: mangledTypeName, in: machO.context), !needsGenericArguments(node, declaredInGenericType: isGeneric) else { return nil }
        return try? RuntimeFunctions.getTypeByMangledNameInContext(mangledTypeName, in: machO)
    }

    // MARK: - Expanded nested field offsets
    //
    // Lifted from `SwiftDump.TypedDumper`. The only changes:
    // `Metadata.createInProcess` → `StructMetadata.createInProcess` (the
    // static metadata type is incidental — `asMetadataWrapper(in: .inProcess)`
    // re-dispatches on the actual kind), the top hop goes through this type's
    // `resolveFieldMetatype`, and what each level reads about its metatype is
    // memoized (`NestedFieldOffsetLevel`, evolution proposal
    // `nested-field-offset-memoization`). See the original for the extensive
    // rationale on the PAC-fault-avoiding static substitution.

    @SemanticStringBuilder
    func expandedFieldOffsets(of topMetatype: Any.Type?, baseOffset: Int, baseIndentation: Int, ancestors: [Bool]) async -> SemanticString {
        if let topMetatype {
            await walkNestedExpandedFieldOffsets(of: topMetatype, baseOffset: baseOffset, baseIndentation: baseIndentation, ancestors: ancestors, enclosingMetatypes: [])
        }
    }

    /// Walks `metatype`'s nested stored fields.
    ///
    /// `enclosingMetatypes` is the set of types already open on the **current
    /// path** from the outermost field down to here. It is what stops a cyclic
    /// field graph — see `RecursiveIndirectFieldLayout` in the fixture, and
    /// `DVTIconKit`'s icon-spec tree in the wild — from being walked as an
    /// enumeration of every path rather than every node.
    ///
    /// Path-scoped is the operative property: a type reached twice through two
    /// *different* fields must expand both times (`String` nested under two
    /// separate properties is two real subtrees), so this deliberately is not a
    /// global visited set. Only re-entering a type that is still open above us
    /// is a cycle, and only that is cut.
    ///
    /// The depth limit stays as the backstop for the acyclic-but-deep case; it
    /// cannot bound a cycle on its own, because a cycle makes the number of
    /// paths — not the depth — the thing that explodes.
    ///
    /// What one level reads about its metatype comes from
    /// `nestedFieldOffsetLevel(of:)`, built once per metatype; the walk itself
    /// — the rows, their offsets and tree prefixes, the cycle and depth guards
    /// and their log lines — is the same either way. A row's type is spelled
    /// as the configuration asks (`fieldLayoutTypeName(printedName:typeNode:)`),
    /// from the node the level kept.
    @SemanticStringBuilder
    private func walkNestedExpandedFieldOffsets(of metatype: Any.Type, baseOffset: Int, baseIndentation: Int, ancestors: [Bool], depth: Int = 0, enclosingMetatypes: Set<ObjectIdentifier>) async -> SemanticString {
        if enclosingMetatypes.contains(ObjectIdentifier(metatype)) {
            emitNestedFieldOffsetCycleWarning(for: metatype)
        } else if depth >= nestedFieldOffsetExpansionDepthLimit {
            emitNestedFieldOffsetDepthLimitWarning(for: metatype)
        } else {
            let nestedEnclosingMetatypes = enclosingMetatypes.union([ObjectIdentifier(metatype)])
            switch nestedFieldOffsetLevel(of: metatype) {
            // A row's region holds the rows nested under it: the tree is the
            // regions' nesting.
            case .structFields(let fields):
                for field in fields {
                    let absoluteOffset = baseOffset + field.relativeOffset
                    let typeName = await configuration.fieldLayoutTypeName(printedName: field.typeName, typeNode: field.typeNode)
                    await configuration.commentRegion(.fieldLayoutNode) {
                        configuration.expandedFieldOffsetComment(fieldName: field.fieldName, typeName: typeName, offset: absoluteOffset, baseIndentation: baseIndentation, ancestors: ancestors, isLast: field.isLast)
                        if let childMetatype = field.childMetatype {
                            await walkNestedExpandedFieldOffsets(of: childMetatype, baseOffset: absoluteOffset, baseIndentation: baseIndentation, ancestors: ancestors + [field.isLast], depth: depth + 1, enclosingMetatypes: nestedEnclosingMetatypes)
                        }
                    }
                }
            case .enumPayloads(let payloads):
                for payload in payloads {
                    let typeName = await configuration.fieldLayoutTypeName(printedName: payload.typeName, typeNode: payload.typeNode)
                    await configuration.commentRegion(.fieldLayoutNode) {
                        configuration.expandedFieldOffsetComment(fieldName: payload.caseName, typeName: typeName, offset: baseOffset, baseIndentation: baseIndentation, ancestors: ancestors, isLast: payload.isLast)
                        if payload.descends {
                            await walkNestedExpandedFieldOffsets(of: payload.payloadMetatype, baseOffset: baseOffset, baseIndentation: baseIndentation, ancestors: ancestors + [payload.isLast], depth: depth + 1, enclosingMetatypes: nestedEnclosingMetatypes)
                        }
                    }
                }
            case .notExpanded:
                SemanticString()
            }
        }
    }

    /// Plain (non-builder) helper so the result-builder body of
    /// `walkNestedExpandedFieldOffsets` stays valid — the `#log` macro
    /// expands to a `Void`-typed closure invocation, which the builder
    /// accepts via `buildPartialBlock(first: Void)`, but keeping the
    /// diagnostics out of the builder body avoids surprising callers
    /// reading the walker.
    private func emitNestedFieldOffsetDepthLimitWarning(for metatype: Any.Type) {
        #log(.info, "walkNestedExpandedFieldOffsets reached nested field-offset depth limit \(nestedFieldOffsetExpansionDepthLimit, privacy: .public) — truncating expansion of \(metatype, privacy: .public)")
    }

    /// Companion to `emitNestedFieldOffsetDepthLimitWarning` for the cycle
    /// guard. Kept out of the result-builder body for the same reason: `#log`
    /// expands to a `Void`-typed closure invocation.
    private func emitNestedFieldOffsetCycleWarning(for metatype: Any.Type) {
        #log(.info, "walkNestedExpandedFieldOffsets found \(metatype, privacy: .public) already open on the current path — cutting the cycle")
    }

    /// One level of the walk for `metatype`, built on first use and memoized
    /// for the process. Building reads only the metatype's own metadata — the
    /// helpers it calls touch no state of this backend — which is what makes
    /// the level shareable across every type, image and printer.
    private func nestedFieldOffsetLevel(of metatype: Any.Type) -> NestedFieldOffsetLevel {
        NestedFieldOffsetLevelMemo.level(for: metatype) {
            guard let wrapper = try? StructMetadata.createInProcess(metatype).asMetadataWrapper(in: .inProcess) else {
                return .notExpanded
            }
            switch wrapper {
            case .struct(let metadata):
                return .structFields(nestedStructFields(of: metadata))
            case .enum(let metadata),
                 .optional(let metadata):
                return .enumPayloads(nestedEnumPayloads(of: metadata))
            default:
                return .notExpanded
            }
        }
    }

    private func nestedStructFields(of metadata: StructMetadata) -> [NestedFieldOffsetLevel.StructField] {
        guard let descriptor = try? metadata.structDescriptor(in: .inProcess),
              let nestedFieldOffsets = try? metadata.fieldOffsets(for: descriptor, in: .inProcess),
              let nestedFieldRecords = try? descriptor.fieldDescriptor(in: .inProcess).records(in: .inProcess)
        else { return [] }
        let fieldEntries = Array(zip(nestedFieldRecords, nestedFieldOffsets))
        var fields: [NestedFieldOffsetLevel.StructField] = []
        for (fieldIndex, (nestedFieldRecord, nestedRelativeOffset)) in fieldEntries.enumerated() {
            guard let fieldName = try? nestedFieldRecord.fieldName(in: .inProcess) else { continue }
            let nestedMangledTypeName = try? nestedFieldRecord.mangledTypeName(in: .inProcess)
            let fieldTypeNode = nestedTypeNode(for: nestedMangledTypeName, parentMetadata: metadata)
            fields.append(NestedFieldOffsetLevel.StructField(
                fieldName: fieldName,
                typeName: Self.defaultTypeName(of: fieldTypeNode),
                typeNode: fieldTypeNode,
                relativeOffset: Int(nestedRelativeOffset),
                childMetatype: nestedMangledTypeName.flatMap { resolveNestedMetatype(for: $0, parentMetadata: metadata) },
                isLast: fieldIndex == fieldEntries.count - 1
            ))
        }
        return fields
    }

    private func nestedEnumPayloads(of metadata: EnumMetadata) -> [NestedFieldOffsetLevel.EnumPayload] {
        guard let descriptor = try? metadata.enumDescriptor(in: .inProcess),
              descriptor.hasPayloadCases,
              let records = try? descriptor.fieldDescriptor(in: .inProcess).records(in: .inProcess)
        else { return [] }
        let payloadRecords = Array(records.prefix(descriptor.numberOfPayloadCases))
        var payloads: [NestedFieldOffsetLevel.EnumPayload] = []
        for (payloadIndex, payloadRecord) in payloadRecords.enumerated() {
            guard let mangledTypeName = try? payloadRecord.mangledTypeName(in: .inProcess),
                  !mangledTypeName.isEmpty,
                  let payloadMetatype = resolveNestedMetatype(for: mangledTypeName, parentMetadata: metadata)
            else { continue }
            let payloadTypeNode = nestedTypeNode(for: mangledTypeName, parentMetadata: metadata)
            payloads.append(NestedFieldOffsetLevel.EnumPayload(
                caseName: (try? payloadRecord.fieldName(in: .inProcess)) ?? "payload",
                typeName: Self.defaultTypeName(of: payloadTypeNode),
                typeNode: payloadTypeNode,
                payloadMetatype: payloadMetatype,
                isLast: payloadIndex == payloadRecords.count - 1,
                // An indirect case stores a `Builtin.NativeObject` box
                // reference, not the declared payload laid out inline — so
                // the payload's own fields are not at these offsets and
                // descending into them would report memory that is not
                // there. It is also the only way a value-type field graph
                // can be cyclic at all (an inline self-reference would be
                // infinitely sized and would not compile), which is what
                // made `DVTIconKit`'s icon-spec tree explode here.
                // `enumPayloadSize` / `enumPayloadExtraInhabitantCount`
                // already treat the flag this way; this walk was the
                // outlier. Same call as a class reference: print the case,
                // stop at the pointer.
                descends: !payloadRecord.flags.contains(.isIndirectCase)
            ))
        }
        return payloads
    }

    private func resolveNestedMetatype(for mangledTypeName: MangledName, parentMetadata: some ValueMetadataProtocol) -> Any.Type? {
        if let boundType = staticallyBoundMetatype(for: mangledTypeName, parentMetadata: parentMetadata) {
            return boundType
        }
        guard let node = try? SymbolicDemangler.demangleTypeUncached(for: mangledTypeName, in: .inProcess),
              !needsGenericArguments(node, declaredInGenericType: isGeneric(parentMetadata))
        else { return nil }
        return try? RuntimeFunctions.getTypeByMangledNameInContext(mangledTypeName)
    }

    /// A nested field's type with the parent's generic arguments substituted
    /// where they can be read, else as the record names it; `nil` when the
    /// record names nothing or its name does not demangle.
    private func nestedTypeNode(for mangledTypeName: MangledName?, parentMetadata: some ValueMetadataProtocol) -> Node? {
        guard let mangledTypeName else { return nil }
        if let substitutedNode = substitutedNestedTypeNode(for: mangledTypeName, parentMetadata: parentMetadata) {
            return substitutedNode
        }
        return try? SymbolicDemangler.demangleTypeUncached(for: mangledTypeName, in: .inProcess)
    }

    /// The `.default` spelling a row keeps beside its node: what the dump
    /// prints, and what a printer that spells nothing itself prints.
    private static func defaultTypeName(of typeNode: Node?) -> String {
        typeNode?.printSemantic(using: .default).string ?? ""
    }

    // MARK: - Static generic-argument substitution (PAC-fault-avoiding)

    /// Upper bound on a variadic pack's element count when statically reading it
    /// from metadata. A well-formed pack is tiny; a larger value almost
    /// certainly means a misread word, so we bail to the unbound placeholder
    /// rather than drive an unbounded element loop.
    private var packElementCountLimit: Int { 256 }

    /// Depth-0 generic-argument layout facts for `parentMetadata`'s nominal
    /// type, sufficient to locate any key-argument slot in its inline
    /// generic-argument vector.
    ///
    /// Per the Swift ABI (`swift/include/swift/ABI/GenericContext.h`) and the
    /// runtime reader `SubstGenericParametersFromMetadata::getMetadata`, the
    /// vector is `[<numShapeClasses pack-length words>][<one word per
    /// hasKeyArgument parameter, in declaration order — metadata pointer,
    /// metadata-pack pointer, or value, all kinds interleaved>][<witness
    /// tables>]`. So a depth-0 parameter at `index` lives at
    /// `numShapeClasses + (count of hasKeyArgument parameters before index)`,
    /// regardless of kind; a `.typePack` parameter's pack-pointer slot and its
    /// length slot are named directly by its `GenericPackShapeDescriptor`.
    private struct TopLevelGenericLayout {
        let parameters: [GenericParamDescriptor]
        let keyArgumentFlags: [Bool]
        let numShapeClasses: Int
        /// Total size of the key-argument area (shape classes + per-parameter
        /// key arguments + witness tables), used as the slot bounds check.
        let totalKeyArguments: Int
        /// Metadata-kind pack-shape descriptors only (witness-table packs are
        /// excluded and, by ABI, ordered after metadata packs); the k-th entry
        /// describes the k-th `.typePack` key-argument parameter.
        let metadataPackShapeDescriptors: [GenericPackShapeDescriptor]
    }

    private func substitutedNestedTypeNode(for mangledTypeName: MangledName, parentMetadata: some ValueMetadataProtocol) -> Node? {
        guard let node = try? SymbolicDemangler.demangleTypeUncached(for: mangledTypeName, in: .inProcess) else { return nil }
        guard let layout = topLevelGenericLayout(of: parentMetadata) else { return node }
        return substitutingGenericParameters(in: node, parentMetadata: parentMetadata, layout: layout)
    }

    private func staticallyBoundMetatype(for mangledTypeName: MangledName, parentMetadata: some ValueMetadataProtocol) -> Any.Type? {
        guard let node = try? SymbolicDemangler.demangleTypeUncached(for: mangledTypeName, in: .inProcess) else { return nil }
        let typeNode = innerTypeNode(of: node)
        guard typeNode.kind == .dependentGenericParamType,
              let (depthValue, indexValue) = genericParameterDepthAndIndex(of: typeNode),
              depthValue == 0,
              let layout = topLevelGenericLayout(of: parentMetadata),
              indexValue < layout.parameters.count,
              // A bare field type that *is* a generic parameter can only be
              // recursed into when it resolves to a nominal type — i.e. a
              // `.type` parameter. `.value` / `.typePack` parameters have no
              // statically-walkable nested field layout (and their key-argument
              // slots are not metadata pointers), so they never recurse here.
              layout.parameters[indexValue].kind == .type,
              let flatIndex = depthZeroFlatIndex(forIndex: indexValue, keyArgumentFlags: layout.keyArgumentFlags)
        else { return nil }
        return boundGenericArgumentType(atSlot: layout.numShapeClasses + flatIndex, totalKeyArguments: layout.totalKeyArguments, of: parentMetadata)
    }

    /// Recursively substitutes every depth-0 generic-parameter reference in a
    /// nested field's demangled type node against `parentMetadata`'s specialized
    /// in-process generic arguments, so the rendered type name shows concrete
    /// arguments instead of unbound `A`/`B` placeholders. Each key-argument
    /// parameter kind reads the right slot of the metadata's inline
    /// generic-argument vector (see `TopLevelGenericLayout`):
    /// - `.type`     → resolve the metadata pointer to its mangled name and
    ///   splice in the demangled node (the original PAC-fault-avoiding path).
    /// - `.value`    → read the raw integer and splice in an `integer` /
    ///   `negativeInteger` literal (SE-0452, e.g. `InlineArray<3, UInt8>`).
    /// - `.typePack` → read the metadata pack and splice in a `pack` node of the
    ///   element type names (variadic generics).
    ///
    /// Any read failing its bounds / alignment / kind guards falls through to
    /// the unbound placeholder rather than risking a bad dereference.
    ///
    /// The replacement node takes the place of the matched bare
    /// `dependentGenericParamType`, whose enclosing `.type` wrapper is preserved
    /// by the recursion — so `.value` yields the canonical `type(integer)` shape
    /// and `.type` the canonical `type(<nominal>)`, exactly as the demangler
    /// would. The result is print-only — a row's `.default` spelling, and the
    /// node a printer spells its own way (`nestedTypeNode(for:parentMetadata:)`);
    /// it is never remangled, so a bare `pack` child needs no further
    /// wrapping: `.default` prints it as `Pack{…}`, the interface printer as
    /// its bare elements.
    private func substitutingGenericParameters(in node: Node, parentMetadata: some ValueMetadataProtocol, layout: TopLevelGenericLayout) -> Node {
        if #available(macOS 11, iOS 14, tvOS 14, watchOS 7, *),
           node.kind == .dependentGenericParamType,
           let (depthValue, indexValue) = genericParameterDepthAndIndex(of: node),
           depthValue == 0,
           indexValue < layout.parameters.count,
           layout.parameters[indexValue].hasKeyArgument,
           let flatIndex = depthZeroFlatIndex(forIndex: indexValue, keyArgumentFlags: layout.keyArgumentFlags) {
            let slot = layout.numShapeClasses + flatIndex
            switch layout.parameters[indexValue].kind {
            case .type:
                if let argumentType = boundGenericArgumentType(atSlot: slot, totalKeyArguments: layout.totalKeyArguments, of: parentMetadata),
                   let argumentNode = RuntimeTypeNameDemangling.node(forMetatype: argumentType) {
                    return innerTypeNode(of: argumentNode)
                }
            case .value:
                if let valueNode = substitutedValueNode(atSlot: slot, totalKeyArguments: layout.totalKeyArguments, of: parentMetadata) {
                    return valueNode
                }
            case .typePack:
                if let packNode = substitutedPackNode(forParameterAtIndex: indexValue, layout: layout, of: parentMetadata) {
                    return packNode
                }
            case .max:
                break
            }
        }
        // Never into a declaration the type names — an opaque type's defining
        // function, a local type's enclosing method, a constrained
        // extension's signature: their parameters are their own.
        let substitutedChildren = node.children.enumerated().map { childIndex, child in
            node.admitsGenericSubstitution(intoChildAt: childIndex)
                ? substitutingGenericParameters(in: child, parentMetadata: parentMetadata, layout: layout)
                : child
        }
        // Contents and children are mutually exclusive in a node's payload, so
        // the two cases take different factories. A leaf (an identifier's text,
        // an index) has no children and MUST be rebuilt through the
        // contents-only form — rebuilding it children-only would drop the text
        // and blank out every name in the substituted tree.
        guard !substitutedChildren.isEmpty else {
            return Node.createTransient(kind: node.kind, contents: node.contents)
        }
        return Node.createTransient(kind: node.kind, children: Array(substitutedChildren))
    }

    /// Resolves a `.type` key-argument slot to its concrete `Any.Type`.
    private func boundGenericArgumentType(atSlot slot: Int, totalKeyArguments: Int, of parentMetadata: some ValueMetadataProtocol) -> Any.Type? {
        guard let word = genericArgumentWord(atSlot: slot, totalKeyArguments: totalKeyArguments, of: parentMetadata) else { return nil }
        // The slot must hold a pointer-aligned metadata pointer. Reject a null
        // or misaligned word defensively: a stray non-pointer value reaching
        // here would otherwise be bit-cast to a bogus `Any.Type` and trap the
        // runtime inside `_mangledTypeName`.
        guard word != 0,
              word % UInt(MemoryLayout<UnsafeRawPointer>.alignment) == 0,
              let argumentPointer = UnsafeRawPointer(bitPattern: word) else { return nil }
        return unsafeBitCast(argumentPointer, to: Any.Type.self)
    }

    /// Builds an `integer` / `negativeInteger` literal node for a `.value`
    /// (SE-0452) key-argument slot, which stores the raw `Int` value inline.
    private func substitutedValueNode(atSlot slot: Int, totalKeyArguments: Int, of parentMetadata: some ValueMetadataProtocol) -> Node? {
        guard let word = genericArgumentWord(atSlot: slot, totalKeyArguments: totalKeyArguments, of: parentMetadata) else { return nil }
        let value = Int(bitPattern: word)
        if value >= 0 {
            return Node.createTransient(kind: .integer, contents: .index(UInt64(value)))
        } else {
            return Node.createTransient(kind: .negativeInteger, contents: .index(UInt64(value.magnitude)))
        }
    }

    /// Builds a `pack` node of element type names for a `.typePack` key-argument
    /// slot, which stores a `MetadataPackPointer` (its low bit is the on-heap
    /// lifetime flag). The pack length lives in the leading shape-class slot
    /// named by the parameter's metadata pack-shape descriptor.
    private func substitutedPackNode(forParameterAtIndex parameterIndex: Int, layout: TopLevelGenericLayout, of parentMetadata: some ValueMetadataProtocol) -> Node? {
        guard #available(macOS 11, iOS 14, tvOS 14, watchOS 7, *) else { return nil }
        guard parameterIndex < layout.parameters.count else { return nil }
        // The k-th metadata pack-shape descriptor describes the k-th `.typePack`
        // key-argument parameter.
        var packOrdinal = 0
        for earlierIndex in 0..<parameterIndex {
            let earlierParameter = layout.parameters[earlierIndex]
            if earlierParameter.hasKeyArgument, earlierParameter.kind == .typePack {
                packOrdinal += 1
            }
        }
        guard packOrdinal < layout.metadataPackShapeDescriptors.count else { return nil }
        let packShapeDescriptor = layout.metadataPackShapeDescriptors[packOrdinal]
        let packSlot = Int(packShapeDescriptor.layout.index)
        let shapeClassSlot = Int(packShapeDescriptor.layout.shapeClass)

        // Pack length: stored in the leading shape-class slot.
        guard let countWord = genericArgumentWord(atSlot: shapeClassSlot, totalKeyArguments: layout.totalKeyArguments, of: parentMetadata) else { return nil }
        let elementCount = Int(bitPattern: countWord)
        guard elementCount >= 0, elementCount <= packElementCountLimit else { return nil }
        if elementCount == 0 { return Node.createTransient(kind: .pack, children: []) }

        // Pack pointer: low bit is the on-heap lifetime flag — strip it.
        guard let packWord = genericArgumentWord(atSlot: packSlot, totalKeyArguments: layout.totalKeyArguments, of: parentMetadata) else { return nil }
        let elementsBitPattern = packWord & ~UInt(1)
        guard elementsBitPattern != 0,
              elementsBitPattern % UInt(MemoryLayout<UnsafeRawPointer>.alignment) == 0,
              let elementsBase = UnsafeRawPointer(bitPattern: elementsBitPattern) else { return nil }

        var elementNodes: [Node] = []
        for elementIndex in 0..<elementCount {
            let elementWord = elementsBase.load(fromByteOffset: elementIndex * MemoryLayout<UInt>.size, as: UInt.self)
            guard elementWord != 0,
                  elementWord % UInt(MemoryLayout<UnsafeRawPointer>.alignment) == 0,
                  let elementPointer = UnsafeRawPointer(bitPattern: elementWord) else { return nil }
            let elementType = unsafeBitCast(elementPointer, to: Any.Type.self)
            guard let elementNode = RuntimeTypeNameDemangling.node(forMetatype: elementType) else { return nil }
            elementNodes.append(elementNode)
        }
        return Node.createTransient(kind: .pack, children: elementNodes)
    }

    /// Reads the raw word at an absolute slot of `parentMetadata`'s inline
    /// generic-argument vector, bounds-checked against the key-argument area.
    private func genericArgumentWord<ParentMetadata: ValueMetadataProtocol>(atSlot slot: Int, totalKeyArguments: Int, of parentMetadata: ParentMetadata) -> UInt? {
        guard slot >= 0, slot < totalKeyArguments, let metadataPointer = try? parentMetadata.asPointer else { return nil }
        let genericArgumentsBase = metadataPointer.advanced(by: MemoryLayout<ParentMetadata.Layout>.size)
        return genericArgumentsBase.load(fromByteOffset: slot * MemoryLayout<UInt>.size, as: UInt.self)
    }

    private func topLevelGenericLayout(of parentMetadata: some ValueMetadataProtocol) -> TopLevelGenericLayout? {
        guard let descriptor = try? parentMetadata.descriptor(in: .inProcess),
              let genericContext = try? descriptor.genericContext(in: .inProcess),
              let topLevelParameters = genericContext.allParameters.first
        else { return nil }
        return TopLevelGenericLayout(
            parameters: topLevelParameters,
            keyArgumentFlags: topLevelParameters.map(\.hasKeyArgument),
            numShapeClasses: Int(genericContext.typePackHeader?.layout.numShapeClasses ?? 0),
            totalKeyArguments: Int(genericContext.header.numKeyArguments),
            metadataPackShapeDescriptors: genericContext.typePacks.filter { $0.kind == .metadata }
        )
    }

    private func depthZeroFlatIndex(forIndex index: Int, keyArgumentFlags: [Bool]) -> Int? {
        guard index >= 0, index < keyArgumentFlags.count, keyArgumentFlags[index] else { return nil }
        return keyArgumentFlags[0..<index].lazy.filter { $0 }.count
    }

    private func genericParameterDepthAndIndex(of node: Node) -> (depth: Int, index: Int)? {
        let children = Array(node.children)
        guard children.count == 2,
              let depthValue = children[0].index,
              let indexValue = children[1].index
        else { return nil }
        return (Int(depthValue), Int(indexValue))
    }

    private func innerTypeNode(of node: Node) -> Node {
        if node.kind == .type, let firstChild = node.firstChild {
            return firstChild
        }
        return node
    }

    /// Whether resolving the type takes the generic arguments of the type it
    /// was read in: it names a parameter, or it is — or holds — a reference to
    /// an accessor thunk, which does not say whether it reads one. The
    /// compiler refers to a thunk where the deployment target's runtime could
    /// not resolve the name: `let lock: Mutex<T>` of a generic type is one.
    /// Asked without the arguments, the runtime calls the thunk with none and
    /// the process ends in it. A type that is not generic has no parameter a
    /// thunk of its fields could read.
    private func needsGenericArguments(_ node: Node, declaredInGenericType isDeclaredInGenericType: Bool) -> Bool {
        switch node.kind {
        case .dependentGenericParamType, .dependentMemberType, .dependentAssociatedTypeRef:
            return true
        case .accessorFunctionReference:
            return isDeclaredInGenericType
        default:
            return node.children.contains { needsGenericArguments($0, declaredInGenericType: isDeclaredInGenericType) }
        }
    }

    /// Whether the type has generic arguments, its own or those of a type
    /// around it; taken to have when its descriptor cannot be read.
    private func isGeneric(_ metadata: some ValueMetadataProtocol) -> Bool {
        guard let descriptor = try? metadata.descriptor(in: .inProcess) else { return true }
        return descriptor.contextDescriptor.layout.flags.isGeneric
    }

    // MARK: - Enum layout (runtime)

    /// The enum's own value-witness type layout. A non-generic enum's metadata
    /// came from `…resolve(in: machO.context)` (matching the former
    /// `EnumDumper.typeLayout`), so its value-witness table must be read back
    /// through the same reader — the in-process `valueWitnessTable(in: .inProcess)`
    /// misinterprets that offset and segfaults. A specialization's metadata
    /// is an in-process address, read through `readingContext` the same way
    /// `fieldOffsets` reads it. Used by single-payload layout.
    private var enumTypeLayout: TypeLayout? {
        try? metadata?.valueWitnessTable(in: readingContext).typeLayout
    }

    /// A generic enum lays out per instantiation, so only a specialization —
    /// a definition that carries the instantiation's metadata — has a
    /// layout to show; the payload types then resolve through that metadata
    /// (evolution proposal `offline-generic-specialization`, which gives the
    /// offline path the same comments).
    var enumLayout: EnumLayoutCalculator.LayoutResult? {
        get async {
            guard configuration.producesContent(for: .printEnumLayout),
                  let enumValue,
                  !enumValue.descriptor.isGeneric || metadata != nil else { return nil }
            return try? await computeEnumLayout(enumValue, in: machO)
        }
    }

    /// A payload case's type: substituted through the specialization's
    /// metadata for a generic enum, the bare name otherwise.
    private func payloadMetatype(for mangledTypeName: MangledName, in machOImage: MachOImage) throws -> Any.Type? {
        if isGeneric {
            return resolveFieldMetatype(for: mangledTypeName, in: machOImage)
        }
        return try RuntimeFunctions.getTypeByMangledNameInContext(mangledTypeName, genericContext: nil, genericArguments: nil, in: machOImage)
    }

    private func computeEnumLayout(_ enumValue: Enum, in machOImage: MachOImage) async throws -> EnumLayoutCalculator.LayoutResult? {
        let payloadSize = try enumPayloadSize(enumValue.descriptor, in: machOImage)
        let numberOfPayloadCases = enumValue.numberOfPayloadCases
        let numberOfEmptyCases = enumValue.numberOfEmptyCases
        guard EnumLayoutCalculator.canProjectCases(numPayloadCases: Int(numberOfPayloadCases), numEmptyCases: Int(numberOfEmptyCases)) else { return nil }
        var layoutResult: EnumLayoutCalculator.LayoutResult
        if enumValue.isMultiPayload {
            let node = try SymbolicDemangler.demangleContext(for: .type(.enum(enumValue.descriptor)), in: machOImage.context)
            if let multiPayloadEnumDescriptor = MultiPayloadEnumDescriptorCache.shared.multiPayloadEnumDescriptor(for: node, in: machOImage), multiPayloadEnumDescriptor.usesPayloadSpareBits {
                let spareBytes = try multiPayloadEnumDescriptor.payloadSpareBits(in: machOImage.context)
                let spareBytesOffset = try multiPayloadEnumDescriptor.payloadSpareBitMaskByteOffset(in: machOImage.context)
                layoutResult = EnumLayoutCalculator.calculateMultiPayload(payloadSize: payloadSize.cast(), spareBytes: spareBytes, spareBytesOffset: spareBytesOffset.cast(), numPayloadCases: numberOfPayloadCases.cast(), numEmptyCases: numberOfEmptyCases.cast())
            } else {
                layoutResult = EnumLayoutCalculator.calculateTaggedMultiPayload(payloadSize: payloadSize.cast(), numPayloadCases: numberOfPayloadCases.cast(), numEmptyCases: numberOfEmptyCases.cast())
            }
        } else if enumValue.isSinglePayload, let typeLayout = enumTypeLayout {
            let enumSize: Int = typeLayout.size.cast()
            let payloadXI = try enumPayloadExtraInhabitantCount(enumValue.descriptor, in: machOImage)
                ?? Self.inferredSinglePayloadExtraInhabitantCount(
                    enumSize: enumSize,
                    payloadSize: payloadSize.cast(),
                    emptyCaseCount: numberOfEmptyCases.cast(),
                    enumExtraInhabitantCount: typeLayout.extraInhabitantCount.cast()
                )
            // Without the payload's extra-inhabitant count the XI/overflow
            // split is unknowable and any layout we produced would be a guess
            // presented as fact — degrade to "no layout" instead.
            guard let payloadXI else { return nil }
            layoutResult = EnumLayoutCalculator.calculateSinglePayload(payloadSize: payloadSize.cast(), numEmptyCases: numberOfEmptyCases.cast(), numExtraInhabitants: payloadXI)
            // The formula knows only how many extra inhabitants the payload
            // has, not which bytes they occupy (that is a per-payload-type
            // detail: a class reference's low invalid addresses, `String`'s
            // reserved discriminator patterns, …). The metadata is live in
            // this process, so replace the unresolved patterns with the exact
            // bytes the enum's own value witnesses write.
            if let exactCasePatterns = projectedExactCasePatterns(
                numberOfPayloadCases: numberOfPayloadCases.cast(),
                totalCases: layoutResult.cases.count
            ) {
                layoutResult = layoutResult.applyingExactCasePatterns(exactCasePatterns)
            }
        } else {
            return nil
        }
        // Cross-check against the authoritative value-witness size: the
        // formulas run on *derived* inputs (payload size from resolving each
        // payload type, spare bytes from `__swift5_mpenum`), and a resolution
        // gap would otherwise surface as a confidently-wrong layout — tag
        // regions past the end of the value, cases described by a mechanism
        // the enum does not use. When the check cannot run (no metadata for a
        // multi-payload enum) the formula output stands on descriptor data
        // alone, which does not depend on per-payload resolution succeeding.
        if let typeLayout = enumTypeLayout {
            let impliedSize = layoutResult.impliedTotalSize(payloadAreaSize: payloadSize.cast())
            guard impliedSize == typeLayout.size.cast() else { return nil }
        }
        if let declaredCaseNames = declaredEnumCaseNames(of: enumValue.descriptor, in: machOImage) {
            layoutResult = layoutResult.attachingDeclaredCaseNames(declaredCaseNames)
        }
        return layoutResult
    }

    /// Recovers the payload's extra-inhabitant count from the enum's *own*
    /// value-witness layout when the payload type itself could not be resolved.
    /// When the enum is payload-sized (no extra tag bytes were appended) the
    /// runtime computed `enumXI = payloadXI - emptyCases`
    /// (`swift_initEnumMetadataSinglePayload`), so
    /// `payloadXI = enumXI + emptyCases` — exact, not a guess. In the overflow
    /// layout (`enumSize > payloadSize`) the enum's XI count is always zero
    /// and the payload's count cannot be recovered, so callers must degrade.
    static func inferredSinglePayloadExtraInhabitantCount(
        enumSize: Int,
        payloadSize: Int,
        emptyCaseCount: Int,
        enumExtraInhabitantCount: Int
    ) -> Int? {
        guard enumSize == payloadSize else { return nil }
        return min(enumExtraInhabitantCount + emptyCaseCount, EnumLayoutCalculator.maximumExtraInhabitantCount)
    }

    /// The enum metadata's absolute in-process address. A non-generic enum's
    /// metadata wrapper was resolved through `machO` (see `enumTypeLayout`),
    /// so its `offset` is relative to the image base; specialized generic
    /// metadata resolves through `InProcessContext`, where the offset already
    /// is the absolute address.
    private var inProcessEnumMetadataPointer: UnsafeRawPointer? {
        guard let enumMetadata = metadata?.enum ?? metadata?.optional else { return nil }
        if isGeneric {
            return UnsafeRawPointer(bitPattern: enumMetadata.offset)
        }
        return machO.ptr + enumMetadata.offset
    }

    /// Exact per-case fixed-byte patterns projected through the enum's own
    /// value witnesses (`RuntimeEnumCaseProjector`), keyed by tag-order case
    /// index. `nil` degrades the caller to the formula-derived patterns.
    private func projectedExactCasePatterns(numberOfPayloadCases: Int, totalCases: Int) -> [Int: [Int: UInt8]]? {
        guard let enumMetadataPointer = inProcessEnumMetadataPointer else { return nil }
        guard let casePatterns = RuntimeEnumCaseProjector.projectCasePatterns(
            enumMetadataPointer: enumMetadataPointer,
            payloadCaseCount: numberOfPayloadCases,
            caseCount: totalCases
        ) else { return nil }
        return Dictionary(uniqueKeysWithValues: casePatterns.map { ($0.caseIndex, $0.fixedBytes) })
    }

    /// The source-level case names in tag order (field records store payload
    /// cases first, then empty cases — the same order the layout's projections
    /// use).
    private func declaredEnumCaseNames(of descriptor: EnumDescriptor, in machOImage: MachOImage) -> [String]? {
        guard let records = try? descriptor.fieldDescriptor(in: machOImage.context).records(in: machOImage.context) else { return nil }
        return try? records.map { try $0.fieldName(in: machOImage.context) }
    }

    @SemanticStringBuilder
    func enumPrefixComments(enumLayout: EnumLayoutCalculator.LayoutResult?) async -> SemanticString {
        if let enumLayout {
            configuration.optionalContent(.printEnumLayout) {
                BreakLine()
                configuration.enumLayoutComment(layoutResult: enumLayout)
            }
        }

        if configuration.printSpareBitAnalysis,
           let enumValue, !enumValue.descriptor.isGeneric, enumValue.isMultiPayload,
           let analysis = spareBitAnalysis(for: enumValue, in: machO) {
            BreakLine()
            configuration.spareBitAnalysisComment(analysis: analysis)
        }
    }

    private func spareBitAnalysis(for enumValue: Enum, in machOImage: MachOImage) -> SpareBitAnalyzer.Analysis? {
        try? {
            let node = try SymbolicDemangler.demangleContext(for: .type(.enum(enumValue.descriptor)), in: machOImage.context)
            guard let multiPayloadEnumDescriptor = MultiPayloadEnumDescriptorCache.shared.multiPayloadEnumDescriptor(for: node, in: machOImage),
                  multiPayloadEnumDescriptor.usesPayloadSpareBits else { return nil }
            let spareBytes = try multiPayloadEnumDescriptor.payloadSpareBits(in: machOImage.context)
            let spareBytesOffset = try multiPayloadEnumDescriptor.payloadSpareBitMaskByteOffset(in: machOImage.context)
            return SpareBitAnalyzer.analyze(bytes: spareBytes, startOffset: spareBytesOffset.cast())
        }()
    }

    private func enumPayloadSize(_ descriptor: EnumDescriptor, in machOImage: MachOImage) throws -> Int {
        guard descriptor.hasPayloadCases else { return .zero }
        let records = try descriptor.fieldDescriptor(in: machOImage.context).records(in: machOImage.context)
        guard !records.isEmpty else { return .zero }
        var payloadSize = 0
        let indirectPayloadSize = MemoryLayout<StoredPointer>.size
        for record in records {
            if record.flags.contains(.isIndirectCase) {
                payloadSize = max(payloadSize, indirectPayloadSize)
                continue
            }
            let mangledTypeName = try record.mangledTypeName(in: machOImage.context)
            guard !mangledTypeName.isEmpty else { continue }
            guard let metatype = try payloadMetatype(for: mangledTypeName, in: machOImage) else { continue }
            let typeLayout = try StructMetadata.createInProcess(metatype).asMetadataWrapper(in: .inProcess).valueWitnessTable(in: .inProcess).typeLayout
            payloadSize = max(payloadSize, typeLayout.size.cast())
        }
        return payloadSize
    }

    private func enumPayloadExtraInhabitantCount(_ descriptor: EnumDescriptor, in machOImage: MachOImage) throws -> Int? {
        guard descriptor.hasPayloadCases else { return nil }
        let records = try descriptor.fieldDescriptor(in: machOImage.context).records(in: machOImage.context)
        guard !records.isEmpty else { return nil }
        for record in records {
            if record.flags.contains(.isIndirectCase) {
                // An indirect case stores a `Builtin.NativeObject` box
                // reference regardless of its declared payload type, so the
                // payload's extra inhabitants are the heap-object ones (empty
                // cases ride the small invalid pointer values — the enum stays
                // payload-sized with no extra tag bytes).
                return EnumLayoutCalculator.heapObjectExtraInhabitantCount
            }
            let mangledTypeName = try record.mangledTypeName(in: machOImage.context)
            guard !mangledTypeName.isEmpty else { continue }
            guard let metatype = try payloadMetatype(for: mangledTypeName, in: machOImage) else { continue }
            let typeLayout = try StructMetadata.createInProcess(metatype).asMetadataWrapper(in: .inProcess).valueWitnessTable(in: .inProcess).typeLayout
            return typeLayout.extraInhabitantCount.cast()
        }
        return nil
    }
}

/// `Optional`, asked for the type it wraps through its metatype.
private protocol WrappingMetatype {
    static var wrappedMetatype: Any.Type { get }
}

extension Optional: WrappingMetatype {
    fileprivate static var wrappedMetatype: Any.Type { Wrapped.self }
}
