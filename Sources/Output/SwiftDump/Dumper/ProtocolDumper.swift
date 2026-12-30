import Foundation
import MachOKit
import MachOSwiftSection
import Semantic
import SwiftSectionUtilities
import Demangling
import OrderedCollections
@_spi(Internals) import SwiftSymbols
@_spi(Internals) import SwiftInspection
import SwiftDeclarationRendering

package struct ProtocolDumper<MachO: MachOFieldLayoutRenderable>: NamedDumper {
    package let dumped: MachOSwiftSection.`Protocol`

    package let configuration: DumperConfiguration

    package let machO: MachO

    package init(_ dumped: MachOSwiftSection.`Protocol`, using configuration: DumperConfiguration, in machO: MachO) {
        self.dumped = dumped
        self.configuration = configuration
        self.machO = machO
    }

    private var demangleResolver: DemangleResolver {
        configuration.demangleResolver
    }

    package var declaration: SemanticString {
        get async throws {
            Keyword(.protocol)

            Space()

            try await name

            if dumped.numberOfRequirementsInSignature > 0 {
                var requirementInSignatures = dumped.requirementInSignatures
                for (offset, requirement) in requirementInSignatures.extract(where: \.isProtocolInherited).offsetEnumerated() {
                    if offset.isStart {
                        Standard(":")
                    } else {
                        Standard(",")
                    }
                    Space()
                    try await requirement.descriptor.dumpContent(resolver: demangleResolver, in: machO.context)
                }
                if !requirementInSignatures.isEmpty {
                    Space()
                    Keyword(.where)
                    Space()

                    for (offset, requirement) in requirementInSignatures.offsetEnumerated() {
                        try await requirement.descriptor.dumpProtocolRequirement(resolver: demangleResolver, in: machO.context)
                        if !offset.isEnd {
                            Standard(",")
                            Space()
                        }
                    }
                }
            }
        }
    }

    /// The `associatedtype` lines. `: ~Swift.Copyable` follows a name the
    /// image's extensions of the protocol prove suppressible (SE-0503) — the
    /// binary records the declaration nowhere else, so a name without such
    /// an extension prints bare even when it is suppressible.
    @SemanticStringBuilder
    package var associatedTypes: SemanticString {
        get async throws {
            let associatedTypes = try dumped.descriptor.associatedTypes(in: machO.context)

            if !associatedTypes.isEmpty {
                let suppressedInvertibleProtocolsByAssociatedTypeName = SuppressedAssociatedTypeInference.suppressedInvertibleProtocolsByAssociatedTypeName(of: dumped.descriptor, in: machO)
                for (offset, associatedType) in associatedTypes.offsetEnumerated() {
                    BreakLine()
                    Indent(level: configuration.indentation)
                    Keyword(.associatedtype)
                    Space()
                    TypeDeclaration(kind: .other, associatedType)
                    if let suppressedInvertibleProtocols = suppressedInvertibleProtocolsByAssociatedTypeName[associatedType] {
                        try await suppressedInvertibleProtocols.dumpInvertedProtocolsInheritance(resolver: demangleResolver)
                    }
                    if offset.isEnd {
                        BreakLine()
                    }
                }
            }
        }
    }

    package var body: SemanticString {
        get async throws {
            // The name whose private declarations the protocol's source-file
            // comment names, and its default implementations' leave out
            // (evolution proposal `private-declaration-source-files`).
            let contextNodes: [Node] = (try? SymbolicDemangler.demangleContext(for: .protocol(dumped.descriptor), in: machO.context)).map { [$0] } ?? []

            configuration.privateDeclarationSourceFileComments(for: contextNodes, indentationLevel: 0)

            if configuration.printAccessLevel, let contextNode = contextNodes.first, let recovery = AccessLevelRecovery(in: machO) {
                let nameNode = InternedNodeReferenceCache.shared.reference(interning: contextNode, in: machO)
                let verdict = DescriptorExportVerdict.resolve(descriptor: dumped.descriptor, nameNode: nameNode, descriptorKind: .protocolDescriptor, in: machO)
                if let answer = recovery.accessLevel(of: dumped.descriptor, named: nameNode, verdict: verdict, in: machO) {
                    configuration.accessLevelComment(answer, indentationLevel: 0)
                }
            }

            try await declaration

            Space()

            Standard("{")

            // Without them the protocol must not look like one that requires
            // nothing (evolution proposal `legacy-swift-metadata`).
            if !machO.recordsProtocolRequirements {
                BreakLine()
                Indent(level: configuration.indentation)
                configuration.comment(.unrecordedProtocolRequirements, as: .note)
                BreakLine()
            }

            try await associatedTypes

            var defaultImplementations: OrderedSet<StructuralNodeReferenceKey> = []

            for (offset, requirement) in dumped.requirements.offsetEnumerated() {
                BreakLine()
                Indent(level: configuration.indentation)
                if let symbols = machO.symbols(offset: requirement.offset), let validNode = try await validNode(for: symbols) {
                    try await demangleResolver.resolve(for: validNode)
                } else {
                    InlineComment("[Stripped Symbol]")
                }

                if let symbols = requirement.defaultImplementationSymbols(in: machO), let defaultImplementation = try await validNode(for: symbols, visitedNode: defaultImplementations) {
                    _ = defaultImplementations.append(StructuralNodeReferenceKey(defaultImplementation))
                }

                if offset.isEnd {
                    BreakLine()
                }
            }

            for (offset, defaultImplementation) in defaultImplementations.offsetEnumerated() {
                if offset.isStart {
                    BreakLine()
                    Indent(level: configuration.indentation)
                    InlineComment("[Default Implementation]")
                }

                BreakLine()
                configuration.privateDeclarationSourceFileComments(for: [defaultImplementation.reference], enclosedBy: contextNodes, indentationLevel: configuration.indentation)
                Indent(level: configuration.indentation)
                try await demangleResolver.resolve(for: defaultImplementation.reference)

                if offset.isEnd {
                    BreakLine()
                }
            }
            Standard("}")
        }
    }

    package var name: SemanticString {
        get async throws {
            try await _name(using: demangleResolver)
        }
    }

    @SemanticStringBuilder
    private func _name(using resolver: DemangleResolver) async throws -> SemanticString {
        try await dumped.dumpedName(using: resolver, configuration: configuration, in: machO.context)
    }

    /// The first symbol among `symbols` mentioning THIS protocol and not yet
    /// claimed.
    ///
    /// Deliberately NOT narrowed to the declaration-context match
    /// `ClassDumper.validNode` uses. A protocol's symbols are not only members:
    /// `base conformance descriptor for P: Q` and the other requirement
    /// descriptors carry no entity node at all, so a context-based match drops
    /// them outright (measured: 1033 lines of SwiftUICore's protocol output
    /// degraded to `[Stripped Symbol]`). Protocol-side attribution needs its
    /// own evidence model and is out of scope for the vtable-attribution
    /// proposal — the folding ambiguity documented there applies here too.
    ///
    /// Answered from the index's grouping of the address by protocol, built
    /// once per address (evolution proposal `faster-lazy-definition-indexing`);
    /// `symbols` is what the index listed at its offset.
    private func validNode(for symbols: Symbols, visitedNode: borrowing OrderedSet<StructuralNodeReferenceKey> = []) async throws -> NodeReference? {
        let currentInterfaceName = try await _name(using: .options(.interfaceType)).string
        for candidate in SwiftSymbolIndexStore.shared.symbols(for: symbols.offset, ownedBy: currentInterfaceName, ownerKind: .protocol, printedWith: .interfaceType, in: machO) {
            if !visitedNode.contains(StructuralNodeReferenceKey(candidate.demangledNode)) {
                return candidate.demangledNode
            }
        }
        return nil
    }
}

