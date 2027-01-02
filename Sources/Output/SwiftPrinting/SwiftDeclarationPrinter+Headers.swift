import SwiftDeclaration
import MachOSwiftSection
import MachOKit
import Semantic
import Demangling
import OrderedCollections
import Dependencies
import SwiftDeclarationRendering
@_spi(Internals) import SwiftSymbols
@_spi(Internals) import SwiftInspection
import SwiftStdlibToolbox
import SwiftSectionUtilities

/// Model-driven declaration-header rendering for the interface path.
///
/// These mirror the header portion of `SwiftDump`'s `*Dumper.declaration`
/// getters but render the clean, **unbound** interface form straight from the
/// descriptor plus the shared `SwiftDeclarationRendering` helpers, so the
/// interface printer no longer instantiates a `SwiftDump` dumper. The dump path
/// keeps its own (address/offset-annotated, optionally generic-bound) header
/// rendering in `SwiftDump`; the two paths intentionally diverge.
@_spi(Support)
extension SwiftDeclarationPrinter {
    /// Renders a type's declaration header (`struct Foo<A> : Bar where …`),
    /// mirroring the matching `StructDumper`/`ClassDumper`/`EnumDumper`
    /// `declaration` getter.
    ///
    /// With a `boundTypeNode` (a user-driven specialization's bound name,
    /// `boundTypeNode(of:)`), the header renders the *bound* generic form
    /// instead: the name prints with its concrete type arguments
    /// (`Box<Int>`) via `BoundDumpedTypeNameRenderer`, and the
    /// generic-signature clause is skipped — emitting it again would produce
    /// `Box<Int><A: Hashable>` — while the invertible-protocol marker (and,
    /// for classes, the superclass segment) is kept. This mirrors the dump
    /// path's `boundDumpedMetatype()` handling in the `*Dumper.declaration`
    /// getters. Without it (the default), the clean unbound interface form
    /// renders straight from the descriptor as before.
    @SemanticStringBuilder
    package func renderTypeDeclarationHeader(for type: TypeContextWrapper, displayParentName: Bool, level: Int, leafNameNode: Node? = nil, boundTypeNode: Node? = nil, objcProtocolNames: [ProtocolName] = []) async throws -> SemanticString {
        let resolver = typeDemangleResolver
        switch type {
        case .struct(let dumped):
            Keyword(.struct)
            Space()
            if let boundTypeNode {
                try await BoundDumpedTypeNameRenderer.render(boundTypeNode, using: resolver)
            } else {
                try await renderUnboundTypeName(.struct, descriptorWrapper: .type(.struct(dumped.descriptor)), declaredName: declaredTypeName(of: .struct(dumped.descriptor)), displayParentName: displayParentName, leafNameNode: leafNameNode, resolver: resolver)
            }
            try await renderGenericSignatureWithInvertibles(genericContext: boundTypeNode == nil ? dumped.genericContext : nil, ownedBy: .type(.struct(dumped.descriptor)), invertibleProtocolSet: dumped.invertibleProtocolSet, resolver: resolver)
        case .enum(let dumped):
            Keyword(.enum)
            Space()
            if let boundTypeNode {
                try await BoundDumpedTypeNameRenderer.render(boundTypeNode, using: resolver)
            } else {
                try await renderUnboundTypeName(.enum, descriptorWrapper: .type(.enum(dumped.descriptor)), declaredName: declaredTypeName(of: .enum(dumped.descriptor)), displayParentName: displayParentName, leafNameNode: leafNameNode, resolver: resolver)
            }
            try await renderGenericSignatureWithInvertibles(genericContext: boundTypeNode == nil ? dumped.genericContext : nil, ownedBy: .type(.enum(dumped.descriptor)), invertibleProtocolSet: dumped.invertibleProtocolSet, resolver: resolver)
        case .class(let dumped):
            if dumped.descriptor.isActor {
                if isDistributedActor(dumped) {
                    Keyword(.distributed)
                    Space()
                }
                Keyword(.actor)
            } else {
                Keyword(.class)
            }
            Space()
            if let boundTypeNode {
                try await BoundDumpedTypeNameRenderer.render(boundTypeNode, using: resolver)
            } else {
                try await renderUnboundTypeName(.class, descriptorWrapper: .type(.class(dumped.descriptor)), declaredName: declaredTypeName(of: .class(dumped.descriptor)), displayParentName: displayParentName, leafNameNode: leafNameNode, resolver: resolver)
            }
            let superclass = try await renderClassInheritanceClause(dumped, objcProtocolNames: objcProtocolNames, resolver: resolver)
            if boundTypeNode == nil, let genericContext = dumped.genericContext {
                let depthLayout = GenericParameterDepthLayout.make(for: genericContext, ownedBy: .type(.class(dumped.descriptor)), in: machO.context)
                try await genericContext.dumpGenericSignature(resolver: resolver, depthLayout: depthLayout, in: machO.context) {
                    superclass
                }
            } else {
                superclass
            }
        }
    }

    /// The bound name a specialized definition's header prints —
    /// `Box<Swift.Int>` — or `nil` for an unspecialized one. A runtime
    /// specialization's comes from its metadata, as the runtime names it; an
    /// offline one's is the instantiation's name it was built with (evolution
    /// proposal `offline-generic-specialization`), which has the same shape.
    package func boundTypeNode(of typeDefinition: TypeDefinition) -> Node? {
        guard typeDefinition.isSpecialized else { return nil }
        if let metadata = typeDefinition.metadata {
            return SpecializedMetadataNodeSubstitution.boundTypeNode(for: metadata)
        }
        if typeDefinition.staticSpecialization != nil {
            return typeDefinition.typeName.node.materialize()
        }
        return nil
    }

    @SemanticStringBuilder
    private func renderGenericSignatureWithInvertibles(genericContext: TypeGenericContext?, ownedBy descriptorWrapper: ContextDescriptorWrapper, invertibleProtocolSet: InvertibleProtocolSet?, resolver: DemangleResolver) async throws -> SemanticString {
        if let genericContext {
            let depthLayout = GenericParameterDepthLayout.make(for: genericContext, ownedBy: descriptorWrapper, in: machO.context)
            try await genericContext.dumpGenericSignature(resolver: resolver, depthLayout: depthLayout, in: machO.context) {
                if let invertibleProtocolSet, invertibleProtocolSet.hasInvertedProtocols {
                    try await invertibleProtocolSet.dumpInvertedProtocolsInheritance(resolver: resolver)
                }
            }
        } else if let invertibleProtocolSet, invertibleProtocolSet.hasInvertedProtocols {
            try await invertibleProtocolSet.dumpInvertedProtocolsInheritance(resolver: resolver)
        }
    }

