@_spi(Internals) import Demangling

/// Makes the tree of an old name the one Swift 5 has for the same declaration.
/// ``Swift3Mangling/currentNode(for:spelledAs:)`` says what differs.
final class CurrentSpellingRewriter: Node.Rewriter {
    static let equatableName = "Equatable"

    private static let optionalName = "Optional"
    private static let implicitlyUnwrappedOptionalName = "ImplicitlyUnwrappedOptional"
    private static let anyObjectName = "AnyObject"
    private static let arrayName = "Array"
    private static let subscriptName = "subscript"
    /// The letter for the constraint to a class, in `RlzC`.
    private static let classLayout = "C"
    private static let functionTypeKinds: Set<Node.Kind> = [.functionType, .thinFunctionType, .objCBlock, .cFunctionPointer]
    /// What a type imported from C can be in an old name.
    private static let importedTypeKinds: Set<Node.Kind> = [.class, .structure, .enum, .protocol]

    /// Whether the mangling has a letter for `ImplicitlyUnwrappedOptional`
    /// that is read as `Equatable` now.
    private let hasImplicitlyUnwrappedOptional: Bool
    private let hasEquatable: Bool
    private let importedTypeNames: Swift3ImportedTypeNames
    private let conformances: Swift3KnownConformances

    /// Whether a rewritten tree has an extension with all the constraints of the
    /// old name, because what the extended type asks for is not known.
    private(set) var hasWholeExtensionSignature = false

    init(hasImplicitlyUnwrappedOptional: Bool, hasEquatable: Bool, importedTypeNames: Swift3ImportedTypeNames, conformances: Swift3KnownConformances) {
        self.hasImplicitlyUnwrappedOptional = hasImplicitlyUnwrappedOptional
        self.hasEquatable = hasEquatable
        self.importedTypeNames = importedTypeNames
        self.conformances = conformances
    }

    /// The children have been visited before.
    override func visit(_ node: Node) -> Node {
        let node = Self.withOptionals(node)
        switch node.kind {
        case .module where node.text == cModule:
            return .createTransient(kind: .module, text: objcModule)
        case let kind where Self.importedTypeKinds.contains(kind) && Swift3Mangling.isImportedFromC(node):
            return importedTypeNames.currentNode(for: node)
        case .protocol where hasImplicitlyUnwrappedOptional && !hasEquatable && Self.isStandardLibraryDeclaration(node, named: Self.equatableName):
            return Self.standardLibraryEnum(named: Self.implicitlyUnwrappedOptionalName)
        case .boundGenericProtocol where hasImplicitlyUnwrappedOptional:
            // No protocol took arguments then.
            guard let argumentList = node.children.at(1) else { return node }
            return .createTransient(kind: .boundGenericEnum, children: [
                .createTransient(kind: .type, child: Self.standardLibraryEnum(named: Self.implicitlyUnwrappedOptionalName)),
                argumentList,
            ])
        case .protocolList:
            return Self.protocolList(node)
        case .dependentGenericSignature:
            return Self.genericSignature(node)
        case .dependentGenericConformanceRequirement:
            return Self.conformanceRequirement(Self.requirementOnType(node))
        case .dependentGenericSameTypeRequirement, .dependentGenericLayoutRequirement:
            return Self.requirementOnType(node)
        case .uncurriedFunctionType:
            return .createTransient(kind: .functionType, children: Array(node.children))
        case .tupleElement:
            return Self.tupleElement(node)
        case .function, .constructor, .allocator, .subscript:
            return Self.function(node)
        case .variable:
            return Self.subscriptNode(namedAsVariable: node) ?? Self.variable(node)
        case .protocolConformance:
            return conformance(node)
        case .extension:
            return `extension`(node)
        case .genericSpecializationParam:
            guard node.children.count > 1, let argument = node.children.first else { return node }
            return .createTransient(kind: .genericSpecializationParam, child: argument)
        default:
            return node
        }
    }

    // MARK: - Types

    private static func isStandardLibraryDeclaration(_ declarationNode: Node, named name: String) -> Bool {
        declarationNode.children.at(0)?.kind == .module && declarationNode.children.at(0)?.text == stdlibName && declarationNode.children.at(1)?.text == name
    }

