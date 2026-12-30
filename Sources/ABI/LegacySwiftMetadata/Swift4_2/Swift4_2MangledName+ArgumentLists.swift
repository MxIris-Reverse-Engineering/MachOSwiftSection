@_spi(Internals) import Demangling

/// What a mangled name says about the types around one it refers to.
///
/// A bound generic type has one list of arguments for every type it is
/// declared in, outermost first, an empty one for a type without parameters:
/// `Seal<Int>.State` is `<State>ySi_G`. A reference stands for a descriptor,
/// and the parents of the made-up type put in its place here decide whether
/// there is a type to take each list.
extension Swift4_2MangledName {
    /// The type standing for a reference: a structure inside as many others
    /// as it takes to be `nestingDepth` types deep.
    struct Placeholder: Sendable {
        let name: String
        let nestingDepth: Int

        fileprivate var node: Node {
            var node = Node.createTransient(kind: .module, text: "")
            for remainingDepth in (0 ..< nestingDepth).reversed() {
                let nameNode = Node.createTransient(kind: .identifier, text: remainingDepth == 0 ? name : "")
                node = .createTransient(kind: .structure, children: [node, nameNode])
            }
            return .createTransient(kind: .type, child: node)
        }
    }

    /// Deeper than any type is declared.
    static let deepestNesting = 16

    /// Telling the lists takes a reading of the whole name for every depth of
    /// every type in it. No name of a system comes near these.
    private static let longestTextWithLists = 1 << 12
    private static let largestContextCountWithLists = 1 << 6

    /// The type `text` names, with a placeholder for each reference in it.
    static func typeNode(of text: String, placeholders: [Placeholder]) throws(DemanglingError) -> Node {
        let placeholderResolver: DemangleSymbolicReferenceResolver = { _, _, referenceIndex in
            placeholders.indices.contains(referenceIndex) ? placeholders[referenceIndex].node : nil
        }
        return try demangleAsNodeTransient(text, isType: true, symbolicReferenceResolver: placeholderResolver)
    }

    /// How many lists of generic arguments the name has for the type
    /// `context` describes, which is how many types deep it is declared. One
    /// for a type without any; `nil` for a name that cannot be read, or not in
    /// reasonable time.
    func argumentListCount(of context: UInt64) -> Int? {
        guard mayHaveSeveralArgumentLists else { return 1 }
        guard text.utf8.count <= Self.longestTextWithLists, Set(referencedContexts).count <= Self.largestContextCountWithLists else { return nil }
        return (1 ... Self.deepestNesting).first { nestingDepth in
            (try? typeNode(nestingDepth: nestingDepth, of: context)) != nil
        }
    }

    /// Whether there may be a type with more than one argument list: the
    /// lists have a separator between them.
    var mayHaveSeveralArgumentLists: Bool {
        text.utf8.contains(UInt8(ascii: "_"))
    }

    /// For each way the name mentions the type `context` describes, the
    /// arguments of the types around it, outermost first. Empty for a type
    /// with one list, its own.
    func enclosingArgumentLists(of context: UInt64) -> [[[Node]]] {
        guard let listCount = argumentListCount(of: context), listCount > 1,
              let rootNode = try? typeNode(nestingDepth: listCount, of: context)
        else { return [] }
        let placeholderNames = Set(references.indices.filter { references[$0].context == context }.map(String.init))
        // The whole tree: the type may be an argument of another.
        return rootNode.distinctNodes(ofKinds: [.structure]).compactMap { node in
            guard let name = node.children.at(1)?.text, placeholderNames.contains(name) else { return nil }
            return node.children.first.flatMap(Self.argumentLists(ofPlaceholderNode:))
        }
    }

    private func typeNode(nestingDepth: Int, of context: UInt64) throws(DemanglingError) -> Node {
        let placeholders = references.enumerated().map { referenceIndex, reference in
            Placeholder(name: String(referenceIndex), nestingDepth: reference.context == context ? nestingDepth : Self.deepestNesting)
        }
        return try Self.typeNode(of: text, placeholders: placeholders)
    }

    private static func argumentLists(ofPlaceholderNode placeholderNode: Node) -> [[Node]]? {
        var argumentLists: [[Node]] = []
        var node = placeholderNode
        while node.kind != .module {
            var unboundNode = node
            if node.kind == .boundGenericStructure {
                guard let unboundType = node.children.at(0)?.children.first, let arguments = node.children.at(1) else { return nil }
                unboundNode = unboundType
                argumentLists.append(Array(arguments.children))
            } else {
                argumentLists.append([])
            }
            guard let enclosingNode = unboundNode.children.first else { return nil }
            node = enclosingNode
        }
        return argumentLists.reversed()
    }
}
