import MachOSwiftSection
@_spi(Internals) import Demangling
@_spi(Internals) import SwiftSymbols

/// What the export trie says about the descriptor of a type or protocol:
/// the resolution behind the declaration model's `ExportStatus`, kept here
/// for the readers that build no declaration model.
package enum DescriptorExportVerdict: Sendable, Hashable {
    case exported
    case notExported
    case imageHasNoExportInformation
    case symbolNameUnresolvable
    case declarationIsCImported
}

extension DescriptorExportVerdict {
    /// A descriptor in the `__C` or `__C_Synthesized` module is the image's
    /// own copy of a C declaration's (``declarationIsCImported``) and is not
    /// judged; a descriptor whose module cannot be read is judged as usual.
    ///
    /// Leg 3 runs here, where both the name and the descriptor are at hand:
    /// when the first two legs leave the declaration unjudged, a private or
    /// local one is ``notExported``. It is recognized by its name
    /// (`isPrivateOrLocal(_:)`) or by the anonymous context enclosing its
    /// descriptor (`isEnclosedByAnonymousContext(_:in:)`) — the second still
    /// answers in an image that names no anonymous context, where a private
    /// type's name comes out without its discriminator. Leg 1 has already
    /// looked at the descriptor, where the trie would have put a row had the
    /// module exported it.
    package static func resolve(
        descriptor: some ContextDescriptorProtocol,
        nameNode: NodeReference,
        descriptorKind: Node.Kind,
        in machO: some MachOSwiftSectionRepresentableWithCache
    ) -> DescriptorExportVerdict {
        if (try? descriptor.isCImportedContextDescriptor(in: machO.context)) == true {
            return .declarationIsCImported
        }
        let verdict = resolve(
            descriptorOffset: descriptor.offset,
            nameNode: nameNode,
            descriptorKind: descriptorKind,
            in: machO
        )
        guard verdict == .symbolNameUnresolvable,
              isPrivateOrLocal(nameNode) || isEnclosedByAnonymousContext(descriptor, in: machO) else {
            return verdict
        }
        return verdictOnPrivateOrLocalDeclaration(in: machO)
    }

    /// The first two legs, authoritative first; the third is in the
    /// descriptor-taking `resolve` above:
    ///
    /// 1. The symbol actually located AT the descriptor. Every exported
    ///    descriptor has a trie row at its offset, and an unstripped image
    ///    also carries a local symtab row for a non-exported one, so this leg
    ///    answers with the compiler's own spelling of the name — which is
    ///    what makes it authoritative: a type nested in a CONSTRAINED
    ///    extension (`extension Foo where A: P { public struct Nested {} }`)
    ///    mangles only the extension's own requirements into its context,
    ///    while the model's name node carries the full signature, so a
    ///    remangled name misses the trie and would drop an exported type.
    /// 2. Only when no symbol sits at the descriptor (a stripped image's
    ///    non-exported type): the remangled descriptor name against the trie,
    ///    which is complete even when the symtab is not. Refused for a name
    ///    involving a constrained extension — exactly the shape leg 1 exists
    ///    for. An unconstrained one (`extension NSView { struct Nested {} }`,
    ///    the shape of every Swift type nested in an Objective-C class)
    ///    spells as the compiler does, and is remangled.
    private static func resolve(
        descriptorOffset: Int,
        nameNode: NodeReference,
        descriptorKind: Node.Kind,
        in machO: some MachOSwiftSectionRepresentableWithCache
    ) -> DescriptorExportVerdict {
        let symbolIndexStore = SwiftSymbolIndexStore.shared
        if let symbolsAtDescriptor = symbolIndexStore.symbols(for: descriptorOffset, in: machO),
           let descriptorSymbol = symbolsAtDescriptor.first(where: { $0.name.isSwiftSymbol && $0.name.hasSuffix(descriptorKind == .protocolDescriptor ? "Mp" : "Mn") }) {
            return DescriptorExportVerdict(trieVerdict: symbolIndexStore.isExported(name: descriptorSymbol.name, in: machO))
        }
        guard let symbolName = descriptorSymbolName(for: nameNode, descriptorKind: descriptorKind) else {
            return .symbolNameUnresolvable
        }
        return DescriptorExportVerdict(trieVerdict: symbolIndexStore.isExported(name: symbolName, in: machO))
    }

    /// Leg 3's verdict on a private or local declaration with no symbol of
    /// its own to judge by: ``notExported`` in an image that has export
    /// information, ``imageHasNoExportInformation`` in one that has none.
    package static func verdictOnPrivateOrLocalDeclaration(in machO: some MachOSwiftSectionRepresentableWithCache) -> DescriptorExportVerdict {
        SwiftSymbolIndexStore.shared.hasExportInformation(in: machO) ? .notExported : .imageHasNoExportInformation
    }

