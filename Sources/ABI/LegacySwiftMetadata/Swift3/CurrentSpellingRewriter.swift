@_spi(Internals) import Demangling

/// Makes the tree of an old name the one Swift 5 has for the same declaration.
/// ``Swift3Mangling/currentNode(for:spelledAs:)`` says what differs.
final class CurrentSpellingRewriter: Node.Rewriter {
    static let equatableName = "Equatable"

    private static let anyObjectName = "AnyObject"
    private static let arrayName = "Array"
    private static let subscriptName = "subscript"
    /// The letter for the constraint to a class, in `RlzC`.
    private static let classLayout = "C"
    private static let functionTypeKinds: Set<Node.Kind> = [.functionType, .thinFunctionType, .objCBlock, .cFunctionPointer]

    /// Whether the mangling has a letter for `ImplicitlyUnwrappedOptional`
    /// that is read as `Equatable` now.
    private let hasImplicitlyUnwrappedOptional: Bool
    private let hasEquatable: Bool

    init(hasImplicitlyUnwrappedOptional: Bool, hasEquatable: Bool) {
        self.hasImplicitlyUnwrappedOptional = hasImplicitlyUnwrappedOptional
        self.hasEquatable = hasEquatable
    }

    /// The children have been visited before.
    override func visit(_ node: Node) -> Node {
        switch node.kind {
        case .module where node.text == cModule:
            return .createTransient(kind: .module, text: objcModule)
        case .enum where Swift3Mangling.isImportedFromC(node):
            return .createTransient(kind: .structure, children: Array(node.children))
        case .protocol where hasImplicitlyUnwrappedOptional && !hasEquatable && Self.isStandardLibraryDeclaration(node, named: Self.equatableName):
            return Self.implicitlyUnwrappedOptional
        case .boundGenericProtocol where hasImplicitlyUnwrappedOptional:
            // No protocol took arguments then.
            guard let argumentList = node.children.at(1) else { return node }
            return .createTransient(kind: .boundGenericEnum, children: [
                .createTransient(kind: .type, child: Self.implicitlyUnwrappedOptional),
                argumentList,
            ])
        case .protocolList:
            return Self.protocolList(node)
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

    private static var implicitlyUnwrappedOptional: Node {
        .createTransient(kind: .enum, children: [
            .createTransient(kind: .module, text: stdlibName),
            .createTransient(kind: .identifier, text: "ImplicitlyUnwrappedOptional"),
        ])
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

    private static func label(of elementNode: Node) -> Node {
        guard let name = elementNode.children.first(where: { $0.kind == .tupleElementName })?.text else {
            return .createTransient(kind: .firstElementMarker)
        }
        return .createTransient(kind: .identifier, text: name)
    }

    private static func withoutLabel(_ elementNode: Node) -> Node {
        .createTransient(kind: elementNode.kind, children: Array(elementNode.children).filter { $0.kind != .tupleElementName })
    }

    /// As deep as `path` is long. A node with children has nothing else.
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