    @SemanticStringBuilder
    private func renderUnboundTypeName(_ kind: SemanticType.TypeKind, descriptorWrapper: ContextDescriptorWrapper, declaredName: DeclaredTypeName, displayParentName: Bool, leafNameNode: Node?, resolver: DemangleResolver) async throws -> SemanticString {
        if displayParentName {
            try await resolver.resolve(for: SymbolicDemangler.demangleContext(for: descriptorWrapper, in: machO.context)).replacingTypeNameOrOtherToTypeDeclaration()
        } else if configuration.marksCImportedTypeNames, let cImportedTypeNames = declaredName.cImportedTypeNames {
            // The declared name of a C-imported type known by two names
            // (evolution proposal `c-imported-type-name-spelling`): the region
            // tells a host the other one, the text stays what it prints.
            AnnotationRegion(.cImportedTypeName(cImportedTypeNames)) {
                renderLeafName(kind: kind, bareName: declaredName.name, leafNameNode: leafNameNode)
            }
        } else {
            renderLeafName(kind: kind, bareName: declaredName.name, leafNameNode: leafNameNode)
        }
    }

    /// The name a type's declaration prints, and the two names of a C-imported
    /// type that has two (evolution proposal `c-imported-type-name-spelling`).
    struct DeclaredTypeName {
        let name: String
        /// Both names of a C-imported type whose Swift and C names differ and
        /// are both known; nil for any other type.
        let cImportedTypeNames: CImportedTypeNames?
    }

    /// The name `descriptorWrapper`'s declaration prints.
    ///
    /// Any type but a C-imported one whose descriptor carries a C name other
    /// than its own prints its descriptor name. Such a C-imported type follows
    /// the rule its references follow (`TypeNodePrintable.printType`):
    /// spelling C names, its C name; spelling Swift names, the Swift spelling
    /// a registered resolver gives once it finds the module, else the
    /// descriptor name when that is the whole Swift name
    /// (`CImportedTypeSwiftNameTable.trustsUserFacingName(_:importInfo:)`),
    /// else its C name — a type imported as a member keeps only its leaf
    /// (`Key`) in the descriptor, which would read as a type of its own.
    func declaredTypeName(of descriptorWrapper: TypeContextDescriptorWrapper) async throws -> DeclaredTypeName {
        let userFacingName = try descriptorWrapper.namedContextDescriptor.name(in: machO.context)
        let descriptor = descriptorWrapper.typeContextDescriptor
        guard descriptor.hasImportInfo,
              (try? descriptor.isCImportedContextDescriptor(in: machO.context)) == true,
              let importInfo = try? descriptor.typeImportInfo(in: machO.context),
              let cName = importInfo.abiName,
              cName != userFacingName,
              !importInfo.isRelatedEntity
        else {
            return DeclaredTypeName(name: userFacingName, cImportedTypeNames: nil)
        }
        // Spelling C names prints the C name whatever the resolvers say; they are asked only for
        // the Swift name a marked declaration carries.
        let asksResolvers = configuration.cImportedTypeNameSpelling == .swiftName || configuration.marksCImportedTypeNames
        let swiftName: String?
        if asksResolvers, let resolvedSwiftName = await resolvedSwiftName(ofCImportedDescriptor: descriptorWrapper, cName: cName) {
            swiftName = resolvedSwiftName
        } else if CImportedTypeSwiftNameTable.trustsUserFacingName(userFacingName, importInfo: importInfo) {
            swiftName = userFacingName
        } else {
            swiftName = nil
        }
        let cImportedTypeNames = swiftName.map { CImportedTypeNames(swiftName: $0, cName: cName) }
        switch configuration.cImportedTypeNameSpelling {
        case .swiftName:
            return DeclaredTypeName(name: swiftName ?? cName, cImportedTypeNames: cImportedTypeNames)
        case .cName:
            return DeclaredTypeName(name: cName, cImportedTypeNames: cImportedTypeNames)
        }
    }

    /// The Swift spelling the registered resolvers give a C-imported type,
    /// asked the way a reference to it asks: only once a resolver finds its
    /// module, by its C name and the category its mangling spells.
    private func resolvedSwiftName(ofCImportedDescriptor descriptorWrapper: TypeContextDescriptorWrapper, cName: String) async -> String? {
        var resolvedModuleName = await moduleName(forTypeName: cName)
        if resolvedModuleName == nil {
            resolvedModuleName = await moduleName(forTypeName: cName.strippedRefSuffix)
        }
        guard resolvedModuleName != nil,
              var identity = try? SymbolicDemangler.demangleContext(for: descriptorWrapper.asContextDescriptorWrapper, in: machO.context)
        else { return nil }
        while identity.kind == .type, let wrapped = identity.children.first {
            identity = wrapped
        }
        return await swiftName(forCName: cName, category: CImportedTypeNameCategory(nodeKind: identity.kind))
    }

    /// Renders a declaration's own leaf name. For an ordinary type this is just
    /// `TypeDeclaration(kind, bareName)`; for a `private`/`fileprivate` type whose
    /// leaf name demangles to a `.privateDeclName`, the build-specific
    /// discriminator is surfaced as `(Name in _ABC)` by printing the leaf node with
    /// `.showPrivateDiscriminators`. Without it a discriminator-only difference
    /// between two builds renders as two identical bare names, making a nested
    /// private type look wholly changed when only its discriminator moved. Both
    /// `.default` printing and the descriptor `name` elide the discriminator, so
    /// re-including it requires that explicit option on the leaf node. `leafNameNode`
    /// is `nil` on the normal (non-diff) print path, which keeps the bare name.
    @SemanticStringBuilder
    private func renderLeafName(kind: SemanticType.TypeKind, bareName: String, leafNameNode: Node?) -> SemanticString {
        if let leafNameNode, leafNameNode.kind == .privateDeclName {
            leafNameNode.printSemantic(using: [.showPrivateDiscriminators])
        } else {
            TypeDeclaration(kind: kind, bareName)
        }
    }