    private static func standardLibraryEnum(named name: String) -> Node {
        .createTransient(kind: .enum, children: [
            .createTransient(kind: .module, text: stdlibName),
            .createTransient(kind: .identifier, text: name),
        ])
    }

    /// `T!` has been the type `Optional<T>` since Swift 4.2, wherever it is
    /// written, and was one of its own.
    ///
    /// The enum `ImplicitlyUnwrappedOptional` keeps its name where it is meant
    /// itself: without a generic argument, as its descriptor and its members
    /// have it, and as the type that conforms. That is why this is up to the
    /// node a type is in: the type may be one node with the same type
    /// elsewhere in the name, and does not tell. A `DependentGenericType` is
    /// what a conformance has around the type; anywhere else, the type of a
    /// function is in it.
    private static func withOptionals(_ node: Node) -> Node {
        // What a `Type` is in decides for the type within.
        guard ![.type, .protocolConformance, .dependentGenericType].contains(node.kind), node.children.contains(where: { optional(for: $0) != nil }) else { return node }
        return .createTransient(kind: node.kind, children: node.children.map { optional(for: $0) ?? $0 })
    }

    /// `Optional<T>` for `ImplicitlyUnwrappedOptional<T>`, or `nil` for any
    /// other node. An `inout` parameter has its type without a `Type` around
    /// it, and so has the tree of a type's name in a record of Swift 4.0.
    private static func optional(for node: Node) -> Node? {
        guard let boundNode = node.kind == .type ? node.children.first : node, boundNode.kind == .boundGenericEnum,
              let enumNode = boundNode.children.at(0)?.children.first, isStandardLibraryDeclaration(enumNode, named: implicitlyUnwrappedOptionalName),
              let argumentList = boundNode.children.at(1)
        else { return nil }
        let optionalNode = Node.createTransient(kind: .boundGenericEnum, children: [
            .createTransient(kind: .type, child: standardLibraryEnum(named: optionalName)),
            argumentList,
        ])
        return node.kind == .type ? .createTransient(kind: .type, child: optionalNode) : optionalNode
    }

    /// Whether the node, a `Type`, is the protocol `AnyObject`, which is none
    /// in Swift 4.
    private static func isAnyObject(_ typeNode: Node) -> Bool {
        guard let protocolNode = typeNode.children.first, protocolNode.kind == .protocol else { return false }
        return isStandardLibraryDeclaration(protocolNode, named: anyObjectName)
    }

    private static func protocolList(_ node: Node) -> Node {
        guard let typeList = node.children.first else { return node }
        let protocols = Array(typeList.children).filter { !isAnyObject($0) }
        guard protocols.count < typeList.children.count else { return node }
        return .createTransient(
            kind: .protocolListWithAnyObject,
            child: .createTransient(kind: .protocolList, child: .createTransient(kind: .typeList, children: protocols))
        )
    }

    /// What a requirement constrains is a `Type` in every tree but those the
    /// demangler makes of Swift 3 names, which have the parameter as it is.
    private static func requirementOnType(_ node: Node) -> Node {
        guard let constrainedNode = node.children.first, constrainedNode.kind != .type else { return node }
        return .createTransient(kind: node.kind, children: [.createTransient(kind: .type, child: constrainedNode)] + Array(node.children.dropFirst()))
    }

    private static func conformanceRequirement(_ node: Node) -> Node {
        guard let constrainedType = node.children.at(0), let requiredType = node.children.at(1), isAnyObject(requiredType) else { return node }
        return .createTransient(kind: .dependentGenericLayoutRequirement, children: [
            constrainedType,
            .createTransient(kind: .identifier, text: classLayout),
        ])
    }

    /// The signature with the requirements on a type in the order they have had
    /// since Swift 4.0: that it is a class comes before its protocols. Swift 3
    /// had `AnyObject` among these, by the names of their modules.
    private static func genericSignature(_ node: Node) -> Node {
        guard node.children.contains(where: { $0.kind == .dependentGenericLayoutRequirement }) else { return node }
        var children: [Node] = []
        // Those on the type the last requirement is on.
        var protocolRequirements: [Node] = []
        for child in node.children {
            let isOnOneType = child.kind == .dependentGenericConformanceRequirement || child.kind == .dependentGenericLayoutRequirement
            if !isOnOneType || protocolRequirements.first?.children.first != child.children.first {
                children += protocolRequirements
                protocolRequirements.removeAll()
            }
            if child.kind == .dependentGenericConformanceRequirement, child.children.at(1)?.children.first?.kind == .protocol {
                protocolRequirements.append(child)
            } else {
                children.append(child)
            }
        }
        return .createTransient(kind: node.kind, children: children + protocolRequirements)
    }

