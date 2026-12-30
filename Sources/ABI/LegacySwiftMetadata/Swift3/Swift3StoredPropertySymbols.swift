@_spi(Internals) import Demangling

/// What the symbols of a Swift 3.0 to 4.0 image say of its stored properties.
///
/// The offset of a class's property has a symbol, and so have the accessors
/// every property gets, a struct's too. Both have the property's type in their
/// names, and for most of Swift 3 it is nowhere else. Neither kind of record
/// says which properties are variable, in Swift 4.0 as little as before: that
/// is in the accessors alone.
struct Swift3StoredPropertySymbols {
    struct Evidence {
        /// Of the offset, whose name only a stored property is in.
        fileprivate var offsetTypes: Set<Node> = []
        fileprivate var getterTypes: Set<Node> = []
        fileprivate var hasSetter = false

        /// That of a property in no symbol.
        init() {}

        /// The property's type, or `nil` when no symbol has it. That of the
        /// offset goes first. A getter can be another property's: a private one
        /// in an extension may have the name of a private stored one, and with
        /// two types to choose from there is none.
        var typeNode: Node? {
            let types = offsetTypes.isEmpty ? getterTypes : offsetTypes
            return types.count == 1 ? types.first : nil
        }

        /// Whether the property was declared with `var`. It was not where it
        /// can be read and not be set. With no symbol to tell, it is taken for
        /// a variable, which most are.
        var isVariable: Bool {
            getterTypes.isEmpty || hasSetter
        }
    }

    private struct PropertyKey: Hashable {
        /// The declaration of the struct or class.
        let type: Node
        let name: String
    }

    private var evidenceByProperty: [PropertyKey: Evidence] = [:]

    init(symbolTable: SymbolTableRewriter, mangling: Swift3Mangling) {
        for name in Self.candidateNames(in: symbolTable, grammar: mangling.grammar) {
            add(name, mangling: mangling)
        }
    }

    /// `type` is the declaration of a struct or a class, a node of a tree
    /// ``Swift3Mangling`` made.
    func evidence(ofPropertyNamed name: String, in type: Node) -> Evidence {
        evidenceByProperty[PropertyKey(type: type, name: name)] ?? Evidence()
    }

    private mutating func add(_ name: String, mangling: Swift3Mangling) {
        // One with anything else in it is of a specialization or a thunk.
        guard let rootNode = try? mangling.node(mangledAs: name), rootNode.children.count == 1, let entityNode = rootNode.children.first else { return }
        let variableNode: Node? = switch entityNode.kind {
        case .fieldOffset: entityNode.children.at(1)
        case .getter, .setter, .materializeForSet: entityNode.children.at(0)
        default: nil
        }
        guard let variableNode, variableNode.kind == .variable,
              let typeNode = variableNode.children.at(0),
              // The name is where a type's is, a private one's discriminator
              // beside it.
              let propertyName = variableNode.declaredTypeName,
              let propertyTypeNode = variableNode.children.first(where: { $0.kind == .type })
        else { return }
        let key = PropertyKey(type: typeNode, name: propertyName)
        switch entityNode.kind {
        case .fieldOffset: evidenceByProperty[key, default: Evidence()].offsetTypes.insert(propertyTypeNode)
        case .getter: evidenceByProperty[key, default: Evidence()].getterTypes.insert(propertyTypeNode)
        default: evidenceByProperty[key, default: Evidence()].hasSetter = true
        }
    }

    // MARK: - Finding the symbols

    /// The names that may be of an offset or an accessor, without the
    /// underscore every symbol of the file begins with. There are tens of
    /// thousands of others, which are not worth demangling.
    private static func candidateNames(in symbolTable: SymbolTableRewriter, grammar: Swift3Mangling.Grammar) -> [String] {
        func names(withPrefix prefix: String) -> [String] {
            symbolTable.definedSymbols(withPrefix: "_" + prefix).map { String($0.name.dropFirst()) }
        }
        switch grammar {
        case .swift3:
            // Then comes what the member is of: a class, a struct, or a type of
            // the standard library with a letter of its own.
            return names(withPrefix: "_TWv") + ["C", "V", "S"].flatMap { names(withPrefix: "_TF" + $0) }
        case .swift4:
            return names(withPrefix: Swift3Mangling.swift4Prefix).compactMap(currentSpelling(ofSwift4Name:))
        }
    }

    /// The name of an offset or accessor as the demangler reads it, or `nil`
    /// for any other. Swift 4.1 changed the operators for both, and nothing
    /// else in the names.
    private static func currentSpelling(ofSwift4Name name: String) -> String? {
        for (oldOperators, currentOperators) in [("fg", "vg"), ("fs", "vs"), ("fm", "vm"), ("vWvd", "vpWvd"), ("vWvi", "vpWvi")] where name.hasSuffix(oldOperators) {
            return String(name.dropLast(oldOperators.count)) + currentOperators
        }
        return nil
    }
}