    /// The superclass, then the Objective-C protocols the class declaration
    /// adopts (evolution proposal `swift-declared-objc-protocols`).
    @SemanticStringBuilder
    private func renderClassInheritanceClause(_ dumped: Class, objcProtocolNames: [ProtocolName], resolver: DemangleResolver) async throws -> SemanticString {
        let superclass = try await renderClassSuperclass(dumped, resolver: resolver)
        superclass
        for (offset, protocolName) in objcProtocolNames.offsetEnumerated() {
            Standard(offset.isStart && superclass.string.isEmpty ? ":" : ",")
            Space()
            try await resolver.resolve(for: protocolName.node.materialize())
        }
    }

    @SemanticStringBuilder
    private func renderClassSuperclass(_ dumped: Class, resolver: DemangleResolver) async throws -> SemanticString {
        let hasInvertedProtocols = dumped.invertibleProtocolSet?.hasInvertedProtocols ?? false
        if let superclassMangledName = try dumped.descriptor.superclassTypeMangledName(in: machO.context) {
            Standard(":")
            Space()
            try await resolver.resolve(for: SymbolicDemangler.demangleType(for: superclassMangledName, in: machO.context))
            if hasInvertedProtocols {
                Standard(",")
                Space()
                try await dumped.invertibleProtocolSet!.dumpInvertedProtocolNames(resolver: resolver)
            }
        } else if let resilientSuperclass = dumped.resilientSuperclass, let kind = dumped.descriptor.resilientSuperclassReferenceKind, let superclass = try await resilientSuperclass.dumpSuperclass(resolver: resolver, for: kind, in: machO.context) {
            Standard(":")
            Space()
            superclass
            if hasInvertedProtocols {
                Standard(",")
                Space()
                try await dumped.invertibleProtocolSet!.dumpInvertedProtocolNames(resolver: resolver)
            }
        } else if hasInvertedProtocols {
            try await dumped.invertibleProtocolSet!.dumpInvertedProtocolsInheritance(resolver: resolver)
        }
    }

    /// True when an `actor` class has at least one `distributedThunk` symbol
    /// whose class context matches it — mirroring `ClassDumper.isDistributedActor`.
    private func isDistributedActor(_ dumped: Class) -> Bool {
        guard dumped.descriptor.isActor else { return false }
        @Dependency(\.swiftSymbolIndexStore) var symbolIndexStore

        guard let currentTypeNode = try? SymbolicDemangler.demangleContext(for: .type(.class(dumped.descriptor)), in: machO.context) else { return false }
        // Without sugar: the descriptor of an actor in an extension of
        // `Array.Segment` reads as `[A].Segment.…`, a symbol as `Swift.Array.Segment.…`.
        let nameOptions = DemangleOptions.interfaceTypeBuilderOnly.subtracting(.synthesizeSugarOnTypes)
        let currentTypeName = currentTypeNode.print(using: nameOptions)

        for thunkSymbol in symbolIndexStore.symbols(of: .distributedThunk, in: machO) {
            let rootNode = thunkSymbol.demangledNode
            guard let functionNode = rootNode.children.first(where: { $0.kind != .distributedThunk }) else { continue }
            guard let contextNode = functionNode.children.first else { continue }
            let thunkTypeName = Node.create(kind: .type, child: contextNode.materialize()).print(using: nameOptions)
            if thunkTypeName == currentTypeName {
                return true
            }
        }
        return false
    }

    // MARK: - Protocol header

    /// Renders a protocol's declaration header (`protocol Foo : Bar where …`),
    /// mirroring `ProtocolDumper.declaration`. The header carries the
    /// requirements `requirementPartition` leaves on the protocol; the rest
    /// print on the `associatedtype` lines (`renderProtocolAssociatedTypes`).
    @SemanticStringBuilder
    package func renderProtocolDeclarationHeader(for dumped: MachOSwiftSection.`Protocol`, requirementPartition: ProtocolRequirementPartition, displayParentName: Bool, leafNameNode: Node? = nil) async throws -> SemanticString {
        let resolver = typeDemangleResolver
        Keyword(.protocol)
        Space()
        if displayParentName {
            try await resolver.resolve(for: SymbolicDemangler.demangleContext(for: .protocol(dumped.descriptor), in: machO.context)).replacingTypeNameOrOtherToTypeDeclaration()
        } else {
            renderLeafName(kind: .protocol, bareName: try dumped.descriptor.name(in: machO.context), leafNameNode: leafNameNode)
        }

        for (offset, requirement) in requirementPartition.protocolInheritanceClause.offsetEnumerated() {
            if offset.isStart {
                Standard(":")
            } else {
                Standard(",")
            }
            Space()
            try await requirement.descriptor.dumpContent(resolver: resolver, in: machO.context)
        }
        try await renderRequirementWhereClause(requirementPartition.protocolWhereClause, resolver: resolver)
    }

    /// Renders a protocol's `associatedtype` requirement lines, mirroring
    /// `ProtocolDumper.associatedTypes`, each with the requirements
    /// `requirementPartition` attaches to it: an inheritance clause
    /// (`associatedtype Nested: Swift.Sequence`) and a `where` clause.
    /// `~Swift.Copyable` joins the inheritance clause for a name the image's
    /// protocol extensions prove suppressible (SE-0503), which is the only
    /// way the declaration is known.
    @SemanticStringBuilder
    func renderProtocolAssociatedTypes(for dumped: MachOSwiftSection.`Protocol`, requirementPartition: ProtocolRequirementPartition, suppressedInvertibleProtocolsByAssociatedTypeName: [String: InvertibleProtocolSet], level: Int) async throws -> SemanticString {
        let resolver = typeDemangleResolver
        let associatedTypes = try dumped.descriptor.associatedTypes(in: machO.context)
        if !associatedTypes.isEmpty {
            for (offset, associatedType) in associatedTypes.offsetEnumerated() {
                BreakLine()
                Indent(level: level)
                try await memberRegion(MemberIdentifier.identifier(ofAssociatedTypeNamed: associatedType)) {
                    Keyword(.associatedtype)
                    Space()
                    TypeDeclaration(kind: .other, associatedType)
                    let inheritanceClause = requirementPartition.associatedTypeInheritanceClauses[associatedType] ?? []
                    for (inheritanceOffset, requirement) in inheritanceClause.offsetEnumerated() {
                        if inheritanceOffset.isStart {
                            Standard(":")
                        } else {
                            Standard(",")
                        }
                        Space()
                        try await requirement.descriptor.dumpProtocolContent(resolver: resolver, in: machO.context)
                    }
                    if let suppressedInvertibleProtocols = suppressedInvertibleProtocolsByAssociatedTypeName[associatedType] {
                        if inheritanceClause.isEmpty {
                            try await suppressedInvertibleProtocols.dumpInvertedProtocolsInheritance(resolver: resolver)
                        } else if suppressedInvertibleProtocols.hasInvertedProtocols {
                            Standard(",")
                            Space()
                            try await suppressedInvertibleProtocols.dumpInvertedProtocolNames(resolver: resolver)
                        }
                    }
                    try await renderRequirementWhereClause(requirementPartition.associatedTypeWhereClauses[associatedType] ?? [], resolver: resolver)
                }
                if offset.isEnd {
                    BreakLine()
                }
            }
        }
    }

