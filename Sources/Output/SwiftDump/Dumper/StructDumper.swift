import Foundation
import MachOKit
import MachOSwiftSection
import Semantic
import SwiftSectionUtilities
import Dependencies
import Demangling
@_spi(Internals) import SwiftSymbols
@_spi(Internals) import SwiftInspection
import SwiftDeclarationRendering

package struct StructDumper<MachO: MachOFieldLayoutRenderable>: TypedDumper {
    package typealias Dumped = Struct

    package typealias Metadata = StructMetadata

    package let dumped: Struct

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
            Keyword(.struct)

            Space()

            try await name

            // When the dumper is rendering a specialized type (`Foo<Int>`),
            // the bound name printed by `name` already carries the concrete
            // type arguments; emitting the generic-signature clause again
            // would produce `Foo<Int><A: Hashable>`. Skip the clause in
            // that case and only keep the invertible-protocol marker, which
            // is orthogonal to substitution.
            let isBound = boundDumpedMetatype() != nil
            if !isBound, let genericContext = dumped.genericContext {
                let depthLayout = GenericParameterDepthLayout.make(for: genericContext, ownedBy: .type(.struct(dumped.descriptor)), in: machO.context)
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

    /// For the fields, which are printed on their own too.
    private func accessLevels() async throws -> DumpedTypeAccessLevels? {
        guard configuration.printAccessLevel else { return nil }
        let contextNode = try? SymbolicDemangler.demangleContext(for: .type(.struct(dumped.descriptor)), in: machO.context)
        return accessLevels(named: contextNode, interfaceName: try await interfaceName.string)
    }

    private func accessLevels(named contextNode: Node?, interfaceName: String) -> DumpedTypeAccessLevels? {
        DumpedTypeAccessLevels(of: dumped.descriptor, named: contextNode, interfaceName: interfaceName, configuration: configuration, in: machO)
    }

    package var fields: SemanticString {
        get async throws {
            // Per-field metadata comments (offset / type layout / expanded
            // offsets) are rendered by the shared `FieldLayoutRenderer` in
            // `SwiftDeclarationRendering` — the single source also used by
            // `SwiftPrinting`. `autoResolveAccessorMetadata: false` preserves the
            // bare-dumper contract: a `nil` `metadataContext` emits no offsets.
            let fieldLayoutRenderer = FieldLayoutRenderer(
                type: .struct(dumped),
                metadata: try? metadataContext?.resolvedMetadataWrapper(),
                machO: machO,
                configuration: configuration,
                autoResolveAccessorMetadata: false
            )
            let fieldOffsets = fieldLayoutRenderer.fieldOffsets
            let accessLevels = try await accessLevels()
            for (offset, fieldRecord) in try dumped.descriptor.fieldDescriptor(in: machO.context).records(in: machO.context).offsetEnumerated() {
                BreakLine()

                let mangledTypeName = try fieldRecord.mangledTypeName(in: machO.context)

                try await fieldLayoutRenderer.storedFieldComments(forFieldAtIndex: offset.index, mangledTypeName: mangledTypeName, fieldOffsets: fieldOffsets)

                if !fieldRecord.flags.contains(.isArtificial) {
                    accessLevels?.fieldComments(forFieldNamed: try fieldRecord.fieldName(in: machO.context).stripLazyPrefix, isVariable: fieldRecord.flags.contains(.isVariadic), using: configuration)
                }

                // dump shows what the record says, so a `@_rawLayout(like:)`
                // struct's artificial `_rawLayout` record (Swift 6.4) still
                // renders — behind a comment saying it is not a stored property.
                if FieldRecordRendering.isRawLayoutStorageRecord(name: try fieldRecord.fieldName(in: machO.context), isArtificial: fieldRecord.flags.contains(.isArtificial)) {
                    Indent(level: configuration.indentation)
                    Comment(FieldRecordRendering.artificialRawLayoutRecordComment)
                    BreakLine()
                }

                Indent(level: configuration.indentation)

                let demangledTypeNode = try fieldDemangledTypeNode(for: mangledTypeName)

                let fieldName = try fieldRecord.fieldName(in: machO.context)

                fieldDeclarationKeywords(for: fieldRecord, typeNode: demangledTypeNode, fieldName: fieldName)

                MemberDeclaration(fieldName.stripLazyPrefix)
                Standard(":")
                Space()
                try await demangleResolver.modify {
                    if case .options(let demangleOptions) = $0 {
                        return .options(demangleOptions.union(.removeReferenceStoragePrefix))
                    } else {
                        return $0
                    }
                }
                .resolve(for: demangledTypeNode)

                if offset.isEnd {
                    BreakLine()
                }
            }
        }
    }

    package var body: SemanticString {
        get async throws {
            // The interface-printed name strips private discriminators, so
            // same-named private types from different files share one name
            // bucket; the context node picks this type's own sub-bucket
            // (issue #115). A context that cannot be demangled falls back to
            // the name-only (merged) lookup rather than dropping members. It
            // is also the name whose private declarations the type's
            // source-file comment names, and its members' leave out
            // (evolution proposal `private-declaration-source-files`).
            let contextNode = try? SymbolicDemangler.demangleContext(for: .type(.struct(dumped.descriptor)), in: machO.context)
            let contextNodes: [Node] = contextNode.map { [$0] } ?? []

            configuration.privateDeclarationSourceFileComments(for: contextNodes, indentationLevel: 0)

            let interfaceNameString = try await interfaceName.string
            let accessLevels = accessLevels(named: contextNode, interfaceName: interfaceNameString)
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

                    initAccessorFieldsComment(for: symbol)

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
            // For a specialized dumper, prefer the bound generic node
            // (e.g. `Foo<Int>`) so the rendered declaration carries the
            // concrete type arguments. `resolveBoundDumpedTypeName` keeps
            // the outer head as a `.declaration` while leaving the type
            // arguments inside `<...>` with regular `.name` styling — the
            // same semantics every other type reference in the dump uses.
            // The interface-form name used for symbol-index lookups stays
            // on the unbound path below.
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

extension TypedDumper {}

extension FieldRecordFlags {}