    /// A variadic parameter has the type of its elements now, and had that of
    /// the array the function gets.
    private static func tupleElement(_ node: Node) -> Node {
        guard node.children.contains(where: { $0.kind == .variadicMarker }),
              let arrayNode = node.children.last?.children.first, arrayNode.kind == .boundGenericStructure,
              let genericNode = arrayNode.children.at(0)?.children.first, isStandardLibraryDeclaration(genericNode, named: arrayName),
              let elementType = arrayNode.children.at(1)?.children.first
        else { return node }
        return .createTransient(kind: .tupleElement, children: Array(node.children.dropLast()) + [elementType])
    }

    // MARK: - Conformances and extensions

    /// The conformance of a generic type has the type's signature around the
    /// type. All it says is what the type asks for: there were no conditional
    /// conformances. The one the importer made for a type from C has the module
    /// of that, and is in one of the importer's now.
    private func conformance(_ node: Node) -> Node {
        var conformanceNode = node
        if let genericTypeNode = node.children.first?.children.first, genericTypeNode.kind == .dependentGenericType, let typeNode = genericTypeNode.children.at(1) {
            conformanceNode = .createTransient(kind: node.kind, children: [typeNode] + Array(node.children.dropFirst()))
        }
        guard conformanceNode.children.count == 3, conformances.isImportersConformance(conformanceNode) else { return conformanceNode }
        // `SC`, and `So` for a protocol that is from C as well.
        let isProtocolFromC = conformanceNode.children[1].children.first.map(Swift3Mangling.isImportedFromC) ?? false
        let moduleNode = Node.createTransient(kind: .module, text: isProtocolFromC ? objcModule : cModule)
        return .createTransient(kind: node.kind, children: Array(conformanceNode.children.prefix(2)) + [moduleNode])
    }

    /// Leaves in the signature of a constrained extension what the compiler has
    /// written since 4.2 (`ASTMangler::appendGenericSignature`): the constraints
    /// the extended type does not have itself, and never how many parameters
    /// there are. The one exception is a type with a single parameter and no
    /// constraint, whose extensions have all of it to this day.
    ///
    /// The compiler also leaves out what follows from the type's constraints,
    /// `A.Element: Equatable` where a protocol asks for that. The names do not
    /// tell, so such a constraint stays. And all of them do where nothing says
    /// what the type asks for.
    private func `extension`(_ node: Node) -> Node {
        guard let extendedType = node.children.at(1), let signatureNode = node.children.at(2), signatureNode.kind == .dependentGenericSignature else { return node }
        let ownRequirements: [Node]
        if extendedType.kind == .protocol {
            ownRequirements = [Self.conformanceOfFirstParameter(to: extendedType)]
        } else if let ownSignature = conformances.genericSignature(ofTypeDeclaredAs: extendedType) {
            ownRequirements = Self.requirements(in: ownSignature)
        } else if let swiftProtocol = Self.protocolOfFirstParameter(ofStandardLibraryType: extendedType) {
            ownRequirements = [Self.conformanceOfFirstParameter(to: swiftProtocol)]
        } else {
            hasWholeExtensionSignature = true
            ownRequirements = []
        }
        // The extension has the parameters of the type.
        if ownRequirements.isEmpty, Self.hasSingleParameter(signatureNode) {
            return node
        }
        let comparableOwnRequirements = Set(ownRequirements.map(Self.withoutProtocolsOfAssociatedTypes(_:)))
        let addedRequirements = Self.requirements(in: signatureNode).filter { !comparableOwnRequirements.contains(Self.withoutProtocolsOfAssociatedTypes($0)) }
        var children = Array(node.children.prefix(2))
        if !addedRequirements.isEmpty {
            children.append(.createTransient(kind: .dependentGenericSignature, children: addedRequirements))
        }
        return .createTransient(kind: .extension, children: children)
    }