    /// ` where A, B` — or nothing for no requirements.
    @SemanticStringBuilder
    private func renderRequirementWhereClause(_ requirements: [GenericRequirement], resolver: DemangleResolver) async throws -> SemanticString {
        if !requirements.isEmpty {
            Space()
            Keyword(.where)
            Space()
            for (offset, requirement) in requirements.offsetEnumerated() {
                try await requirement.descriptor.dumpProtocolRequirement(resolver: resolver, in: machO.context)
                if !offset.isEnd {
                    Standard(",")
                    Space()
                }
            }
        }
    }

    // MARK: - Extension merged associated-type typealiases

    /// Emits a deduplicated `typealias` block collected from sibling
    /// conformances, mirroring `AssociatedTypeDumper.records`.
    ///
    /// A witness whose underlying type an availability-conditional accessor
    /// thunk decides gets every branch listed in a comment above its
    /// `typealias` (``ConditionalWitnessComment``); the `typealias` itself is
    /// the newest platform's branch, as before.
    @SemanticStringBuilder
    func renderMergedAssociatedTypeRecords(of associatedTypes: [AssociatedType], level: Int) async throws -> SemanticString {
        let resolver = typeDemangleResolver
        let orderedRecords = collectUniqueAssociatedTypeRecords(of: associatedTypes)
        for (offset, record) in orderedRecords.offsetEnumerated() {
            let resolution = try SymbolicDemangler.demangleType(for: record.mangledTypeName, in: machO.context)
                .resolveOpaqueTypeCollectingConditionalCandidates(
                    witnessMangledName: record.mangledTypeName,
                    conformingTypeName: record.conformingTypeName,
                    in: machO,
                    reportingDegradationTo: opaqueTypeDegradationReporter(subject: record.name)
                )
            try await memberRegion(MemberIdentifier.identifier(ofAssociatedTypeNamed: record.name)) {
                conditionalWitnessComment(try await resolution.conditionalWitnessComments(associatedTypeName: record.name, resolvedBy: resolver), level: level)
                BreakLine()
                Indent(level: level)
                Keyword(.typealias)
                Space()
                TypeDeclaration(kind: .other, record.name)
                Space()
                Standard("=")
                Space()
                try await resolver.resolve(for: resolution.node)
            }
            if offset.isEnd {
                BreakLine()
            }
        }
    }

    /// The lines above an availability-conditional witness, each on a line of
    /// its own. Marking comment structure, they are one `conditionalWitness`
    /// region, every line after the first a `conditionalWitnessBranch`.
    @SemanticStringBuilder
    private func conditionalWitnessComment(_ lines: [StructuredComment], level: Int) -> SemanticString {
        let printedLines = SemanticString {
            for (lineIndex, line) in lines.enumerated() {
                BreakLine()
                Indent(level: level)
                comment(line, as: lineIndex == 0 ? nil : .conditionalWitnessBranch)
            }
        }
        if marksCommentStructure, !lines.isEmpty {
            AnnotationRegion(.conditionalWitness, content: printedLines)
        } else {
            printedLines
        }
    }

    private struct AssociatedTypeRecordDedupKey: Hashable {
        let name: String
        let mangledTypeName: MangledName
    }

    private func collectUniqueAssociatedTypeRecords(of associatedTypes: [AssociatedType]) -> [(name: String, mangledTypeName: MangledName, conformingTypeName: MangledName)] {
        var seenKeys: Set<AssociatedTypeRecordDedupKey> = []
        var orderedRecords: [(name: String, mangledTypeName: MangledName, conformingTypeName: MangledName)] = []
        for associatedType in associatedTypes {
            for record in associatedType.records {
                let recordName: String
                let mangledTypeName: MangledName
                do {
                    recordName = try record.name(in: machO.context)
                    mangledTypeName = try record.substitutedTypeName(in: machO.context)
                } catch {
                    continue
                }
                if seenKeys.insert(AssociatedTypeRecordDedupKey(name: recordName, mangledTypeName: mangledTypeName)).inserted {
                    orderedRecords.append((recordName, mangledTypeName, associatedType.conformingTypeName))
                }
            }
        }
        return orderedRecords
    }

    // MARK: - Model-driven stored fields / enum cases

    /// Renders a type's stored fields (struct/class) or cases (enum) straight from
    /// the indexed `SwiftDeclaration` model, replacing the `*Dumper.fields` blob.
    /// Mirrors the dumpers' `BreakLine` + `Indent` per-record framing.
    ///
    /// Per-field metadata comments (`// Field offset:`, `// Type Layout:`, the
    /// expanded nested-offset tree) are emitted through the shared
    /// `FieldLayoutRenderer` in `SwiftDeclarationRendering` — the same source the
    /// `SwiftDump` dumpers use — gated on the configuration flags. With the flags
    /// off (the clean interface form) nothing extra is emitted; with them on
    /// (e.g. RuntimeViewer / dump-parity callers) the comments match the
    /// former dumper-delegated output.
    ///
    /// Error contract (pre-leaf-migration `dumper.fields` semantics): a field
    /// whose record read, comment rendering, or type printing fails makes the
    /// whole type's rendering throw — it does not degrade into a silently
    /// empty line. The diff renderer keeps its own per-member catch via
    /// `printField` / `printEnumCase`.
    /// `typeContext` is the caller's materialized wrapper for this print
    /// operation (proposal 0002) — `printTypeDefinition` materializes once
    /// and threads it into both the header renderer and this function.
    @SemanticStringBuilder
    func renderModelFields(_ typeDefinition: TypeDefinition, typeContext: TypeContextWrapper, level: Int) async throws -> SemanticString {
        let fieldBlock = try await modelFieldBlock(typeDefinition, typeContext: typeContext, level: level, selection: .typeBody)
        fieldBlock.prologue
        for renderedField in fieldBlock.fields {
            VisibilityRegion(renderedField.visibility) {
                BreakLine()
                renderedField.content
            }
        }
        if !fieldBlock.fields.isEmpty {
            VisibilityRegion(.any(fieldBlock.fields.map(\.visibility))) {
                BreakLine()
            }
        }
    }

