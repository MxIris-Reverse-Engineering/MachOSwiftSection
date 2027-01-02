import Semantic
@_spi(Internals) import Demangling
import MachOKit
import MachOSwiftSection
import SwiftSectionUtilities
import Dependencies
import OrderedCollections
@_spi(Internals) import SwiftSymbols
@_spi(Internals) import SwiftInspection
import SwiftObjCInterop
import SwiftThunkAnalysis
import SwiftDeclarationRendering

package struct ClassDumper<MachO: MachOFieldLayoutRenderable>: TypedDumper {
    package typealias Dumped = Class

    package typealias Metadata = ClassMetadataObjCInterop

    package let dumped: Dumped

    package let metadataContext: DumperMetadataContext<Metadata>?

    package let configuration: DumperConfiguration

    package let machO: MachO

    @Dependency(\.swiftSymbolIndexStore)
    private var symbolIndexStore

    package init(_ dumped: Dumped, using configuration: DumperConfiguration, in machO: MachO) {
        self.init(dumped, metadataContext: nil, using: configuration, in: machO)
    }

    package init(_ dumped: Dumped, metadataContext: DumperMetadataContext<Metadata>?, using configuration: DumperConfiguration, in machO: MachO) {
        self.dumped = dumped
        self.metadataContext = metadataContext
        self.configuration = configuration
        self.machO = machO
    }

    private var demangleResolver: DemangleResolver {
        configuration.demangleResolver
    }

    /// The class's ObjC ancestor chain for the header comment: the same table
    /// the member sections annotate from, looked up once more here because the
    /// header prints before the member loop computes its context node.
    private var objcAncestorChainHierarchy: ObjCClassHierarchy? {
        guard let contextNode = try? SymbolicDemangler.demangleContext(for: .type(.class(dumped.descriptor)), in: machO.context),
              let qualifiedName = NodeTypeNaming.nominalQualifiedName(ofDemangledRoot: contextNode)
        else { return nil }
        return ObjCMembers.table(forSwiftClassQualifiedName: qualifiedName, in: machO)?.hierarchy
    }

    package var declaration: SemanticString {
        get async throws {
            // A class `@Observable` expanded (evolution proposal
            // `observable-macro-folding`): the dump keeps every member the
            // macro generated, as the records have them, and says which macro
            // generated them, on the header line as the `@objc @implementation`
            // header does.
            if ObservableMacroRecognition.isObservableClass(.class(dumped.descriptor), in: machO.context) {
                Standard("@")
                try await demangleResolver.resolve(for: ObservableMacroRecognition.observableAttributeNameNode)
                Space()
            }
            if dumped.descriptor.isActor {
                if isDistributedActor {
                    Keyword(.distributed)
                    Space()
                }
                Keyword(.actor)
            } else {
                Keyword(.class)
            }

            Space()

            try await name
            let superclass = try await superclass
            // For a specialized class dumper, `name` already prints the
            // bound generic form so the `<A: Hashable, ...>` clause would
            // duplicate the type-argument display. Emit the superclass
            // segment directly in that case.
            let isBound = boundDumpedMetatype() != nil
            if !isBound, let genericContext = dumped.genericContext {
                let depthLayout = GenericParameterDepthLayout.make(for: genericContext, ownedBy: .type(.class(dumped.descriptor)), in: machO.context)
                try await genericContext.dumpGenericSignature(resolver: demangleResolver, depthLayout: depthLayout, in: machO.context) {
                    superclass
                }
            } else {
                superclass
            }
        }
    }

    /// The set of inner function nodes of `.distributedThunk` symbols whose class
    /// context matches this class. Used for both class-level (`distributed actor`)
    /// and method-level (`distributed func`) keyword emission.
    private var distributedFunctionNodes: Set<StructuralNodeReferenceKey> {
        get throws {
            guard dumped.descriptor.isActor else { return [] }

            let currentTypeNode = try SymbolicDemangler.demangleContext(for: .type(.class(dumped.descriptor)), in: machO.context)
            // Without sugar, as in `validNode(for:visitedNodes:)`.
            let nameOptions = DemangleOptions.interfaceTypeBuilderOnly.subtracting(.synthesizeSugarOnTypes)
            let currentTypeName = currentTypeNode.print(using: nameOptions)

            var nodes: Set<StructuralNodeReferenceKey> = []

            for thunkSymbol in symbolIndexStore.symbols(of: .distributedThunk, in: machO) {
                let rootNode = thunkSymbol.demangledNode
                guard let functionNode = rootNode.children.first(where: { $0.kind != .distributedThunk }) else { continue }
                guard let contextNode = functionNode.children.first else { continue }
                let thunkTypeName = Node.create(kind: .type, child: contextNode.materialize()).print(using: nameOptions)
                guard thunkTypeName == currentTypeName else { continue }
                // Structural key over the store-backed reference: the method
                // loop probes with reference-form function nodes, and keying
                // structurally spares materializing a tree per thunk.
                nodes.insert(StructuralNodeReferenceKey(functionNode))
            }

            return nodes
        }
    }

    private var isDistributedActor: Bool {
        guard dumped.descriptor.isActor else { return false }
        return ((try? distributedFunctionNodes) ?? []).isEmpty == false
    }

    @SemanticStringBuilder
    package var superclass: SemanticString {
        get async throws {
            let hasInvertedProtocols = dumped.invertibleProtocolSet?.hasInvertedProtocols ?? false
            if let superclassMangledName = try dumped.descriptor.superclassTypeMangledName(in: machO.context) {
                Standard(":")
                Space()
                try await demangleResolver.resolve(for: SymbolicDemangler.demangleType(for: superclassMangledName, in: machO.context))
                if hasInvertedProtocols {
                    Standard(",")
                    Space()
                    try await dumped.invertibleProtocolSet!.dumpInvertedProtocolNames(resolver: demangleResolver)
                }
            } else if let resilientSuperclass = dumped.resilientSuperclass, let kind = dumped.descriptor.resilientSuperclassReferenceKind, let superclass = try await resilientSuperclass.dumpSuperclass(resolver: demangleResolver, for: kind, in: machO.context) {
                Standard(":")
                Space()
                superclass
                if hasInvertedProtocols {
                    Standard(",")
                    Space()
                    try await dumped.invertibleProtocolSet!.dumpInvertedProtocolNames(resolver: demangleResolver)
                }
            } else if hasInvertedProtocols {
                try await dumped.invertibleProtocolSet!.dumpInvertedProtocolsInheritance(resolver: demangleResolver)
            }
        }
    }

    package var fields: SemanticString {
        get async throws {
            // Shared field-metadata comment rendering (single source with
            // `SwiftPrinting`). See `StructDumper.fields` for the rationale
            // behind `autoResolveAccessorMetadata: false`.
            let fieldLayoutRenderer = FieldLayoutRenderer(
                type: .class(dumped),
                metadata: try? metadataContext?.resolvedMetadataWrapper(),
                machO: machO,
                configuration: configuration,
                autoResolveAccessorMetadata: false
            )
            let fieldOffsets = fieldLayoutRenderer.fieldOffsets
            let accessLevels = try await accessLevels()
            // `final` recovery for stored `var`s (evolution proposal 0006),
            // mirroring the model path in `TypeDefinition.index`: a stored
            // `var` whose accessors occupy no vtable slot was declared
            // `final`. Both sets stay empty when the evidence is missing
            // (a class that cannot testify, stripped symbols), and a name
            // absent from `storedAccessorFieldNames` never gets marked —
            // absence of evidence is not `final`.
            let canRecoverFinalFields = dumped.canRecoverFinalMembers(in: machO)
            let finalRecoveryInterfaceName = canRecoverFinalFields ? try await interfaceName.string : ""
            // Same-named private types share the stripped name bucket, and
            // both sets below decide a `final` keyword — so the lookups must
            // be node-matched exactly like the member loops in `members`
            // (issue #115). A context that cannot be demangled falls back to
            // the name-only (merged) lookup rather than dropping evidence.
            let finalRecoveryContextNode = canRecoverFinalFields ? try? SymbolicDemangler.demangleContext(for: .type(.class(dumped.descriptor)), in: machO.context) : nil
            let vtableAccessorNames = canRecoverFinalFields ? vtableAccessorFieldNames(interfaceNameString: finalRecoveryInterfaceName, contextNode: finalRecoveryContextNode) : []
            let storedAccessorNames = canRecoverFinalFields ? storedAccessorFieldNames(interfaceNameString: finalRecoveryInterfaceName, contextNode: finalRecoveryContextNode) : []
            for (offset, fieldRecord) in try dumped.descriptor.fieldDescriptor(in: machO.context).records(in: machO.context).offsetEnumerated() {
                BreakLine()

                let mangledTypeName = try fieldRecord.mangledTypeName(in: machO.context)

                try await fieldLayoutRenderer.storedFieldComments(forFieldAtIndex: offset.index, mangledTypeName: mangledTypeName, fieldOffsets: fieldOffsets)

                let fieldName = try fieldRecord.fieldName(in: machO.context)

                let propertyName = LazyStorageName.propertyName(ofStorageNamed: fieldName) ?? fieldName

                if !fieldRecord.flags.contains(.isArtificial) {
                    accessLevels?.fieldComments(forFieldNamed: propertyName, isVariable: fieldRecord.flags.contains(.isVariadic), using: configuration)
                }

                Indent(level: configuration.indentation)

                let demangledTypeNode = try storedFieldTypeNode(for: mangledTypeName)

                let isFinalField = canRecoverFinalFields
                    && fieldRecord.flags.contains(.isVariadic)
                    && storedAccessorNames.contains(propertyName)
                    && !vtableAccessorNames.contains(propertyName)

                fieldDeclarationKeywords(for: fieldRecord, typeNode: demangledTypeNode, fieldName: fieldName, isFinal: isFinalField)

                MemberDeclaration(propertyName)

                Standard(":")

                Space()

                try await storedFieldType(demangledTypeNode)

                if offset.isEnd {
                    BreakLine()
                }
            }
        }
    }

    /// `ObjC protocols: P, Q`, the protocols the class's own data lists — an
    /// extension of the class's module included, folded into it by the
    /// compiler. One a Swift conformance of the class implies is marked, as
    /// the interface leaves it out.
    private func objcProtocolComments(ofClassNamed contextNode: Node?) async throws -> [String] {
        guard let contextNode,
              let qualifiedName = NodeTypeNaming.nominalQualifiedName(of: contextNode),
              let adoption = ObjCProtocolAdoptionIndex.shared.adoption(ofSwiftClassQualifiedName: qualifiedName, in: machO)
        else { return [] }
        func names(_ runtimeNames: [String]) async throws -> String {
            var printedNames: [String] = []
            for runtimeName in runtimeNames {
                let typeNode = Node.createTransient(kind: .type, child: ObjCRuntimeNames.protocolNode(forRuntimeName: runtimeName, in: machO))
                let printedName = try await demangleResolver.resolve(for: typeNode).string
                printedNames.append(adoption.impliedProtocolRuntimeNames.contains(runtimeName) ? "\(printedName) (implied by a Swift conformance)" : printedName)
            }
            return printedNames.joined(separator: ", ")
        }
        guard !adoption.declaredProtocolRuntimeNames.isEmpty else { return [] }
        return ["ObjC protocols: \(try await names(adoption.declaredProtocolRuntimeNames))"]
    }

    package var body: SemanticString {
        get async throws {
            // Same-named private types share the stripped name bucket; the
            // context node picks this type's own sub-bucket (issue #115).
            // A context that cannot be demangled falls back to the name-only
            // (merged) lookup rather than dropping members. It is also the
            // name whose private declarations the class's source-file comment
            // names, and its members' leave out (evolution proposal
            // `private-declaration-source-files`).
            let contextNode = try? SymbolicDemangler.demangleContext(for: .type(.class(dumped.descriptor)), in: machO.context)
            let contextNodes: [Node] = contextNode.map { [$0] } ?? []

            unrecordedEnclosingDeclarationComment(ofTypeNamed: contextNode)

            configuration.privateDeclarationSourceFileComments(for: contextNodes, indentationLevel: 0)

            let interfaceNameString = try await interfaceName.string
            let overrideAttribution = contextNode.map { OverrideAttribution(of: dumped, named: $0, in: machO) }
            let accessLevels = accessLevels(named: contextNode, interfaceName: interfaceNameString, overrideAttribution: overrideAttribution)
            accessLevels?.typeComment(using: configuration)

            // The ObjC runtime name the source chose (evolution proposal
            // `objc-custom-class-name`), as the attribute the interface prints.
            if let customObjCClassName = SwiftClassObjectIndex.shared.customObjCClassName(forClassDescriptorOffset: dumped.descriptor.offset, in: machO) {
                Keyword(customObjCClassName.attribute.keyword)
                Standard("(\(customObjCClassName.name))")
                BreakLine()
            }

            try await declaration

            Space()

            Standard("{")

            // The ObjC ancestor chain (evolution proposal
            // `objc-ancestor-override-recovery`) right under the header, on a
            // line of its own — whether or not any member follows — then the
            // ObjC protocols the class adopts, which no conformance record
            // names (evolution proposal `swift-declared-objc-protocols`).
            let ancestorChainHierarchy = objcAncestorChainHierarchy.flatMap { $0.ancestors.isEmpty ? nil : $0 }
            let objcProtocolComments = try await objcProtocolComments(ofClassNamed: contextNode)
            if let ancestorChainHierarchy {
                BreakLine()
                Indent(level: 1)
                Comment(ObjCMemberRendering.ancestorChainComment(for: ancestorChainHierarchy))
            }
            for objcProtocolComment in objcProtocolComments {
                BreakLine()
                Indent(level: 1)
                Comment(objcProtocolComment)
            }
            if ancestorChainHierarchy != nil || !objcProtocolComments.isEmpty {
                BreakLine()
            }

            try await fields

            let distributedFunctionNodes = (try? self.distributedFunctionNodes) ?? []

            var methodVisitedNodes: OrderedSet<StructuralNodeReferenceKey> = []
            let vtableStart = VTableStart(of: dumped, in: machO.context)
            for (offset, descriptor) in dumped.methodDescriptors.offsetEnumerated() {
                BreakLine()

                // Attribution, in order of evidence: the descriptor's own `Tq`
                // symbol (one per member, at the descriptor's own address, so
                // identical code folding cannot reach it), then the symbols at
                // the implementation address (not invertible under folding —
                // the fallback, not the source of truth). Pre-resolved before
                // any keyword is emitted because the distributed check reads
                // the node, and before the comments because the source-file
                // one leads them.
                let implementationSymbols = descriptor.implementationSymbols(in: machO)
                let attributedMethodNode = descriptor.attributedMemberNode(in: machO)
                var resolvedMethodNode = attributedMethodNode
                if resolvedMethodNode == nil, let implementationSymbols {
                    resolvedMethodNode = try? await validNode(for: implementationSymbols, visitedNodes: methodVisitedNodes)
                }

                configuration.privateDeclarationSourceFileComments(for: resolvedMethodNode.map { [$0] } ?? [], enclosedBy: contextNodes, indentationLevel: configuration.indentation)

                if configuration.printVTableOffset, let vtableStart {
                    configuration.vtableOffsetComment(slot: vtableStart.slot(at: offset.index))
                }

                if configuration.printMemberAddress, let implementationOffset = try? descriptor.implementationAddress(in: machO.context) {
                    configuration.memberAddressComment(offset: implementationOffset, addressString: machO.addressString(forOffset: implementationOffset))
                }

                if descriptor.implementation.isNull {
                    configuration.deletedMethodSlotComment()
                } else if attributedMethodNode == nil, let implementationSymbols, implementationSymbols.count > 1 {
                    configuration.ambiguousAttributionComment(foldedSymbolCount: implementationSymbols.count)
                }

                Indent(level: 1)

                let isDistributedMethod: Bool = {
                    guard descriptor.flags.kind == .method,
                          let root = resolvedMethodNode,
                          let functionNode = root.children.first(where: { $0.kind == .function }) else { return false }
                    return distributedFunctionNodes.contains(StructuralNodeReferenceKey(functionNode))
                }()

                dumpMethodKind(for: descriptor)

                dumpMethodKeyword(for: descriptor, isDistributed: isDistributedMethod)

                try await dumpMethodDeclaration(for: descriptor, resolvedNode: resolvedMethodNode, visitedNodes: &methodVisitedNodes)

                if offset.isEnd {
                    BreakLine()
                }
            }

            var parentVTableCache = ParentClassVTableCache()
            for (offset, descriptor) in dumped.methodOverrideDescriptors.offsetEnumerated() {
                BreakLine()

                if configuration.printVTableOffset {
                    if let vtableSlot = try? parentVTableCache.slot(for: descriptor, in: machO.context) {
                        configuration.vtableOffsetComment(slot: vtableSlot)
                    }
                }

                if configuration.printMemberAddress, let implementationOffset = try? descriptor.implementationAddress(in: machO.context) {
                    configuration.memberAddressComment(offset: implementationOffset, addressString: machO.addressString(forOffset: implementationOffset))
                }

                let implementationSymbols = descriptor.implementationSymbols(in: machO)
                let implementationNode = overrideAttribution?.matches[offset.index]?.implementationNode
                if implementationNode == nil, let implementationSymbols, implementationSymbols.count > 1 {
                    configuration.ambiguousAttributionComment(foldedSymbolCount: implementationSymbols.count)
                }

                Indent(level: 1)

                let methodDescriptor = try descriptor.methodDescriptor(in: machO.context)

                // An override slot keeps the implementation-address route: its
                // descriptor has no `Tq` symbol, and the parent's descriptor
                // names the parent's member, not this class's implementation.
                // See the note in `Descriptor+MethodDescriptorSymbols.swift`.
                // One that `OverrideAttribution` cannot name goes by its
                // address: another member folded onto it is no override.
                if let implementationNode {
                    dumpMethodKind(for: methodDescriptor?.resolved)
                    Keyword(.override)
                    Space()
                    try await demangleResolver.resolve(for: implementationNode)
                } else if let implementationOffset = try? descriptor.implementationAddress(in: machO.context) {
                    dumpMethodKind(for: methodDescriptor?.resolved)
                    Keyword(.override)
                    Space()
                    FunctionDeclaration(machO.addressString(forOffset: implementationOffset).insertSubFunctionPrefix)
                } else if let methodDescriptor {
                    switch methodDescriptor {
                    case .symbol(let symbol):
                        Keyword(.override)
                        Space()
                        try await SymbolicDemangler.demangleSymbolReference(for: symbol, in: machO).asyncMap { try await demangleResolver.resolve(for: $0) }
                    case .element(let element):
                        dumpMethodKind(for: element)
                        Keyword(.override)
                        Space()
                        dumpMethodKeyword(for: element)
                        var visitedNodes: OrderedSet<StructuralNodeReferenceKey> = []
                        try? await dumpMethodDeclaration(for: element, visitedNodes: &visitedNodes)
                    }
                } else {
                    Error("Symbol not found")
                }

                if offset.isEnd {
                    BreakLine()
                }
            }

            var methodDefaultOverrideVisitedNodes: OrderedSet<StructuralNodeReferenceKey> = []
            for (offset, descriptor) in dumped.methodDefaultOverrideDescriptors.offsetEnumerated() {
                BreakLine()

                if configuration.printMemberAddress, let implementationOffset = try? descriptor.implementationAddress(in: machO.context) {
                    configuration.memberAddressComment(offset: implementationOffset, addressString: machO.addressString(forOffset: implementationOffset))
                }

                Indent(level: 1)

                Keyword(.override)

                Space()

                // The implementation is a shim of its own (`Twd`), which
                // leads from the accessor clients built against an older
                // version override to the one that replaced it. A member
                // folded onto its address is not what the slot holds.
                if let symbols = descriptor.implementationSymbols(in: machO), let node = try await validNode(for: defaultOverrideSymbols(among: symbols), visitedNodes: methodDefaultOverrideVisitedNodes) {
                    try await demangleResolver.resolve(for: node)
                    _ = methodDefaultOverrideVisitedNodes.append(StructuralNodeReferenceKey(node))
                } else if let implementationOffset = try? descriptor.implementationAddress(in: machO.context) {
                    FunctionDeclaration(machO.addressString(forOffset: implementationOffset).insertSubFunctionPrefix)
                } else {
                    Error("Symbol not found")
                }

                if offset.isEnd {
                    BreakLine()
                }
            }

            // `override` of ObjC-inherited members (evolution proposal
            // `objc-ancestor-override-recovery`): the class's own ObjC method
            // table against its ancestors'. Nil for a class with no static
            // class object (generic) or no ObjC methods of its own. The
            // chain itself printed under the header, above.
            let objcMemberTable = contextNode
                .flatMap { NodeTypeNaming.nominalQualifiedName(ofDemangledRoot: $0) }
                .flatMap { ObjCMembers.table(forSwiftClassQualifiedName: $0, in: machO) }

            let memberSymbolsByKind = SwiftSymbolIndexStore.MemberKind.allCases.map { kind in
                if let contextNode {
                    (kind: kind, symbols: symbolIndexStore.memberSymbols(of: kind, for: interfaceNameString, node: contextNode, in: machO))
                } else {
                    (kind: kind, symbols: symbolIndexStore.memberSymbols(of: kind, for: interfaceNameString, in: machO))
                }
            }
            // The same two exemptions the interface path applies (evolution
            // proposal 0008): a member whose only reachability is not its own
            // exported symbol must not be flagged. An `override`'s symbol is
            // an ordinary member symbol of THIS class (external callers link
            // the parent's dispatch thunk), and an `@objc` member dispatches
            // through objc_msgSend — its ObjC entry point is the
            // implementation name plus the `To` suffix, which identifies it
            // without demangling.
            // An override its class added a vtable entry for is reached through
            // that one, and gets no exemption.
            let exemptSymbolNames = configuration.printExportStatus
                ? overrideSymbolNames(among: memberSymbolsByKind.flatMap(\.symbols), by: overrideAttribution).filter { !OverrideSymbolMatcher.haveVTableEntriesOfTheirOwn(symbolNames: [$0], in: machO) }
                : []

            // The name-only third tier over the overriding methods the table
            // tied to no symbol. Always rendered — the comment names the
            // evidence, so a name-only tie reads as one.
            let inferredObjCMembers = ObjCMemberRendering.inferredOverrides(for: objcMemberTable, memberSymbols: memberSymbolsByKind.flatMap(\.symbols))

            for (kind, memberSymbols) in memberSymbolsByKind {
                for (offset, symbol) in memberSymbols.offsetEnumerated() {
                    if offset.isStart {
                        BreakLine()

                        Indent(level: 1)

                        InlineComment(kind.description)
                    }

                    BreakLine()

                    configuration.privateDeclarationSourceFileComments(for: [symbol.demangledNode], enclosedBy: contextNodes, indentationLevel: configuration.indentation)

                    if configuration.printMemberAddress {
                        configuration.memberAddressComment(offset: symbol.offset, addressString: machO.addressString(forOffset: symbol.offset))
                    }

                    if configuration.printExportStatus,
                       !exemptSymbolNames.contains(symbol.name),
                       !symbolIndexStore.containsSymbol(named: symbol.name + "To", in: machO),
                       objcMemberTable?.member(forMemberSymbolNamed: symbol.name) == nil,
                       objcMemberTable?.member(forAllocatorSymbolNamed: symbol.name) == nil,
                       inferredObjCMembers[symbol.name] == nil,
                       symbolIndexStore.isExportedIncludingDerivedSymbols(name: symbol.name, in: machO) == false {
                        configuration.exportStatusComment()
                    }

                    accessLevels?.memberComment(forSymbolNamed: symbol.name, node: symbol.demangledNode, using: configuration)

                    initAccessorFieldsComment(for: symbol)

                    Indent(level: 1)

                    try await demangleResolver.resolve(for: symbol.demangledNode)

                    if let member = objcMemberTable?.member(forMemberSymbolNamed: symbol.name) ?? objcMemberTable?.member(forAllocatorSymbolNamed: symbol.name) ?? inferredObjCMembers[symbol.name] {
                        Space()
                        Comment(ObjCMemberRendering.memberComment(for: member))
                    }

                    if offset.isEnd {
                        BreakLine()
                    }
                }
            }

            // The members the image keeps only as their `@objc` thunk: the
            // optimizer inlined the Swift body into the thunk and deleted the
            // Swift entry point, so no member symbol above names them
            // (evolution proposal `thunk-only-objc-members`).
            for kind in SwiftSymbolIndexStore.MemberKind.allCases {
                let thunkSymbols = if let contextNode {
                    symbolIndexStore.objcThunkMemberSymbols(of: kind, for: interfaceNameString, node: contextNode, in: machO)
                } else {
                    symbolIndexStore.objcThunkMemberSymbols(of: kind, for: interfaceNameString, in: machO)
                }
                for (offset, symbol) in thunkSymbols.filter(isOnlySymbolOfItsMember).offsetEnumerated() {
                    if offset.isStart {
                        BreakLine()

                        Indent(level: 1)

                        InlineComment("[ObjC Thunk] " + kind.description)
                    }

                    BreakLine()

                    configuration.privateDeclarationSourceFileComments(for: [symbol.demangledNode], enclosedBy: contextNodes, indentationLevel: configuration.indentation)

                    if configuration.printMemberAddress {
                        configuration.memberAddressComment(offset: symbol.offset, addressString: machO.addressString(forOffset: symbol.offset))
                    }

                    Indent(level: 1)

                    try await demangleResolver.resolve(for: symbol.demangledNode)

                    // Keyed by the member's own name, which the thunk's is
                    // with `To` appended.
                    if let member = objcMemberTable?.member(forMemberSymbolNamed: String(symbol.name.dropLast(2))) {
                        Space()
                        Comment(ObjCMemberRendering.memberComment(for: member))
                    }

                    if offset.isEnd {
                        BreakLine()
                    }
                }
            }

            for kind in SwiftSymbolIndexStore.MemberKind.allCases {
                let methodDescriptorSymbols = if let contextNode {
                    symbolIndexStore.methodDescriptorMemberSymbols(of: kind, for: interfaceNameString, node: contextNode, in: machO)
                } else {
                    symbolIndexStore.methodDescriptorMemberSymbols(of: kind, for: interfaceNameString, in: machO)
                }
                for (offset, symbol) in methodDescriptorSymbols.offsetEnumerated() {
                    if offset.isStart {
                        BreakLine()

                        Indent(level: 1)

                        InlineComment("[Method] " + kind.description)
                    }

                    BreakLine()

                    configuration.privateDeclarationSourceFileComments(for: [symbol.demangledNode], enclosedBy: contextNodes, indentationLevel: configuration.indentation)

                    if configuration.printMemberAddress {
                        configuration.memberAddressComment(offset: symbol.offset, addressString: machO.addressString(forOffset: symbol.offset))
                    }

                    // These rows are the `Tq` method-descriptor DATA symbols;
                    // the derived-form expansion only makes sense over the
                    // member's implementation name, so strip the suffix
                    // before querying (querying "…Tq" would append the
                    // derived suffixes onto it — "…TqTj" etc. never exist —
                    // degrading to the bare-name query this proposal's own
                    // analysis rejects).
                    let implementationName = symbol.name.hasSuffix("Tq") ? String(symbol.name.dropLast(2)) : symbol.name
                    if configuration.printExportStatus, symbolIndexStore.isExportedIncludingDerivedSymbols(name: implementationName, in: machO) == false {
                        configuration.exportStatusComment()
                    }

                    accessLevels?.memberComment(forSymbolNamed: implementationName, node: symbol.demangledNode, using: configuration)

                    Indent(level: 1)

                    try await demangleResolver.resolve(for: symbol.demangledNode)

                    if offset.isEnd {
                        BreakLine()
                    }
                }
            }

            Standard("}")
        }
    }

    /// Whether `thunkSymbol`, an `@objc` thunk (`$s…To`), is the only symbol
    /// its member has. The thunk's name is the member's mangled name with
    /// `To` appended, so the member's own symbols are found by name: its
    /// implementation, the implementation merged with an identical one
    /// (`Tm`), and for an initializer, whose thunk enters the initializing
    /// entry point, the allocating entry point as well.
    private func isOnlySymbolOfItsMember(_ thunkSymbol: DemangledSymbol) -> Bool {
        let thunkName = thunkSymbol.name
        guard thunkName.hasSuffix("To") else { return false }
        let implementationName = String(thunkName.dropLast(2))
        var memberSymbolNames = [implementationName]
        if implementationName.hasSuffix("fc") {
            memberSymbolNames.append(String(implementationName.dropLast(2)) + "fC")
        }
        return !memberSymbolNames.contains { memberSymbolName in
            symbolIndexStore.containsSymbol(named: memberSymbolName, in: machO) || symbolIndexStore.containsSymbol(named: memberSymbolName + "Tm", in: machO)
        }
    }

    /// For the fields, which are printed on their own too.
    private func accessLevels() async throws -> DumpedTypeAccessLevels? {
        guard configuration.printAccessLevel else { return nil }
        let contextNode = try? SymbolicDemangler.demangleContext(for: .type(.class(dumped.descriptor)), in: machO.context)
        // A stored property overrides nothing of a Swift superclass.
        return accessLevels(named: contextNode, interfaceName: try await interfaceName.string, overrideAttribution: nil)
    }

    private func accessLevels(named contextNode: Node?, interfaceName: String, overrideAttribution: OverrideAttribution?) -> DumpedTypeAccessLevels? {
        guard configuration.printAccessLevel else { return nil }
        let objcMemberTable = contextNode
            .flatMap { NodeTypeNaming.nominalQualifiedName(ofDemangledRoot: $0) }
            .flatMap { ObjCMembers.table(forSwiftClassQualifiedName: $0, in: machO) }
        let memberSymbols = contextNode.map { contextNode in
            SwiftSymbolIndexStore.MemberKind.allCases.flatMap { symbolIndexStore.memberSymbols(of: $0, for: interfaceName, node: contextNode, in: machO) }
        } ?? []
        let inferredObjCMembers = ObjCMemberRendering.inferredOverrides(for: objcMemberTable, memberSymbols: memberSymbols)
        var facts = DumpedTypeAccessLevels.ClassMemberFacts()
        facts.methodDescriptors = dumped.methodDescriptors
        facts.memberSymbols = memberSymbols
        facts.overrideSymbolNames = overrideSymbolNames(among: memberSymbols, by: overrideAttribution)
        facts.isObjC = { symbolName in
            symbolIndexStore.containsSymbol(named: symbolName + "To", in: machO)
                || objcMemberTable?.member(forMemberSymbolNamed: symbolName) != nil
                || objcMemberTable?.member(forAllocatorSymbolNamed: symbolName) != nil
                || inferredObjCMembers[symbolName] != nil
        }
        return DumpedTypeAccessLevels(of: dumped.descriptor, named: contextNode, interfaceName: interfaceName, classMemberFacts: facts, configuration: configuration, in: machO)
    }

    /// The names of the member symbols that are an `override`, or may be one.
    /// External callers link the PARENT's dispatch thunk, and the subclass
    /// exports nothing of its own, so the member-symbol loops exempt them from
    /// export-status annotation (evolution proposal 0008).
    ///
    /// The members are matched, not the names at the descriptors'
    /// implementations: that address may be a vtable thunk's or an async
    /// function pointer's, whose names are not the member's, and folding puts
    /// the names of members there that override nothing.
    private func overrideSymbolNames(among memberSymbols: [DemangledSymbol], by overrideAttribution: OverrideAttribution?) -> Set<String> {
        guard let overrideAttribution else { return [] }
        return Set(memberSymbols.filter { memberSymbol in
            let joinKey = OverrideSymbolMatcher.memberJoinKey(for: memberSymbol.demangledNode)
            return overrideAttribution.descriptorIndicesByOverridingMember[joinKey] != nil || overrideAttribution.possiblyOverridingMembers.contains(joinKey)
        }.map(\.name))
    }

    /// Those that are a default override's shim.
    private func defaultOverrideSymbols(among symbols: Symbols) -> Symbols {
        Symbols(offset: symbols.offset, symbols: symbols.filter { symbol in
            SymbolicDemangler.demangleSymbolReference(for: symbol, in: machO)?.children.contains { $0.kind == .defaultOverride } ?? false
        })
    }

    package var name: SemanticString {
        get async throws {
            if let boundNode = boundDumpedTypeNode() {
                try await resolveBoundDumpedTypeName(boundNode)
            } else {
                try await _name(using: demangleResolver)
            }
        }
    }

    /// The name the symbol index files the type's members under, which is
    /// printed with these options. Under `.interface` the name of a type
    /// declared in a constrained extension carries the extension's signature,
    /// and that of a type declared in an extension of an imported class lacks
    /// the module `__C`: no bucket has either name, and the type was dumped
    /// without members.
    private var interfaceName: SemanticString {
        get async throws {
            try await _name(using: .options(.interfaceTypeBuilderOnly))
        }
    }

    @SemanticStringBuilder
    private func _name(using resolver: DemangleResolver) async throws -> SemanticString {
        try await dumped.dumpedName(using: resolver, configuration: configuration, in: machO.context)
    }

    @SemanticStringBuilder
    private func dumpMethodKind(for descriptor: MethodDescriptor?) -> SemanticString? {
        if let descriptor {
            if let kind = descriptor.flags.kind {
                InlineComment("[\(kind)]")
            } else {
                InlineComment("[unknown kind, flags 0x\(String(descriptor.flags.rawValue, radix: 16))]")
            }

            Space()
        }
    }

    /// Whether the slot's member is declared `class`: every entry here has a
    /// vtable method descriptor, so a type-level one was.
    private func printsClassKeyword(for descriptor: MethodDescriptor) -> Bool {
        !descriptor.flags.isInstance && descriptor.flags.kind != .`init`
    }

    /// The member `memberNode` names, without the `static` a type-level
    /// member's mangling wraps it in; `nil` when it carries none. The slot's
    /// `class` says it already, and both would read `class func static` (issue
    /// #140).
    private static func removingStatic(from memberNode: NodeReference) -> Node? {
        guard memberNode.kind == .global, memberNode.children.contains(where: { $0.kind == .static }) else { return nil }
        let children = memberNode.materialize().children.map { child in
            child.kind == .static ? child.firstChild ?? child : child
        }
        return Node.createTransient(kind: .global, children: children)
    }

    @SemanticStringBuilder
    private func dumpMethodKeyword(for descriptor: MethodDescriptor, isDistributed: Bool = false) -> SemanticString {
        if printsClassKeyword(for: descriptor) {
            Keyword(.class)
            Space()
        }

        if descriptor.flags.isDynamic {
            Keyword(.dynamic)
            Space()
        }

        if descriptor.flags.kind == .method {
            if isDistributed {
                Keyword(.distributed)
                Space()
            }
            Keyword(.func)
            Space()
        }
    }

    @SemanticStringBuilder
    private func dumpMethodDeclaration(for descriptor: MethodDescriptor, resolvedNode: NodeReference? = nil, visitedNodes: inout OrderedSet<StructuralNodeReferenceKey>) async throws -> SemanticString {
        // No `Tq` lookup here on purpose. The vtable loop resolves attribution
        // itself and passes the result in as `resolvedNode`; the OTHER caller
        // is the override loop's `.element` leg, where `descriptor` is the
        // PARENT class's method descriptor — attributing through its `Tq`
        // symbol would rename the overriding member to the overridden one
        // (`override ResilientChild.init()` → `override ResilientBase.init()`)
        // and drop the vtable-thunk dispatch detail the implementation symbol
        // carries.
        let node: NodeReference?
        if let resolvedNode {
            node = resolvedNode
        } else if let symbols = descriptor.implementationSymbols(in: machO) {
            node = try await validNode(for: symbols, visitedNodes: visitedNodes)
        } else {
            node = nil
        }

        if let node {
            if printsClassKeyword(for: descriptor), let nodeWithoutStatic = Self.removingStatic(from: node) {
                try await demangleResolver.resolve(for: nodeWithoutStatic)
            } else {
                try await demangleResolver.resolve(for: node)
            }
            _ = visitedNodes.append(StructuralNodeReferenceKey(node))
        } else if let implementationOffset = try? descriptor.implementationAddress(in: machO.context) {
            FunctionDeclaration(machO.addressString(forOffset: implementationOffset).insertSubFunctionPrefix)
        } else {
            // A null implementation with no `Tq` symbol to name it: the slot is
            // an ABI tombstone (see `deletedMethodSlotComment`) whose member
            // name this image does not carry.
            Error("<unnamed vtable slot>")
        }
    }

    /// Names of the stored properties, a `lazy` one's the one in the source,
    /// whose getter/setter/modify/read accessors occupy vtable slots — i.e. the
    /// stored `var`s that were NOT declared `final`. Paired with
    /// `storedAccessorFieldNames(interfaceNameString:contextNode:)` (the
    /// evidence gate) by `fields` to recover the `final` keyword on the
    /// remaining stored `var`s (evolution proposal 0006).
    ///
    /// Two evidence sources, same as the model path in `TypeDefinition.index`:
    /// the descriptor→implementation-symbol resolution, plus the type's `Tq`
    /// method-descriptor symbols — per-member data symbols at unique
    /// addresses, immune to the identical-code-folding that can fold many
    /// accessor implementations onto one address and defeat the first source.
    private func vtableAccessorFieldNames(interfaceNameString: String, contextNode: Node?) -> Set<String> {
        var names: Set<String> = []
        let accessorKinds: Set<MethodDescriptorKind> = [.getter, .setter, .modifyCoroutine, .readCoroutine]
        for descriptor in dumped.methodDescriptors where descriptor.flags.kind.map(accessorKinds.contains) ?? false {
            guard let symbols = descriptor.implementationSymbols(in: machO) else { continue }
            for symbol in symbols {
                guard let node = SymbolicDemangler.demangleSymbolReference(for: symbol, in: machO),
                      let variableName = node.first(of: .variable)?.identifier else { continue }
                names.insert(variableName)
            }
        }
        let variableKind: SwiftSymbolIndexStore.MemberKind = .variable(inExtension: false, isStatic: false, isStorage: false)
        let descriptorSymbols = if let contextNode {
            symbolIndexStore.methodDescriptorMemberSymbols(of: variableKind, for: interfaceNameString, node: contextNode, in: machO)
        } else {
            symbolIndexStore.methodDescriptorMemberSymbols(of: variableKind, for: interfaceNameString, in: machO)
        }
        for descriptorSymbol in descriptorSymbols {
            guard let variableName = descriptorSymbol.demangledNode.first(of: .variable)?.identifier else { continue }
            names.insert(variableName)
        }
        return names
    }

    /// Field names for which instance-variable accessor symbols exist at all —
    /// the evidence gate for `final` recovery: a name with no accessor symbol
    /// (stripped symbol table) cannot testify either way and stays unmarked.
    /// `@objc` members are excluded outright: without a vtable descriptor they
    /// dispatch through the ObjC runtime (`@objc dynamic`) — overridable, so
    /// never `final` (same exclusion as the model path in
    /// `TypeDefinition.index`).
    private func storedAccessorFieldNames(interfaceNameString: String, contextNode: Node?) -> Set<String> {
        var names: Set<String> = []
        let variableKind: SwiftSymbolIndexStore.MemberKind = .variable(inExtension: false, isStatic: false, isStorage: false)
        let accessorSymbols = if let contextNode {
            symbolIndexStore.memberSymbols(of: variableKind, for: interfaceNameString, node: contextNode, in: machO)
        } else {
            symbolIndexStore.memberSymbols(of: variableKind, for: interfaceNameString, in: machO)
        }
        for symbol in accessorSymbols {
            // A SE-0400 init accessor is never dispatched, so it testifies
            // to nothing (evolution proposal `init-accessor-recovery`).
            guard !symbol.demangledNode.children.contains(where: { $0.kind == .initAccessor }) else { continue }
            guard let variableName = symbol.demangledNode.first(of: .variable)?.identifier else { continue }
            names.insert(variableName)
        }
        // The thunks of the class's variables only: an `@objc` method may share
        // a property's name (`operationQueue(for:)`) and says nothing of it.
        let accessorThunkSymbols = if let contextNode {
            symbolIndexStore.objcThunkMemberSymbols(of: variableKind, for: interfaceNameString, node: contextNode, in: machO)
        } else {
            symbolIndexStore.objcThunkMemberSymbols(of: variableKind, for: interfaceNameString, in: machO)
        }
        for thunkSymbol in accessorThunkSymbols {
            guard let variableName = thunkSymbol.demangledNode.first(of: .variable)?.identifier else { continue }
            names.remove(variableName)
        }
        // A stripped image keeps no `To` thunk symbol: there the class's ObjC
        // method table is the only witness that a property is `@objc`.
        if !names.isEmpty,
           let qualifiedName = contextNode.flatMap({ NodeTypeNaming.nominalQualifiedName(ofDemangledRoot: $0) }),
           let objcMemberTable = ObjCMembers.table(forSwiftClassQualifiedName: qualifiedName, in: machO) {
            for symbol in accessorSymbols where objcMemberTable.member(forMemberSymbolNamed: symbol.name) != nil {
                guard let variableName = symbol.demangledNode.first(of: .variable)?.identifier else { continue }
                names.remove(variableName)
            }
        }
        return names
    }

    /// The first symbol among `symbols` that is a member OF THIS CLASS and has
    /// not been claimed yet.
    ///
    /// The match is on the member's DIRECT declaration context, not on
    /// `first(of: .class)`: the latter finds the first class node anywhere in
    /// the tree, so a member of a nested type (`GraphHost.Data.graph.modify`)
    /// reports the enclosing class and passes as that class's own member. Under
    /// identical code folding — where this whole function's input is one
    /// address' worth of unrelated folded symbols — that is a wrong name, not
    /// merely a missed one.
    package func validNode(for symbols: Symbols, visitedNodes: borrowing OrderedSet<StructuralNodeReferenceKey> = []) async throws -> NodeReference? {
        // Without sugar: the descriptor of a class in an extension of
        // `Array.Segment` reads as `[A].Segment.…`, a symbol as `Swift.Array.Segment.…`.
        let nameOptions = DemangleOptions.interfaceType.subtracting(.synthesizeSugarOnTypes)
        let currentInterfaceName = try await _name(using: .options(nameOptions)).string
        for symbol in symbols {
            guard let node = SymbolicDemangler.demangleSymbolReference(for: symbol, in: machO),
                  let declarationContextNode = node.declarationContextNode,
                  await declarationContextNode.print(using: nameOptions) == currentInterfaceName,
                  !visitedNodes.contains(StructuralNodeReferenceKey(node)) else { continue }
            return node
        }
        return nil
    }

}
