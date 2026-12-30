@_spi(Internals) import Demangling

/// Extracts a stable, generic-argument-free fully-qualified type name from a
/// demangled type `Node`, e.g. `"Swift.Array"`, `"MyModule.Outer.Inner"`.
///
/// The same extraction is used both to index a type descriptor (from its
/// demangled mangled-name) and to look a field type up against that index, so
/// the two sides always agree on key format.
package enum NodeTypeNaming {
    /// The broad nominal category of a type node, used to pick a layout path.
    package enum NominalCategory {
        case structure
        case `enum`
        case `class`
    }

    /// Strips `.type` wrappers and `boundGeneric*` shells down to the
    /// underlying `.structure` / `.enum` / `.class` node, or `nil` if the node
    /// is not a nominal type.
    ///
    /// A `.typeAlias` counts as nominal here: it is how manglings spell a C
    /// typedef the importer promoted to its own nominal type (`__C.CMTime`,
    /// `__C.NSDecimal`, the CF class `__C.CGColorRef`), and such a type has a
    /// descriptor of its own to index and look up like any other (evolution
    /// proposal `type-import-info-identity`). Its layout category is decided
    /// by that descriptor's kind, never by the node.
    package static func unwrappedNominal(of node: Node) -> Node? {
        switch node.kind {
        case .type:
            return node.firstChild.flatMap(unwrappedNominal)
        case .boundGenericStructure, .boundGenericEnum, .boundGenericClass:
            return node.firstChild.flatMap(unwrappedNominal)
        case .structure, .enum, .class, .typeAlias:
            return node
        default:
            return nil
        }
    }

    /// The nominal category of a (possibly wrapped) type node.
    package static func nominalCategory(of node: Node) -> NominalCategory? {
        guard let nominal = unwrappedNominal(of: node) else { return nil }
        switch nominal.kind {
        case .structure: return .structure
        case .enum: return .enum
        case .class: return .class
        default: return nil
        }
    }

    /// The fully-qualified name of a (possibly wrapped) nominal type node, or
    /// `nil` if the node is not nominal. A private declaration is named by
    /// its local name alone.
    package static func nominalQualifiedName(of node: Node) -> String? {
        nominalQualifiedName(of: node, distinguishesPrivateDeclarations: false)
    }

    /// `nominalQualifiedName(of:)`, keeping — when
    /// `distinguishesPrivateDeclarations` — the discriminator a private
    /// declaration's mangling carries (`(Storage in _0F2B…)`), so that two
    /// files' same-named private types get two names. Turn it on only where
    /// both sides of a lookup demangle descriptors: a class's runtime name
    /// spells the discriminator where a stripped image's descriptor no
    /// longer can.
    package static func nominalQualifiedName(of node: Node, distinguishesPrivateDeclarations: Bool) -> String? {
        guard let nominal = unwrappedNominal(of: node) else { return nil }
        return qualifiedName(ofNominal: nominal, distinguishesPrivateDeclarations: distinguishesPrivateDeclarations)
    }

    /// The fully-qualified name of a protocol reference node (`.protocol`),
    /// stripping any `.type` wrapper — e.g. `"SwiftFixture.Protocols.Foo"`.
    /// Used to key the per-image protocol class-constraint index and to look a
    /// protocol up from an existential's component list, sharing the same
    /// `qualifiedName(ofNominal:)` formatting as the type side so the two agree.
    package static func protocolQualifiedName(of node: Node) -> String? {
        protocolQualifiedName(of: node, distinguishesPrivateDeclarations: false)
    }

    /// `protocolQualifiedName(of:)`, keeping a private protocol's
    /// discriminator when `distinguishesPrivateDeclarations`.
    package static func protocolQualifiedName(of node: Node, distinguishesPrivateDeclarations: Bool) -> String? {
        let unwrapped = (node.kind == .type ? node.firstChild : node) ?? node
        guard unwrapped.kind == .protocol else { return nil }
        return qualifiedName(ofNominal: unwrapped, distinguishesPrivateDeclarations: distinguishesPrivateDeclarations)
    }

    /// The fully-qualified name of a declared nominal-or-protocol node. Lets the
    /// per-image index treat a protocol context the same way as a type context.
    package static func declaredQualifiedName(of node: Node) -> String? {
        declaredQualifiedName(of: node, distinguishesPrivateDeclarations: false)
    }

    /// `declaredQualifiedName(of:)`, keeping a private declaration's
    /// discriminator when `distinguishesPrivateDeclarations`.
    package static func declaredQualifiedName(of node: Node, distinguishesPrivateDeclarations: Bool) -> String? {
        nominalQualifiedName(of: node, distinguishesPrivateDeclarations: distinguishesPrivateDeclarations)
            ?? protocolQualifiedName(of: node, distinguishesPrivateDeclarations: distinguishesPrivateDeclarations)
    }

    /// The bare name of an Objective-C class node (a `.class` whose module is
    /// the synthetic `__C` Clang-importer module), e.g. `"NSObject"` for
    /// `__C.NSObject`, or `nil` if the node is not an imported ObjC class.
    ///
    /// An ObjC ancestor has no Swift type descriptor, so the resolver routes it
    /// to the ObjC class index rather than `resolveType` — and routes it *first*,
    /// because a Swift-side lookup of an ObjC name is a guaranteed miss that
    /// would needlessly fold the entire dependency closure.
    package static func objCClassBareName(of node: Node) -> String? {
        guard let nominal = unwrappedNominal(of: node), nominal.kind == .class else { return nil }
        guard
            let context = nominal.firstChild,
            context.kind == .module,
            context.text == objcModule
        else { return nil }
        return nominal.identifier
    }

    /// The bare name of an imported Objective-C protocol node (a `.protocol`
    /// whose module is the synthetic `__C` Clang-importer module), e.g.
    /// `"NSCopying"`, or `nil` if the node is not an imported ObjC protocol.
    ///
    /// An ObjC protocol has no Swift protocol descriptor (`__swift5_protos`), so
    /// an existential routes it through this check instead of the Swift
    /// class-constraint index: an ObjC protocol is always class-bound and carries
    /// no Swift witness table.
    package static func objCProtocolBareName(of node: Node) -> String? {
        let unwrapped = (node.kind == .type ? node.firstChild : node) ?? node
        guard unwrapped.kind == .protocol else { return nil }
        guard
            let context = unwrapped.firstChild,
            context.kind == .module,
            context.text == objcModule
        else { return nil }
        return unwrapped.identifier
    }

    /// `nominalQualifiedName(of:)` over a demangled ROOT: a symbol or context
    /// demangles to a `.global` wrapping the entity, and a bare `.type` /
    /// nominal node passes straight through.
    package static func nominalQualifiedName(ofDemangledRoot root: Node) -> String? {
        if root.kind == .global {
            guard let nominal = root.first(of: .class) ?? root.first(of: .structure) ?? root.first(of: .enum) else { return nil }
            return nominalQualifiedName(of: nominal)
        }
        return nominalQualifiedName(of: root)
    }

    /// Demangles a Swift class's ObjC runtime name (`_TtC7SwiftUI3Foo`, incl.
    /// private-discriminator forms, or the `$s…` spelling a nested or generic
    /// context gets) to the qualified-name key. Plain ObjC class names (no
    /// mangling prefix) return `nil` without invoking the demangler.
    ///
    /// Transient demangle: only the qualified-name string survives this
    /// call, so the tree must not be interned into the global `NodeCache`.
    package static func swiftClassQualifiedName(fromRuntimeName runtimeName: String) -> String? {
        swiftClassNode(fromRuntimeName: runtimeName).flatMap(nominalQualifiedName(of:))
    }

    /// The bare `Class` node a Swift class's ObjC-side name spells: its
    /// runtime name (`_TtC7SwiftUI3Foo`, or the `$s…` spelling a nested or
    /// generic context gets), or — what a file's category on another
    /// image's Swift class is bound to — its class metadata symbol
    /// (`_$s7SwiftUI3FooCN`, `_$S…` from a Swift 4.2 compiler, `__T0…CN` from
    /// a 4.0 one and `__TMC…` from one of Swift 3). `nil` for a plain ObjC
    /// class name, without invoking the demangler. The tree is transient.
    package static func swiftClassNode(fromRuntimeName runtimeName: String) -> Node? {
        // The demangler knows these two without the underscore a file has in
        // front of every symbol.
        let isOldClassSymbol = runtimeName.hasPrefix("__TMC") || runtimeName.hasPrefix("__T0") && runtimeName.hasSuffix("CN")
        guard isOldClassSymbol || runtimeName.hasPrefix("_Tt") || runtimeName.isSwiftSymbol else { return nil }
        // The demangler wraps the result in `.global`; the callers want the
        // bare nominal class node (the same shape
        // `SymbolicDemangler.demangleContext` produces on the descriptor side).
        return (try? demangleAsNodeTransient(isOldClassSymbol ? String(runtimeName.dropFirst()) : runtimeName))?.first(of: .class)
    }

    private static func qualifiedName(ofNominal node: Node, distinguishesPrivateDeclarations: Bool) -> String? {
        guard let identifier = declaredName(of: node, distinguishesPrivateDeclarations: distinguishesPrivateDeclarations) else { return nil }
        guard let context = node.firstChild else { return identifier }
        if node.children.at(1)?.kind == .localDeclName {
            // A type declared in a function or closure body, keyed under that
            // function or closure as the compiler spells it — nothing else
            // shares it. Under its bare name, which is all the context rules
            // below make of it, two methods' same-named types shared one key
            // (evolution proposal `local-type-context-names`).
            return context.print(using: .interfaceTypeBuilderOnly) + "." + identifier
        }
        if let contextName = contextQualifiedName(of: context, distinguishesPrivateDeclarations: distinguishesPrivateDeclarations) {
            return contextName + "." + identifier
        }
        return identifier
    }

    /// The declared name of a nominal node: its identifier, or the printed
    /// form of an importer-synthesized related entity's name
    /// (`related decl 'e' for CKErrorCode`). `Node.identifier` would fall
    /// back to the first identifier it finds in the tree, which for a
    /// `relatedEntityDeclName` is the entity tag — and every synthesized
    /// error struct shares the tag `e`, so keying on it would collide.
    private static func declaredName(of node: Node, distinguishesPrivateDeclarations: Bool) -> String? {
        if let nameNode = node.children.at(1), nameNode.kind == .relatedEntityDeclName {
            guard let entityTag = nameNode.children.first?.text, let entityName = nameNode.children.at(1)?.text else { return nil }
            return "related decl '\(entityTag)' for \(entityName)"
        }
        if let nameNode = node.children.at(1), nameNode.kind == .localDeclName {
            // `Visitor #1`: two same-named types of one body differ by the
            // ordinal alone.
            guard let localName = nameNode.children.at(1)?.text, let ordinal = nameNode.children.first?.index else { return nil }
            return "\(localName) #\(ordinal + 1)"
        }
        if let nameNode = node.children.at(1), nameNode.kind == .privateDeclName,
           let discriminator = nameNode.children.first?.text, discriminator.hasPrefix("$"),
           let localName = nameNode.children.at(1)?.text {
            // A local type no source names (`LocalTypeNaming.positionBased`):
            // its address is what keeps it apart from the others of its name.
            return "(\(localName) in \(discriminator))"
        }
        if distinguishesPrivateDeclarations, let nameNode = node.children.at(1), nameNode.kind == .privateDeclName,
           let discriminator = nameNode.children.first?.text,
           let localName = nameNode.children.at(1)?.text {
            return "(\(localName) in \(discriminator))"
        }
        return node.identifier
    }

    private static func contextQualifiedName(of node: Node, distinguishesPrivateDeclarations: Bool) -> String? {
        switch node.kind {
        case .module:
            return node.text
        case .structure, .enum, .class, .typeAlias:
            return qualifiedName(ofNominal: node, distinguishesPrivateDeclarations: distinguishesPrivateDeclarations)
        case .type:
            // A `.type`-wrapped context (as appears inside a bound-generic
            // parent's first child): unwrap and recurse.
            return node.firstChild.flatMap { contextQualifiedName(of: $0, distinguishesPrivateDeclarations: distinguishesPrivateDeclarations) }
        case .boundGenericStructure, .boundGenericEnum, .boundGenericClass:
            // A nested type whose enclosing type is a *specialized* generic
            // (e.g. the `Environment<Bool>` in `Environment<Bool>.Content`)
            // carries a `boundGeneric*` context node. Key by the enclosing
            // type's generic-argument-free name — matching how the type index
            // names the nested type's own descriptor — by unwrapping to the
            // underlying nominal. Without this the parent chain is lost and the
            // nested type degrades to a bare, unresolvable identifier.
            return unwrappedNominal(of: node).flatMap { contextQualifiedName(of: $0, distinguishesPrivateDeclarations: distinguishesPrivateDeclarations) }
        case .extension:
            // `.extension` children are [module, extendedType, ...]; the
            // nesting context is the extended type.
            return node.children.at(1).flatMap { contextQualifiedName(of: $0, distinguishesPrivateDeclarations: distinguishesPrivateDeclarations) }
        default:
            return node.text
        }
    }
}
