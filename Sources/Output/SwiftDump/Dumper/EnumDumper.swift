import Foundation
import MachOKit
import MachOSwiftSection
import Semantic
import SwiftSectionUtilities
import MemberwiseInit
import Demangling
import Dependencies
@_spi(Internals) import SwiftSymbols
@_spi(Internals) import SwiftInspection
import SwiftDeclarationRendering

package struct EnumDumper<MachO: MachOFieldLayoutRenderable>: TypedDumper {
    package typealias Dumped = Enum

    package typealias Metadata = EnumMetadata

    package let dumped: Enum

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

    package var declaration: SemanticString {
        get async throws {
            Keyword(.enum)

            Space()

            try await name

            // Skip the generic-signature clause when `name` already
            // rendered the bound generic form (see StructDumper for the
            // matching reasoning).
            let isBound = boundDumpedMetatype() != nil
            if !isBound, let genericContext = dumped.genericContext {
                let depthLayout = GenericParameterDepthLayout.make(for: genericContext, ownedBy: .type(.enum(dumped.descriptor)), in: machO.context)
                try await genericContext.dumpGenericSignature(resolver: demangleResolver, depthLayout: depthLayout, in: machO.context) {
                    if let invertibleProtocolSet = dumped.invertibleProtocolSet, invertibleProtocolSet.hasInvertedProtocols {
                        try await invertibleProtocolSet.dumpInvertedProtocolsInheritance(resolver: demangleResolver)
                    }
                }
            } else if let invertibleProtocolSet = dumped.invertibleProtocolSet, invertibleProtocolSet.hasInvertedProtocols {
                try await invertibleProtocolSet.dumpInvertedProtocolsInheritance(resolver: demangleResolver)
            }
        }
    }

    package var fields: SemanticString {
        get async throws {
            // Enum layout strategy / spare-bit / per-case type-layout comments are
            // rendered by the shared `FieldLayoutRenderer` in
            // `SwiftDeclarationRendering` (single source with `SwiftPrinting`).
            // Unlike struct/class field offsets, the enum layout always resolves
            // the enum's own metadata through its accessor, so the renderer keeps
            // its default `autoResolveAccessorMetadata` behaviour.
            let fieldLayoutRenderer = FieldLayoutRenderer(
                type: .enum(dumped),
                metadata: try? metadataContext?.resolvedMetadataWrapper(),
                machO: machO,
                configuration: configuration
            )
            let enumLayout = await fieldLayoutRenderer.enumLayout

            await fieldLayoutRenderer.enumPrefixComments(enumLayout: enumLayout)

            // A payload's type may be recorded nowhere (evolution proposal
            // `legacy-swift-metadata`). The cases with one come first.
            let mayLackFieldTypes = machO.mayLackFieldTypes

            for (offset, fieldRecord) in try dumped.descriptor.fieldDescriptor(in: machO.context).records(in: machO.context).offsetEnumerated() {
                BreakLine()

                let mangledTypeName = try fieldRecord.mangledTypeName(in: machO.context)

                try await fieldLayoutRenderer.enumCaseComments(forCaseAtIndex: offset.index, mangledTypeName: mangledTypeName, enumLayout: enumLayout)

                Indent(level: configuration.indentation)

                let caseName = try fieldRecord.fieldName(in: machO.context)
                if caseName.isEmpty {
                    // Swift 6.4: an element unavailable at run time keeps its
                    // tag, but the compiler emits neither its name nor its
                    // payload type. Say so rather than print a nameless `case`;
                    // mirrors `printThrowingEnumCase`.
                    Comment(FieldRecordRendering.namelessEnumCaseComment)
                } else {
                    if fieldRecord.flags.contains(.isIndirectCase) {
                        Keyword(.indirect)
                        Space()
                        Keyword(.case)
                        Space()
                    } else {
                        Keyword(.case)
                        Space()
                    }

                    MemberDeclaration(caseName)

                    if !mangledTypeName.isEmpty {
                        let node = try fieldDemangledTypeNode(for: mangledTypeName)
                        let demangledName = try await demangleResolver.resolve(for: node)
                        // A payload node the resolver renders as an empty string
                        // (an uncovered `Node.Kind`) degrades to the bare case —
                        // `case name()` is not valid Swift. Mirrors
                        // `printThrowingEnumCase` so both paths spell the same.
                        if !demangledName.string.isEmpty {
                            if node.firstChild?.isKind(of: .tuple) ?? false {
                                demangledName
                            } else {
                                Standard("(")
                                demangledName
                                Standard(")")
                            }
                        }
                    } else if mayLackFieldTypes, offset.index < dumped.descriptor.numberOfPayloadCases {
                        // Mirrors `printThrowingEnumCase` as well.
                        Standard("(")
                        configuration.comment(.unrecordedType, as: .note)
                        Standard(")")
                    }
                }

                if offset.isEnd {
                    BreakLine()
                }
            }
        }
    }

    package var body: SemanticString {
        get async throws {
            // Same-named private types share the stripped name bucket; the
            // context node picks this type's own sub-bucket (issue #115).
            // A context that cannot be demangled falls back to the name-only
            // (merged) lookup rather than dropping members. It is also the
            // name whose private declarations the type's source-file comment
            // names, and its members' leave out (evolution proposal
            // `private-declaration-source-files`).
            let contextNode = try? SymbolicDemangler.demangleContext(for: .type(.enum(dumped.descriptor)), in: machO.context)
            let contextNodes: [Node] = contextNode.map { [$0] } ?? []

            unrecordedEnclosingDeclarationComment(ofTypeNamed: contextNode)

            configuration.privateDeclarationSourceFileComments(for: contextNodes, indentationLevel: 0)

            let interfaceNameString = try await interfaceName.string
            let accessLevels = DumpedTypeAccessLevels(of: dumped.descriptor, named: contextNode, interfaceName: interfaceNameString, configuration: configuration, in: machO)
            accessLevels?.typeComment(using: configuration)

            try await declaration

            Space()

            Standard("{")

            try await fields

            for kind in SwiftSymbolIndexStore.MemberKind.allCases {
                let memberSymbols = if let contextNode {
                    symbolIndexStore.memberSymbols(of: kind, for: interfaceNameString, node: contextNode, in: machO)
                } else {
                    symbolIndexStore.memberSymbols(of: kind, for: interfaceNameString, in: machO)
                }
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

                    if configuration.printExportStatus, symbolIndexStore.isExportedIncludingDerivedSymbols(name: symbol.name, in: machO) == false {
                        configuration.exportStatusComment()
                    }

                    accessLevels?.memberComment(forSymbolNamed: symbol.name, node: symbol.demangledNode, using: configuration)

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
}