    /// What the generic types of the standard library that others extend ask of
    /// their first parameter, from Swift 3.0 on, and all they ask for. Nothing
    /// in another image says so.
    private static let protocolsOfFirstParameters = ["Dictionary": "Hashable", "Set": "Hashable", "Range": "Comparable", "ClosedRange": "Comparable"]

    private static func protocolOfFirstParameter(ofStandardLibraryType declarationNode: Node) -> Node? {
        guard declarationNode.kind == .structure, let typeName = declarationNode.children.at(1)?.text, let protocolName = protocolsOfFirstParameters[typeName],
              isStandardLibraryDeclaration(declarationNode, named: typeName)
        else { return nil }
        return .createTransient(kind: .protocol, children: [
            .createTransient(kind: .module, text: stdlibName),
            .createTransient(kind: .identifier, text: protocolName),
        ])
    }

    private static func hasSingleParameter(_ signatureNode: Node) -> Bool {
        let parameterCounts = signatureNode.children.filter { $0.kind == .dependentGenericParamCount }
        return parameterCounts.count == 1 && parameterCounts.first?.index == 1
    }

    private static func requirements(in signatureNode: Node) -> [Node] {
        signatureNode.children.filter { $0.kind != .dependentGenericParamCount }
    }

    /// What every extension of the protocol has, whose first parameter is `Self`.
    private static func conformanceOfFirstParameter(to protocolNode: Node) -> Node {
        let parameterType = Node.createTransient(kind: .dependentGenericParamType, children: [
            .createTransient(kind: .index, index: 0),
            .createTransient(kind: .index, index: 0),
        ])
        return .createTransient(kind: .dependentGenericConformanceRequirement, children: [
            .createTransient(kind: .type, child: parameterType),
            .createTransient(kind: .type, child: protocolNode),
        ])
    }

    /// The constraint for telling whether another is the same. The name of an
    /// associated type has the protocol declaring it only where the parameter
    /// conforms to more than one, which can be so in an extension and not in
    /// the type.
    private static func withoutProtocolsOfAssociatedTypes(_ requirementNode: Node) -> Node {
        AssociatedTypeProtocolRemover().rewrite(requirementNode)
    }

    private final class AssociatedTypeProtocolRemover: Node.Rewriter {
        override func visit(_ node: Node) -> Node {
            guard node.kind == .dependentAssociatedTypeRef, node.children.count > 1, let nameNode = node.children.first else { return node }
            return .createTransient(kind: node.kind, child: nameNode)
        }
    }

    // MARK: - Declarations

    /// The parameters in the type of a declaration: a tuple, or the only
    /// parameter's type. `path` leads there from the type, by the indexes of
    /// children.
    private struct Parameters {
        let node: Node
        let path: [Int]

        /// `nil` for a type that is no function's.
        init?(ofDeclarationWithType typeNode: Node) {
            var path = [0]
            var innermostNode = typeNode.children.first
            if innermostNode?.kind == .dependentGenericType {
                path += [1, 0]
                innermostNode = innermostNode?.children.at(1)?.children.first
            }
            guard let functionNode = innermostNode, CurrentSpellingRewriter.functionTypeKinds.contains(functionNode.kind),
                  let argumentTupleIndex = functionNode.children.firstIndex(where: { $0.kind == .argumentTuple }),
                  let node = functionNode.children[argumentTupleIndex].children.first?.children.first
            else { return nil }
            self.node = node
            self.path = path + [argumentTupleIndex, 0, 0]
        }

        var isEmpty: Bool {
            node.kind == .tuple && node.children.isEmpty
        }
    }