    /// The field declarations of `selection` by field name, each its comments
    /// and its declaration at `level`, without line breaks around it, and
    /// visible where the configuration prints it — for the expansion
    /// (`printMacroExpansion(of:attachedTo:level:)`,
    /// `printMacroExpansionParts(of:attachedTo:)`), which arranges them in
    /// rows of its own.
    func renderedModelFieldDeclarations(_ typeDefinition: TypeDefinition, typeContext: TypeContextWrapper, level: Int, selection: ModelMembersSelection) async throws -> [(fieldName: String, declaration: SemanticString)] {
        try await modelFieldBlock(typeDefinition, typeContext: typeContext, level: level, selection: selection).fields.map { renderedField in
            (renderedField.fieldName, renderedField.content.visible(under: renderedField.visibility))
        }
    }

    /// A type's rendered fields: an enum's layout prologue, then each field
    /// the selection prints, in field order, with the visibility it prints
    /// under and its content — the comments and the declaration, without the
    /// line break that opens it.
    struct ModelFieldBlock {
        var prologue = SemanticString()
        var fields: [(fieldName: String, visibility: VisibilityCondition, content: SemanticString)] = []
    }

    private func modelFieldBlock(_ typeDefinition: TypeDefinition, typeContext: TypeContextWrapper, level: Int, selection: ModelMembersSelection) async throws -> ModelFieldBlock {
        let isEnum = typeDefinition.typeName.kind == .enum

        // Shared metadata-comment renderer (single source of truth with
        // `SwiftDump`'s dumpers). `indentation: level` keeps the comments aligned
        // with the field declarations at this nesting depth, matching the former
        // dumper-delegated output.
        let renderConfiguration = DeclarationRenderConfiguration(
            demangleResolver: typeDemangleResolver,
            indentation: level,
            printFieldOffset: configuration.printFieldOffset,
            printTypeLayout: configuration.printTypeLayout,
            printEnumLayout: configuration.printEnumLayout,
            printVTableOffset: configuration.printVTableOffset,
            printExpandedFieldOffsets: configuration.printExpandedFieldOffsets,
            vtableOffsetTransformer: configuration.vtableOffsetTransformer,
            fieldOffsetTransformer: configuration.fieldOffsetTransformer,
            expandedFieldOffsetTransformer: configuration.expandedFieldOffsetTransformer,
            typeLayoutTransformer: configuration.typeLayoutTransformer,
            enumLayoutTransformer: configuration.enumLayoutTransformer,
            enumLayoutCaseTransformer: configuration.enumLayoutCaseTransformer,
            staticFieldLayoutProvider: staticFieldLayoutProvider(),
            staticLayoutDependencyResolution: configuration.staticLayoutDependencyResolution,
            marksOptionalContent: configuration.marksOptionalContent
        )
        .markingCommentStructure(configuration.marksCommentStructure)
        // The expanded tree names its types the way the fields below do
        // (evolution proposal `consistent-c-imported-type-spelling`).
        .spellingFieldLayoutTypeNamesThroughResolver(true)
        // An offline specialization carries its arguments instead of
        // metadata (evolution proposal `offline-generic-specialization`): the
        // static layout path computes the comments for them, and the fields
        // substitute them below.
        let staticSpecialization: GenericArgumentBinding? = typeDefinition.isSpecialized ? typeDefinition.staticSpecialization : nil
        let fieldLayoutRenderer = FieldLayoutRenderer(type: typeContext, metadata: typeDefinition.metadata, genericArgumentBinding: staticSpecialization, machO: machO, configuration: renderConfiguration)
        let fieldRecords = try typeDefinition.typeContextDescriptorWrapper.typeContextDescriptor.fieldDescriptor(in: machO.context).records(in: machO.context)
        // The generated computed properties carry no layout comments: those
        // describe their storage.
        let fieldOffsets = isEnum || selection == .observableMacroComputedProperties ? nil : fieldLayoutRenderer.fieldOffsets

        // Specialized definitions substitute each field's generic-parameter
        // references through the runtime metadata (`var value: A` →
        // `var value: Int`) — the same resolution the dump path performs via
        // `TypedDumper.fieldDemangledTypeNode(for:)`. Requires an in-process
        // image; a `nil` result per field falls back to the unbound node.
        let specializedMetadata: MetadataWrapper? = typeDefinition.isSpecialized ? typeDefinition.metadata : nil
        let specializedMachOImage: MachOImage? = specializedMetadata == nil ? nil : machO.asMachOImage

        let enumLayout = isEnum ? await fieldLayoutRenderer.enumLayout : nil

        var fieldBlock = ModelFieldBlock()
        // Type-level enum prologue (Enum Layout strategy + spare-bit summary),
        // emitted once before the cases — mirrors `EnumDumper.fields`.
        if isEnum, selection == .typeBody {
            fieldBlock.prologue = await fieldLayoutRenderer.enumPrefixComments(enumLayout: enumLayout)
        }

        // Exported-only filter (evolution proposal
        // `exported-only-interface`): the rendered fields are selected
        // up front, so a dropped field keeps every survivor's ORIGINAL index
        // (field records and layout comments are positional) and the trailing
        // break still follows the last field actually rendered. Enum cases
        // own no symbols and are never filtered.
        // An artificial record is compiler-emitted storage, not a declared
        // stored property, so the interface — which reads like the source —
        // leaves it out: an actor's `$defaultActor` storage is already implied
        // by the `actor` keyword (or the `@globalActor` attribute), and a
        // `@_rawLayout(like:)` struct's `_rawLayout` record (Swift 6.4)
        // renders as the type-level attribute instead. dump keeps showing
        // both, because dump shows what the records say.
        // A wrapped property's `_x` backing storage is hidden as well when its
        // member variable `x` renders instead; when `x`'s accessors are
        // stripped, `_x` stays in the list and the recovered declaration
        // prints in its place (`synthesizedPropertyWrapperMembers(of:)`).
        // When marking, a field the filter rules out renders too, visible
        // only while the filter is off, and the trailing break is visible
        // whenever any field is (evolution proposal
        // `exported-only-marking-mode`).
        // In an `@Observable` class (evolution proposal
        // `observable-macro-folding`) the registrar prints with the expansion
        // only; a tracked property's storage prints as the property in the
        // folded form and as itself in the expansion, and a stored `var` the
        // macro left alone with `@Observation.ObservationIgnored` in the folded
        // form. Marking, both forms print, each where its option value shows it.
        let synthesizedPropertyWrapperMembers = synthesizedPropertyWrapperMembers(of: typeDefinition)
        let folding = observableMacroFolding(of: typeDefinition)
        var renderedFields: [(index: Int, field: FieldDefinition, visibility: VisibilityCondition, form: ModelFieldForm)] = []
        for (fieldIndex, field) in typeDefinition.fields.enumerated() {
            guard !field.flags.contains(.isArtificial), !synthesizedPropertyWrapperMembers.hiddenFieldNames.contains(field.name) else { continue }
            let exportVisibility: VisibilityCondition? = isEnum ? .always : exportFilterVisibility(excluded: isExcludedByExportFilter(field: field))
            switch selection {
            case .observableMacroExpansion:
                guard folding.isExpansionOnly(field) || folding.trackedProperty(storedIn: field) != nil, let exportVisibility else { continue }
                renderedFields.append((fieldIndex, field, exportVisibility, .asDeclared))
            case .observableMacroComputedProperties:
                guard let trackedProperty = folding.trackedProperty(storedIn: field),
                      let visibility = trackedPropertyExportVisibility(trackedProperty, storedIn: field, folding: folding)
                else { continue }
                renderedFields.append((fieldIndex, field, visibility, .generatedComputedProperty(trackedProperty)))
            case .typeBody:
                if !folding.hasExpansion || isEnum {
                    if let exportVisibility {
                        renderedFields.append((fieldIndex, field, exportVisibility, .asDeclared))
                    }
                } else if folding.isExpansionOnly(field) {
                    if let visibility = combinedVisibility(exportVisibility, macroExpansionVisibility()) {
                        renderedFields.append((fieldIndex, field, visibility, .asDeclared))
                    }
                } else if let trackedProperty = folding.trackedProperty(storedIn: field) {
                    // The folded property is ruled on by the computed property
                    // the macro generated, the storage by its own accessors.
                    let foldedExportVisibility = trackedPropertyExportVisibility(trackedProperty, storedIn: field, folding: folding)
                    if let visibility = combinedVisibility(foldedExportVisibility, foldedMacroVisibility()) {
                        renderedFields.append((fieldIndex, field, visibility, .trackedProperty(trackedProperty)))
                    }
                    if let visibility = combinedVisibility(exportVisibility, macroExpansionVisibility()) {
                        renderedFields.append((fieldIndex, field, visibility, .asDeclared))
                    }
                } else if folding.ignoredStoredPropertyNames.contains(field.name) {
                    if let visibility = combinedVisibility(exportVisibility, foldedMacroVisibility()) {
                        renderedFields.append((fieldIndex, field, visibility, .observationIgnored))
                    }
                    if let visibility = combinedVisibility(exportVisibility, macroExpansionVisibility()) {
                        renderedFields.append((fieldIndex, field, visibility, .asDeclared))
                    }
                } else if let exportVisibility {
                    renderedFields.append((fieldIndex, field, exportVisibility, .asDeclared))
                }
            }
        }

        @SemanticStringBuilder
        func fieldContent(atIndex fieldIndex: Int, field: FieldDefinition, form: ModelFieldForm) async throws -> SemanticString {
            let fieldRecord = fieldRecords[safe: fieldIndex]
            let mangledTypeName = try fieldRecord?.mangledTypeName(in: machO.context)
            // Per-record metadata comments (single source of truth with the
            // `SwiftDump` dumpers): struct/class fields get the offset +
            // type-layout block; enum cases get the type-layout + enum-layout
            // block. A generated computed property has no storage of its own.
            let isGeneratedComputedProperty: Bool = {
                guard case .generatedComputedProperty = form else { return false }
                return true
            }()
            if let mangledTypeName, !isGeneratedComputedProperty {
                if isEnum {
                    try await fieldLayoutRenderer.enumCaseComments(forCaseAtIndex: fieldIndex, mangledTypeName: mangledTypeName, enumLayout: enumLayout)
                } else {
                    try await fieldLayoutRenderer.storedFieldComments(forFieldAtIndex: fieldIndex, mangledTypeName: mangledTypeName, fieldOffsets: fieldOffsets)
                }
            }
            // A tracked property printed in place of its storage carries the
            // computed property's accessors: where its slots and code are.
            let trackedMemberVariable: VariableDefinition? = {
                switch form {
                case .trackedProperty(let trackedProperty), .generatedComputedProperty(let trackedProperty):
                    return folding.trackedMemberVariablesByName[trackedProperty.name]
                case .asDeclared, .observationIgnored:
                    return nil
                }
            }()
            if let trackedMemberVariable {
                for accessor in trackedMemberVariable.accessors {
                    if let accessorVTableOffset = accessor.vtableOffset {
                        renderConfiguration.optionalContent(.printVTableOffset) {
                            renderConfiguration.vtableOffsetComment(slotOffset: accessorVTableOffset, label: accessor.vtableOffsetBase.qualifier(with: accessor.kind.addressLabel))
                        }
                    }
                    if let addressString = memberAddressString(forOffset: accessor.symbol.offset) {
                        optionalContent(.printMemberAddress) {
                            Indent(level: level)
                            AddressComment(addressString: addressString, label: accessor.kind.addressLabel, emit: true, marksStructure: marksCommentStructure)
                            BreakLine()
                        }
                    }
                }
                let objcFacts = trackedMemberVariable.resolvedObjCMemberFacts(trustingSelectorNameEvidence: trustsSelectorNameEvidence)
                if configuration.printExportStatus, !isReachedThroughAnotherDeclaration(objcFacts, isPossibleOverride: trackedMemberVariable.isPossibleOverride, symbolNames: trackedMemberVariable.accessors.map(\.symbol.name)), exportVerdict(forSymbolNames: trackedMemberVariable.accessors.map(\.symbol.name)) == false {
                    renderConfiguration.exportStatusComment()
                }
            } else if !isGeneratedComputedProperty {
                // A non-final stored `var`'s getter/setter occupy vtable slots
                // (evolution proposal 0006) — surface them with the same comment
                // the computed members get, so a stored property without any
                // vtable comment genuinely is statically dispatched rather than
                // silently unattributed (issue #106 §1).
                if !isEnum {
                    for accessor in field.accessors {
                        if let accessorVTableOffset = accessor.vtableOffset {
                            renderConfiguration.optionalContent(.printVTableOffset) {
                                renderConfiguration.vtableOffsetComment(slotOffset: accessorVTableOffset, label: accessor.vtableOffsetBase.qualifier(with: accessor.kind.addressLabel))
                            }
                        }
                    }
                }
                // Export status for stored `var`s whose accessor group joined
                // (evolution proposal 0008): a field with no accessor symbols
                // stays silent — "not checked", never "confirmed exported"; the
                // header digest states this explicitly. The same two exemptions
                // as `renderMember`: `override` accessors link through the
                // parent's dispatch thunk, and an `@objc` accessor dispatches
                // through objc_msgSend.
                if !isEnum, configuration.printExportStatus, !field.accessors.isEmpty, !isReachedThroughAnotherDeclaration(field), exportVerdict(forSymbolNames: field.accessors.map(\.symbol.name)) == false {
                    renderConfiguration.exportStatusComment()
                }
            }
            if !isEnum {
                let isDeclarationSynthesized = trackedMemberVariable == nil && {
                    switch form {
                    case .trackedProperty, .generatedComputedProperty: true
                    case .asDeclared, .observationIgnored: synthesizedPropertyWrapperMembers.synthesizedDeclaration(inPlaceOfField: field) != nil
                    }
                }()
                if isDeclarationSynthesized {
                    // Synthesized because the image keeps no accessor of the
                    // property, and a public one always has an exported getter.
                    // The storage's own level is the macro's or the wrapper's
                    // doing, not the property's.
                    let accessLevel: RecoveredAccessLevel? = switch field.accessLevel {
                    case nil, .limitedByEnclosingDeclaration, .undetermined: field.accessLevel
                    case .public, .internal, .fileprivate, .nonpublic: .nonpublic
                    }
                    accessLevelCommentLines(for: accessLevel, indentationLevel: level)
                } else if let trackedMemberVariable {
                    accessLevelCommentLines(for: trackedMemberVariable.accessLevel, setter: trackedMemberVariable.setterAccessLevel, indentationLevel: level)
                } else {
                    accessLevelCommentLines(for: field.accessLevel, setter: field.setterAccessLevel, indentationLevel: level)
                }
            }
            let substitutedTypeNode: Node? = {
                if let staticSpecialization {
                    return StaticSpecializationNodeSubstitution.substitutedTypeNode(
                        of: field.typeNode.materialize(),
                        binding: staticSpecialization,
                        staticFieldLayoutProvider: renderConfiguration.staticFieldLayoutProvider,
                        in: machO
                    )
                }
                guard let specializedMetadata, let specializedMachOImage, let mangledTypeName else { return nil }
                return SpecializedMetadataNodeSubstitution.substitutedFieldTypeNode(for: mangledTypeName, metadata: specializedMetadata, in: specializedMachOImage)
            }()
            Indent(level: level)
            if isEnum {
                // Payload presence follows the field record's mangled type name
                // (the model's `.hasMangledTypeName` flag) — the pre-refactor
                // `EnumDumper` gating — so a `Void` payload keeps its
                // parentheses and both paths spell the same case.
                try await printThrowingEnumCase(field, level: level, substitutedTypeNode: substitutedTypeNode)
            } else if case .trackedProperty(let trackedProperty) = form {
                if trackedProperty.origin == .synthesized {
                    // The storage's comments above describe the property's
                    // storage; the declaration is the source's, recovered from it.
                    comment(.note(FieldRecordRendering.synthesizedTrackedPropertyComment(backingFieldName: field.name)), as: .note)
                    BreakLine()
                    Indent(level: level)
                }
                let declaration = try await printThrowingTrackedProperty(trackedProperty, storedIn: field, memberVariable: trackedMemberVariable, level: level, substitutedTypeNode: substitutedTypeNode)
                // The anchor a host places this property's expansion part below.
                if configuration.marksAttachedMacros {
                    AnnotationRegion(.attachedMacroTrackedProperty(.observable, named: trackedProperty.name), content: declaration)
                } else {
                    declaration
                }
            } else if case .generatedComputedProperty(let trackedProperty) = form {
                if trackedProperty.origin == .synthesized {
                    // The image keeps none of the computed property's
                    // accessors; the macro wrote it all the same.
                    comment(.note(FieldRecordRendering.synthesizedTrackedPropertyComment(backingFieldName: field.name)), as: .note)
                    BreakLine()
                    Indent(level: level)
                }
                try await printThrowingTrackedProperty(trackedProperty, storedIn: field, memberVariable: trackedMemberVariable, level: level, substitutedTypeNode: substitutedTypeNode)
                Space()
                observableTrackedPropertyAccessorBlock(for: trackedProperty, level: level)
            } else if let synthesizedWrappedProperty = synthesizedPropertyWrapperMembers.synthesizedDeclaration(inPlaceOfField: field) {
                // The field's layout comments above still describe this
                // storage; the declaration is the source's, recovered from it.
                comment(.note(FieldRecordRendering.synthesizedWrappedPropertyComment(backingFieldName: field.name)), as: .note)
                BreakLine()
                Indent(level: level)
                let isObservationIgnored: Bool = {
                    guard case .observationIgnored = form else { return false }
                    return true
                }()
                if isObservationIgnored {
                    try await observationIgnoredAttribute(level: level)
                }
                try await printThrowingSynthesizedWrappedProperty(synthesizedWrappedProperty, level: level, placesAttributeOnItsOwnLine: isObservationIgnored)
            } else {
                if case .observationIgnored = form {
                    try await observationIgnoredAttribute(level: level)
                }
                try await printThrowingField(field, level: level, substitutedTypeNode: substitutedTypeNode)
            }
        }

        for renderedField in renderedFields {
            let content = try await fieldContent(atIndex: renderedField.index, field: renderedField.field, form: renderedField.form)
            let identifier = memberIdentifier(of: renderedField.field, printedAs: renderedField.form, folding: folding)
            fieldBlock.fields.append((renderedField.field.name, renderedField.visibility, memberRegion(identifier, content: content)))
        }
        return fieldBlock
    }