    /// Whether an anonymous context encloses the descriptor. The compiler
    /// puts one around a private or fileprivate declaration and around the
    /// function declaring a local one, so this reads leg 3's fact from the
    /// binary's own structure — and still reads it where no symbol names
    /// the anonymous context and the declaration's name comes out without
    /// its private discriminator.
    private static func isEnclosedByAnonymousContext(
        _ descriptor: some ContextDescriptorProtocol,
        in machO: some MachOSwiftSectionRepresentableWithCache
    ) -> Bool {
        var parent = try? descriptor.parent(in: machO.context)
        var walkedParentCount = 0
        while let parentDescriptor = parent?.resolved {
            // A chain no compiler emits leads back into itself.
            walkedParentCount += 1
            guard walkedParentCount <= ContextDescriptorParentChain.maximumLength else { return false }
            if parentDescriptor.isAnonymous {
                return true
            }
            parent = try? parentDescriptor.parent(in: machO.context)
        }
        return false
    }

    /// `nil` — the store's "this image has no export information" answer — is
    /// the only way ``imageHasNoExportInformation`` is produced.
    private init(trieVerdict: Bool?) {
        switch trieVerdict {
        case true: self = .exported
        case false: self = .notExported
        case nil: self = .imageHasNoExportInformation
        }
    }

    /// Remangles a name node into the symbol name of its `descriptorKind`
    /// descriptor (`_$s<context>Mn` / `_$s<context>Mp`), or `nil` when the
    /// spelling cannot be trusted. The name node may arrive wrapped in a
    /// `.type` envelope, and a specialized definition's name is a
    /// bound-generic node (`Box<Int>`) — the descriptor belongs to the
    /// unbound nominal, so both wrappers are peeled first. A name involving
    /// a constrained `.extension` node — one carrying a generic signature —
    /// is refused (see leg 2 above). The remangling walks a transient tree
    /// materialized from the reference; nothing is interned or cached.
    package static func descriptorSymbolName(for node: NodeReference, descriptorKind: Node.Kind) -> String? {
        var contextNode = node.materialize()
        if contextNode.kind == .type, let wrappedNode = contextNode.children.first {
            contextNode = wrappedNode
        }
        switch contextNode.kind {
        case .boundGenericStructure, .boundGenericClass, .boundGenericEnum, .boundGenericProtocol, .boundGenericOtherNominalType, .boundGenericTypeAlias:
            guard var nominalNode = contextNode.children.first else { return nil }
            if nominalNode.kind == .type, let wrappedNode = nominalNode.children.first {
                nominalNode = wrappedNode
            }
            contextNode = nominalNode
        default:
            break
        }
        guard !containsConstrainedExtensionContext(contextNode) else { return nil }
        let descriptorNode = Node.createTransient(kind: descriptorKind, children: [contextNode])
        let globalNode = Node.createTransient(kind: .global, children: [descriptorNode])
        return try? mangleAsString(globalNode)
    }

    /// An extension node's children are the extending module, the extended
    /// type and — only when the extension is constrained — its generic
    /// signature.
    private static func containsConstrainedExtensionContext(_ node: Node) -> Bool {
        if node.kind == .extension, node.children.contains(where: { $0.kind == .dependentGenericSignature }) {
            return true
        }
        return node.children.contains { containsConstrainedExtensionContext($0) }
    }

    /// Whether the declaration a name node names is private, fileprivate or
    /// local — itself, or any declaration it is nested in. The compiler gives
    /// every one of them a non-public linkage, so none is in an export trie.
    /// The exception, a module built with `-enable-private-imports`, exports
    /// its private descriptors, and leg 1 finds those first.
    ///
    /// Only the declaration's context chain is read: its own name, the types
    /// it is nested in, an extension's extended type, and an anonymous
    /// context or a function, closure or accessor declaring a local type.
    /// Generic arguments, an extension's requirements and a function's
    /// signature are not — a specialized `Box<Private>` is exactly as
    /// exported as `Box`. A node of a shape not handled here reads as
    /// neither, which leaves the declaration unjudged.
    package static func isPrivateOrLocal(_ nameNode: NodeReference) -> Bool {
        var currentNode = nameNode
        while true {
            let children = currentNode.children
            switch currentNode.kind {
            case .type,
                 .boundGenericStructure, .boundGenericClass, .boundGenericEnum, .boundGenericProtocol, .boundGenericOtherNominalType, .boundGenericTypeAlias:
                guard let wrappedNode = children.first else { return false }
                currentNode = wrappedNode
            case .extension:
                // The module, then the extended type.
                guard children.count > 1 else { return false }
                currentNode = children[1]
            case .structure, .class, .enum, .protocol, .typeAlias, .otherNominalType:
                // The context, then the declared name.
                guard children.count > 1 else { return false }
                if children[1].kind == .privateDeclName || children[1].kind == .localDeclName {
                    return true
                }
                currentNode = children[0]
            case .anonymousContext, .function, .explicitClosure, .implicitClosure, .variable, .subscript, .getter, .setter, .constructor, .allocator:
                // Only a local type, or a private one whose context the
                // binary does not name, is declared in one of these.
                return true
            default:
                return false
            }
        }
    }
}
