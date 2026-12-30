@_spi(Internals) import Demangling

// How the rewriters read the declaration of a type or a protocol out of its
// demangled name: the declaration's node has what it is declared in first and
// its name second.

extension Node {
    /// The name a type is declared with, without the discriminator of a private
    /// one and the number of a local one.
    var declaredTypeName: String? {
        guard let nameNode = children.at(1) else { return nil }
        return nameNode.kind == .identifier ? nameNode.text : nameNode.children.at(1)?.text
    }

    /// The module, extension or type the declaration is in, and whether a
    /// function, closure or accessor of that is around it: a descriptor names
    /// no such thing. `nil` for a name that leads to none of these.
    var surroundingContext: (node: Node, isInsideFunction: Bool)? {
        let namedContextKinds: Set<Node.Kind> = [.module, .extension, .class, .structure, .enum, .typeAlias]
        guard var contextNode = children.first else { return nil }
        var isInsideFunction = false
        while !namedContextKinds.contains(contextNode.kind) {
            guard let enclosingNode = contextNode.children.first else { return nil }
            contextNode = enclosingNode
            isInsideFunction = true
        }
        return (contextNode, isInsideFunction)
    }

    /// The declaration a type is of, without any generic argument:
    /// `Outer.Inner` for `Outer<A>.Inner<B>`, whether or not there is a `Type`
    /// around it. An extension around a declaration keeps its signature.
    ///
    /// Without recursion, as a damaged name can be of any depth.
    var unboundDeclaration: Node {
        // What the declaration is in, outermost last, with the place of the
        // next one among the children.
        var declarations: [(node: Node, contextIndex: Int)] = []
        var node = self
        walk: while true {
            let nextIndex: Int
            switch node.kind {
            case .type, .boundGenericStructure, .boundGenericEnum, .boundGenericClass, .boundGenericTypeAlias:
                guard let unboundType = node.children.first else { break walk }
                node = unboundType
                continue
            case .structure, .enum, .class, .typeAlias:
                nextIndex = 0
            case .extension:
                nextIndex = 1
            default:
                break walk
            }
            guard let contextNode = node.children.at(nextIndex) else { break walk }
            declarations.append((node, nextIndex))
            node = contextNode
        }
        for (declaration, contextIndex) in declarations.reversed() {
            if declaration.children[contextIndex] === node {
                node = declaration
            } else {
                var children = Array(declaration.children)
                children[contextIndex] = node
                node = .createTransient(kind: declaration.kind, children: children)
            }
        }
        return node
    }

    /// The declaration's whole mangled name as the records of a file have it,
    /// `$s…`: an anonymous context for the declaration it is around, and an
    /// associated type record for its protocol. Only symbols have an underscore
    /// in front.
    var declarationMangledName: String? {
        guard let mangledName = try? mangleAsString(Node.createTransient(kind: .global, child: self)) else { return nil }
        return mangledName.hasPrefix("_$") ? String(mangledName.dropFirst()) : mangledName
    }
}