    // MARK: - Local types (evolution proposal `local-type-context-names`)

    /// The comment above the declaration of a type declared in a function or
    /// closure body: the name a reader is shown of it
    /// (`DefinitionName.localTypeDisplayName`, `Visitor #1 in
    /// Holder.countValues()`), or — when no source the image keeps names the
    /// function or closure — a sentence saying so. `nil` for any other type.
    package func localTypeDeclarationComment(for typeName: SwiftDeclaration.TypeName) -> StructuredComment? {
        switch typeName.node.localTypeNaming {
        case .compilerSpelled:
            typeName.localTypeDisplayName.map(StructuredComment.note)
        case .positionBased:
            // A file from before Swift 5.0 may not say what a private type is
            // declared in, which leaves the type looking like a local one.
            machO.recordsEnclosingTypes
                ? StructuredComment.note("Local type in a function or closure the binary does not name")
                : StructuredComment.unrecordedEnclosingDeclaration
        case nil:
            nil
        }
    }

    /// An extension header's extended type. A local type whose function no
    /// source names — or a type nested in one — keeps its position-based name
    /// in full, `Holder.(Visitor in $1a2b3c)`: printed like any other name it
    /// would read `Holder.Visitor`, a member type the source never declared,
    /// and alike for every unnamed `Visitor` of `Holder`. Both spellings carry
    /// module selectors when the configuration asks for them.
    ///
    /// The extended type of an extension of a C-imported type prints through
    /// the type printer, spelled the way its references and its declaration
    /// are (evolution proposal `c-imported-type-name-spelling`): spelling Swift
    /// names, `extension AnyWeakAttribute`, or `extension CoreFoundation.CGRect`
    /// once a resolver finds the module. Spelling C names it prints as the
    /// mangling spells it, which the plain spelling below already does.
    ///
    /// So does the extended type of an extension of a Swift type the SDK
    /// moved between modules (evolution proposal `moved-swift-type-modules`):
    /// `extension CoreFoundation.CGFloat` where the mangling says
    /// `CoreGraphics`, once a `MovedTypeModuleResolving` resolver names the
    /// module. Any other type keeps the plain spelling.
    @SemanticStringBuilder
    package func renderExtendedTypeName(_ extensionName: ExtensionName) async -> SemanticString {
        if spellsPositionNamedLocalType(extensionName.node) {
            let positionBasedNameOptions = DemangleOptions.interfaceTypeBuilderOnly.union(.showPrivateDiscriminators)
            TypeDeclaration(kind: extensionName.kind.semanticTypeKind, extensionName.name(using: configuration.usesModuleSelectors ? positionBasedNameOptions.union(.useModuleSelectors) : positionBasedNameOptions))
        } else if configuration.cImportedTypeNameSpelling == .swiftName,
                  isCImportedTypeReference(extensionName.node),
                  let spelledName = try? await typeDemangleResolver.resolve(for: extensionName.node) {
            spelledName.replacingTypeNameOrOtherToTypeDeclaration()
        } else if await isMovedTypeReference(extensionName.node),
                  let spelledName = try? await typeDemangleResolver.resolve(for: extensionName.node) {
            spelledName.replacingTypeNameOrOtherToTypeDeclaration()
        } else {
            extensionName.print(usesModuleSelectors: configuration.usesModuleSelectors)
        }
    }