    /// Takes the labels of the arguments out of the type and puts them in front
    /// of it. Without parameters there is no list of them, and with no label
    /// among them an empty one.
    private static func function(_ node: Node) -> Node {
        guard let typeNode = node.children.first(where: { $0.kind == .type }), let parameters = Parameters(ofDeclarationWithType: typeNode) else { return node }
        // The demangler has a list for Swift 4.0. It is read again here, as the
        // labels may still be in the type.
        let recordedLabels = node.children.first { $0.kind == .labelList }
        var labelList: Node?
        var currentTypeNode = typeNode
        if !parameters.isEmpty {
            let labels: [Node] = parameters.node.kind == .tuple ? parameters.node.children.map(label(of:)) : []
            if labels.contains(where: { $0.kind == .identifier }) {
                labelList = .createTransient(kind: .labelList, children: labels)
                let unlabeledTuple = Node.createTransient(kind: .tuple, children: parameters.node.children.map(withoutLabel(_:)))
                currentTypeNode = replacingDescendant(at: parameters.path[...], of: typeNode, with: unlabeledTuple)
            } else {
                labelList = recordedLabels ?? .createTransient(kind: .labelList)
                if recordedLabels?.children.isEmpty ?? true, let parameterType = onlyParameterType(in: parameters.node) {
                    // In place of the tuple's own `Type`.
                    currentTypeNode = replacingDescendant(at: parameters.path.dropLast(), of: typeNode, with: parameterType)
                }
            }
        }
        let children = node.children.flatMap { child -> [Node] in
            switch child.kind {
            case .labelList: []
            case .type: [labelList, currentTypeNode].compactMap(\.self)
            default: [child]
            }
        }
        return .createTransient(kind: node.kind, children: children)
    }

    /// The type of the parameter in a tuple of one, a `Type`. Swift 3 had such
    /// a tuple around a parameter with a default value, and there is none since
    /// 4.0 around the type of an only parameter without a label. A variadic one
    /// is still in a tuple, and so is one whose type is a tuple itself.
    private static func onlyParameterType(in tupleNode: Node) -> Node? {
        guard tupleNode.kind == .tuple, tupleNode.children.count == 1, let elementNode = tupleNode.children.first,
              elementNode.children.count == 1, let typeNode = elementNode.children.first, typeNode.kind == .type,
              typeNode.children.first?.kind != .tuple
        else { return nil }
        return typeNode
    }

    private static func label(of elementNode: Node) -> Node {
        guard let name = elementNode.children.first(where: { $0.kind == .tupleElementName })?.text else {
            return .createTransient(kind: .firstElementMarker)
        }
        return .createTransient(kind: .identifier, text: name)
    }

    private static func withoutLabel(_ elementNode: Node) -> Node {
        .createTransient(kind: elementNode.kind, children: Array(elementNode.children).filter { $0.kind != .tupleElementName })
    }

    /// As deep as `path` is long, which is five at most (``Parameters``). A
    /// node with children has nothing else.
    private static func replacingDescendant(at path: ArraySlice<Int>, of node: Node, with newNode: Node) -> Node {
        guard let index = path.first else { return newNode }
        var children = Array(node.children)
        children[index] = replacingDescendant(at: path.dropFirst(), of: children[index], with: newNode)
        return .createTransient(kind: node.kind, children: children)
    }

    /// A variable with the type of a function has a list of labels as well, an
    /// empty one, when that has parameters.
    private static func variable(_ node: Node) -> Node {
        guard let typeNode = node.children.last, typeNode.kind == .type, !node.children.contains(where: { $0.kind == .labelList }),
              let parameters = Parameters(ofDeclarationWithType: typeNode), !parameters.isEmpty
        else { return node }
        return .createTransient(kind: .variable, children: Array(node.children.dropLast()) + [.createTransient(kind: .labelList), typeNode])
    }

    /// Swift 4.0 mangled a subscript like a variable called `subscript`. A
    /// private one keeps the discriminator alone, behind its type.
    private static func subscriptNode(namedAsVariable node: Node) -> Node? {
        guard let contextNode = node.children.at(0), let nameNode = node.children.at(1),
              let typeNode = node.children.last, typeNode.kind == .type, Parameters(ofDeclarationWithType: typeNode) != nil
        else { return nil }
        let labelList = Array(node.children).filter { $0.kind == .labelList }
        switch nameNode.kind {
        case .identifier where nameNode.text == subscriptName:
            return function(.createTransient(kind: .subscript, children: [contextNode] + labelList + [typeNode]))
        case .privateDeclName where nameNode.children.at(1)?.text == subscriptName:
            guard let discriminatorNode = nameNode.children.first else { return nil }
            let privateName = Node.createTransient(kind: .privateDeclName, child: discriminatorNode)
            return function(.createTransient(kind: .subscript, children: [contextNode] + labelList + [typeNode, privateName]))
        default:
            return nil
        }
    }
}
