import Demangling
@_spi(Internals) import SwiftSymbols

extension TypeDefinition {
    /// Drops body-side copies of members that Swift auto-synthesizes for
    /// `Equatable` / `Hashable` / `Codable` / `CaseIterable` / `RawRepresentable` /
    /// `CodingKey` conformances. These members are emitted twice in binary
    /// metadata — once as a direct entry on the nominal type (which ends up in
    /// this type's `functions` / `staticFunctions` / `variables`) and once as a
    /// witness thunk on the protocol conformance descriptor (which ends up in
    /// the generated conformance extension). The extension copy is the one
    /// Swift source conventionally shows for these protocols, so we drop the
    /// body-side copy.
    ///
    /// Detection is gated on the type actually conforming to the relevant
    /// standard library protocol (via `conformingProtocolNames`, by its full
    /// `Swift.` name), and on the member matching the canonical synthesized
    /// shape: name, label list and — for a function — parameter types. A
    /// user-written member with the witness's signature will also be dropped
    /// from the body, but the equivalent entry remains visible in the
    /// conformance extension, so nothing is hidden — the output is just no
    /// longer duplicated. An overload of another signature is no witness and
    /// appears in no extension: matched by name and labels alone, `init(from:
    /// Payload)` beside a synthesized `init(from: Decoder)` was dropped and
    /// printed nowhere, and so were the members of a type conforming to
    /// another module's protocol named `Hashable`.
    func deduplicateSynthesizedProtocolMembers() {
        // The standard library protocols this type conforms to, by their
        // unqualified names; another module's protocol of the same name
        // synthesizes nothing.
        var standardLibraryProtocolNames: Set<String> = []
        for protocolName in conformingProtocolNames where protocolName.hasPrefix("Swift.") {
            standardLibraryProtocolNames.insert(String(protocolName.dropFirst("Swift.".count)))
        }

        if standardLibraryProtocolNames.isEmpty { return }

        // The member's OWN declaration — a function, allocator or
        // constructor — the outermost one in the tree: a whole-tree search
        // visits the declaration before its context, whose first child it is.
        func declarationNode(of node: NodeReference) -> NodeReference? {
            node.first(of: .function, .allocator, .constructor)
        }

        // Returns the argument label list of a member as an array of strings,
        // with "_" for unnamed parameters. Works on function / constructor /
        // allocator nodes; returns an empty array if no labelList node exists
        // (which means the function either takes no parameters or takes
        // exclusively unnamed parameters — the demangler does not always emit
        // an explicit labelList for the all-unnamed case).
        //
        // The member's OWN label list, a child of its declaration: the
        // declaration's first child is its context, which a whole-tree search
        // reached first. A local type's context is the function declaring it,
        // so `encode(to:)`'s labels stood in for its `Key`'s `hash(into:)`,
        // and the synthesized member stayed in the body (evolution proposal
        // `local-type-context-names`).
        func labels(of node: NodeReference) -> [String] {
            guard let declarationNode = declarationNode(of: node),
                  let list = declarationNode.children.first(of: .labelList)
            else { return [] }
            return list.children.map { child in
                if child.kind == .firstElementMarker { return "_" }
                return child.text ?? "_"
            }
        }

        // The parameter types of a member's own declaration, read from its
        // function type's argument tuple; `nil` when the type does not read
        // as a function type.
        func parameterTypes(of node: NodeReference) -> [NodeReference]? {
            guard let declarationNode = declarationNode(of: node),
                  var typeNode = declarationNode.children.last(where: { $0.kind == .type })?.children.first
            else { return nil }
            if typeNode.kind == .dependentGenericType {
                guard let genericType = typeNode.children.last(where: { $0.kind == .type })?.children.first else { return nil }
                typeNode = genericType
            }
            guard typeNode.kind == .functionType,
                  let argumentType = typeNode.children.first(where: { $0.kind == .argumentTuple })?.children.first?.children.first
            else { return nil }
            // Several parameters, or none, are a tuple; one is its own type.
            guard argumentType.kind == .tuple else { return [argumentType] }
            let types = argumentType.children.compactMap { element in
                element.children.last(where: { $0.kind == .type })
            }
            return types.count == argumentType.children.count ? types : nil
        }

        // Whether `typeNode` is the standard library's protocol or structure
        // `name` — a protocol as its existential, either behind `inout`.
        func isStandardLibraryType(_ typeNode: NodeReference, named name: String) -> Bool {
            var node = typeNode
            while true {
                switch node.kind {
                case .type, .inOut, .protocolList, .typeList:
                    guard node.children.count == 1, let child = node.children.first else { return false }
                    node = child
                case .protocol, .structure:
                    guard let module = node.children.first, let identifier = node.children.dropFirst().first else { return false }
                    return module.kind == .module && module.text == "Swift" && identifier.text == name
                default:
                    return false
                }
            }
        }

        // A type node without the `.type` wrapper around it.
        func unwrappedTypeNode(of typeNode: NodeReference) -> NodeReference {
            typeNode.kind == .type ? (typeNode.children.first ?? typeNode) : typeNode
        }

        // Whether the member takes exactly one parameter, of the standard
        // library type `name`.
        func takesOnlyStandardLibraryType(named name: String, _ node: NodeReference) -> Bool {
            guard let types = parameterTypes(of: node), types.count == 1 else { return false }
            return isStandardLibraryType(types[0], named: name)
        }

        // A type or context node without its `.type` wrapper and its generic
        // arguments: the declaration it names.
        func unboundNode(of typeNode: NodeReference) -> NodeReference {
            var node = typeNode
            while true {
                switch node.kind {
                case .type, .boundGenericStructure, .boundGenericEnum, .boundGenericClass, .boundGenericOtherNominalType:
                    guard let child = node.children.first else { return node }
                    node = child
                default:
                    return node
                }
            }
        }

        // Whether two nodes name one declaration, whatever generic arguments
        // either binds at any level: a parameter of a type nested in a
        // generic one is spelled `Outer<A>.Inner`, while the member's context
        // is the unbound `Outer.Inner`. The arguments sit wherever a generic
        // type stands on the way out, under the extension declaring the type
        // included (`(extension in M):Array<A>.Cursor`), so every context is
        // walked, not nominal types alone. All but the context of a
        // declaration, its name and signature, is compared as it stands.
        func namesSameDeclaration(_ left: NodeReference, _ right: NodeReference) -> Bool {
            let left = unboundNode(of: left)
            let right = unboundNode(of: right)
            guard left.kind == right.kind, left.children.count == right.children.count else { return false }
            // `extension(<extending module>, <extended type>, <signature>?)`;
            // any other declaration's first child is its context.
            let contextIndex = left.kind == .extension ? 1 : 0
            guard left.children.count > contextIndex else { return left.structurallyEquals(right) }
            for (childIndex, (leftChild, rightChild)) in zip(left.children, right.children).enumerated() {
                let isSame = childIndex == contextIndex ? namesSameDeclaration(leftChild, rightChild) : leftChild.structurallyEquals(rightChild)
                guard isSame else { return false }
            }
            return true
        }

        // Whether both parameters of an operator are the type declaring it —
        // `==`'s witness shape; the context of an extension is its extended type.
        func comparesOwnType(_ node: NodeReference) -> Bool {
            guard let declarationNode = declarationNode(of: node),
                  let context = declarationNode.children.first,
                  let types = parameterTypes(of: node), types.count == 2
            else { return false }
            let ownTypeNode = context.kind == .extension ? context.children.dropFirst().first : context
            guard let ownTypeNode else { return false }
            return types.allSatisfy { namesSameDeclaration($0, ownTypeNode) }
        }

        // The type of the `rawValue` a `RawRepresentable` type has, which is
        // its `RawValue`; `nil` when neither a member nor a stored property
        // gives one. A `case rawValue` is a field too, and says nothing.
        // An accessor of a stored property names it the way an initializer's
        // parameter does, so it goes before the field's own record.
        func rawValueTypeNode() -> NodeReference? {
            func typeNode(ofVariableIn node: NodeReference) -> NodeReference? {
                node.memberSubtree.first(of: .variable)?.children.first(of: .type)
            }
            if let variable = variables.first(where: { $0.name == "rawValue" }) {
                return typeNode(ofVariableIn: variable.node)
            }
            guard typeName.kind != .enum, let field = fields.first(where: { $0.name == "rawValue" }) else { return nil }
            return field.accessors.first.flatMap { typeNode(ofVariableIn: $0.symbol.demangledNode) } ?? field.typeNode
        }

        // Drops from `initializers` the one the protocol requires, the only
        // one labelled `label` that `isWitness` accepts. An overload with the
        // same label and another parameter type is no witness: it appears in
        // no extension, and dropped here it was printed nowhere.
        func removeWitnessInitializer(labelled label: String, where isWitness: (NodeReference) -> Bool) {
            allocators.removeAll { labels(of: $0.node) == [label] && isWitness($0.node) }
            constructors.removeAll { labels(of: $0.node) == [label] && isWitness($0.node) }
        }

        // Hashable implies Equatable, but Swift still emits both conformances,
        // so we check them independently.
        //
        // The argument labels of `==` are always unnamed (`_`, `_`) and the
        // demangler elides the labelList in that case, which is why its shape
        // is told by its parameter types instead.
        if standardLibraryProtocolNames.contains("Equatable") || standardLibraryProtocolNames.contains("Hashable") {
            staticFunctions.removeAll { function in
                function.name == "==" && comparesOwnType(function.node)
            }
        }

        if standardLibraryProtocolNames.contains("Hashable") {
            functions.removeAll { function in
                (function.name == "hash" && labels(of: function.node) == ["into"] && takesOnlyStandardLibraryType(named: "Hasher", function.node))
                    || (function.name == "_rawHashValue" && labels(of: function.node) == ["seed"] && takesOnlyStandardLibraryType(named: "Int", function.node))
            }
            variables.removeAll { variable in
                variable.name == "hashValue"
            }
        }

        if standardLibraryProtocolNames.contains("CaseIterable") {
            staticVariables.removeAll { variable in
                variable.name == "allCases"
            }
        }

        if standardLibraryProtocolNames.contains("RawRepresentable") {
            // `init?(rawValue:)` can appear either as an allocator or a constructor
            // depending on whether the type has its metadata accessor.
            if let rawValueType = rawValueTypeNode().map(unwrappedTypeNode(of:)) {
                removeWitnessInitializer(labelled: "rawValue") { node in
                    guard let types = parameterTypes(of: node), types.count == 1 else { return false }
                    return unwrappedTypeNode(of: types[0]).structurallyEquals(rawValueType)
                }
            } else if (allocators + constructors).count(where: { labels(of: $0.node) == ["rawValue"] }) == 1 {
                // Nothing says what the raw type is; the only candidate is
                // the witness, and of several nobody can tell which.
                removeWitnessInitializer(labelled: "rawValue") { _ in true }
            }
            variables.removeAll { variable in
                variable.name == "rawValue"
            }
        }

        if standardLibraryProtocolNames.contains("Encodable") {
            functions.removeAll { function in
                function.name == "encode" && labels(of: function.node) == ["to"] && takesOnlyStandardLibraryType(named: "Encoder", function.node)
            }
        }

        if standardLibraryProtocolNames.contains("Decodable") {
            allocators.removeAll { function in
                labels(of: function.node) == ["from"] && takesOnlyStandardLibraryType(named: "Decoder", function.node)
            }
            constructors.removeAll { function in
                labels(of: function.node) == ["from"] && takesOnlyStandardLibraryType(named: "Decoder", function.node)
            }
        }

        if standardLibraryProtocolNames.contains("CodingKey") {
            variables.removeAll { variable in
                variable.name == "stringValue" || variable.name == "intValue"
            }
            removeWitnessInitializer(labelled: "stringValue") { takesOnlyStandardLibraryType(named: "String", $0) }
            removeWitnessInitializer(labelled: "intValue") { takesOnlyStandardLibraryType(named: "Int", $0) }
        }
    }
}