    /// Whether `name`, with any `type` wrapper taken off, is a Swift type
    /// — or nested in one — whose outermost type a registered
    /// `MovedTypeModuleResolving` resolver says the SDK moved to another
    /// module. Never asks about a `__C` / `__ObjC` type, nor about a type
    /// declared in an extension or a function.
    private func isMovedTypeReference(_ name: NodeReference) async -> Bool {
        var current = name
        while current.kind == .type, let wrapped = current.children.first {
            current = wrapped
        }
        while current.kind.isAnyGeneric, let context = current.children.first {
            if context.kind == .module {
                guard let moduleName = context.text, moduleName != objcModule, moduleName != cModule,
                      current.children.count > 1, let typeName = current.children[1].text
                else { return false }
                return await declaringModuleName(ofMovedTypeNamed: typeName, originallyDefinedIn: moduleName) != nil
            }
            current = context
        }
        return false
    }

    /// Whether `name`, with any `type` wrapper taken off, is a nominal type
    /// directly in `__C` / `__C_Synthesized`.
    private func isCImportedTypeReference(_ name: NodeReference) -> Bool {
        var current = name
        while current.kind == .type, let wrapped = current.children.first {
            current = wrapped
        }
        guard let contextNode = current.children.first, contextNode.kind == .module else { return false }
        return contextNode.text == objcModule || contextNode.text == cModule
    }

    /// Whether `name` or a type it is nested in is a position-based local
    /// type.
    private func spellsPositionNamedLocalType(_ name: NodeReference) -> Bool {
        var current = name
        while true {
            if current.localTypeNaming == .positionBased {
                return true
            }
            while [.type, .boundGenericStructure, .boundGenericClass, .boundGenericEnum, .boundGenericOtherNominalType].contains(current.kind), let wrapped = current.children.first {
                current = wrapped
            }
            guard current.kind.isAnyGeneric, let context = current.children.first else {
                return false
            }
            current = context
        }
    }
}

extension ExtensionKind {
    /// The kind `ExtensionName.print()` declares the extended type as.
    fileprivate var semanticTypeKind: SemanticType.TypeKind {
        switch self {
        case .type(.enum):
            .enum
        case .type(.struct):
            .struct
        case .type(.class):
            .class
        case .protocol:
            .protocol
        case .typeAlias:
            .other
        }
    }
}
