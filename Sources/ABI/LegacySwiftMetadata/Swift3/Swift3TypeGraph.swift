@_spi(Internals) import Demangling
import MachOBase

/// The types of a Swift 3.0 to 4.0 image and how they contain one another,
/// read before anything is written: a type can only be rewritten with
/// everything around it.
///
/// The descriptors do not refer to one another. What a type is declared in is
/// in its name, and the descriptor of that is found by its own name.
struct Swift3TypeGraph {
    /// What a declaration's Swift 5 parent is made from.
    enum Surroundings {
        case module(name: String)
        /// The type with the descriptor at the old address.
        case type(UInt64)
        /// The name is the extended type's mangling with its own parameters as
        /// its generic arguments. The parameters are in scope in the extension
        /// too; none are known for a type of another image.
        case `extension`(moduleName: String, extendedTypeName: String, genericScope: GenericScope)
    }

    /// The generic parameters in scope in a type, those of the types around it
    /// included, as Swift 5 counts them.
    struct GenericScope {
        static let empty = Self(parameterCountsByDepth: [], argumentCount: 0)

        /// Outermost first, without the types that declare none.
        let parameterCountsByDepth: [Int]
        /// The words of generic arguments in the metadata, witness tables
        /// included.
        let argumentCount: UInt16

        var parameterCount: Int {
            parameterCountsByDepth.reduce(0, +)
        }

        /// The parameters, without a word of the `where` clause: only how many
        /// witness tables it asks for is recorded.
        var signature: GenericSignatureSpecification? {
            guard parameterCount > 0 else { return nil }
            return GenericSignatureSpecification(
                parameters: Array(repeating: .init(hasKeyArgument: true), count: parameterCount),
                requirements: [],
                keyArgumentCount: argumentCount
            )
        }
    }

    struct Entry {
        let type: Swift3NominalType
        let surroundings: Surroundings
        let genericScope: GenericScope
        /// The section or table that led to it.
        let section: String
    }

    /// The types that can be rewritten, each after those it is declared in.
    private(set) var entriesInOrder: [Entry] = []
    /// Descriptors with the name of another type, and that type's. Readers
    /// keep types by name, so there is one record for both.
    private(set) var duplicates: [UInt64: UInt64] = [:]

    private var entriesByAddress: [UInt64: Entry] = [:]
    private var addressesByDeclaration: [Node: UInt64] = [:]

    init(finder: Swift3TypeFinder, image: LegacyImage, mangling: Swift3Mangling, skippedRecords: SkippedRecordList) {
        var types: [(type: Swift3NominalType, section: String)] = finder.descriptors.compactMap { descriptor in
            skippedRecords.reading(section: descriptor.section, address: descriptor.address) {
                try Swift3NominalType(at: descriptor.address, in: image, mangling: mangling)
            }.map { (type: $0, section: descriptor.section) }
        }
        // In the order of the file, which is the order of the source, but
        // outer types first.
        types.sort { ($0.type.declaration.nestingDepth, $0.type.address) < ($1.type.declaration.nestingDepth, $1.type.address) }
        for (type, section) in types {
            let entry = skippedRecords.reading(section: section, address: type.address) {
                try makeEntry(for: type, foundThrough: section)
            }
            guard let entry else { continue }
            entriesInOrder.append(entry)
            entriesByAddress[type.address] = entry
            addressesByDeclaration[type.declaration.node] = type.address
        }
    }

    private mutating func makeEntry(for type: Swift3NominalType, foundThrough section: String) throws -> Entry {
        if let knownAddress = addressesByDeclaration[type.declaration.node] {
            duplicates[type.address] = knownAddress
            throw UnreadableRecordError(reason: "it has the name of the type at \(knownAddress.hexadecimalDescription), '\(type.mangledName)'")
        }
        let surroundings = try self.surroundings(of: type.declaration)
        let enclosingScope = try enclosingGenericScope(of: type, in: surroundings)
        let ownParameterCount = Int(type.ownParameterCount)
        let parameterCountsByDepth = enclosingScope.parameterCountsByDepth + (ownParameterCount > 0 ? [ownParameterCount] : [])
        let parameterCount = enclosingScope.parameterCount + ownParameterCount
        guard let argumentCount = UInt16(exactly: UInt32(enclosingScope.argumentCount) + type.ownArgumentCount), parameterCount <= Int(argumentCount) else {
            throw UnreadableRecordError(reason: "it has more generic arguments than a type can have")
        }
        return Entry(
            type: type,
            surroundings: surroundings,
            genericScope: GenericScope(parameterCountsByDepth: parameterCountsByDepth, argumentCount: argumentCount),
            section: section
        )
    }

    private func enclosingGenericScope(of type: Swift3NominalType, in surroundings: Surroundings) throws -> GenericScope {
        let enclosingDeclaration: Node
        switch type.declaration.scope {
        case .module: return .empty
        case .type(let declarationNode): enclosingDeclaration = declarationNode
        case .extension(_, let extendedType): enclosingDeclaration = extendedType
        }
        if let genericScope = entry(declaredAs: enclosingDeclaration)?.genericScope {
            return genericScope
        }
        guard !type.hasGenericEnclosingType else {
            throw UnreadableRecordError(reason: "it extends a generic type of another image, and does not say how many parameters that has")
        }
        return .empty
    }

    // MARK: - Asking

    /// The type with the descriptor at the old `address`.
    func entry(at address: UInt64) -> Entry? {
        entriesByAddress[address]
    }

    /// The type with the declaration, a node of a tree ``Swift3Mangling`` made.
    func entry(declaredAs declarationNode: Node) -> Entry? {
        addressesByDeclaration[declarationNode].flatMap { entriesByAddress[$0] }
    }

    /// What the declaration, a type's or a protocol's, is declared in. Throws
    /// when the image has no record of the type around it.
    func surroundings(of declaration: Swift3Declaration) throws -> Surroundings {
        switch declaration.scope {
        case .module(let name):
            return .module(name: name)
        case .extension(let moduleName, let extendedType):
            return try .extension(
                moduleName: moduleName,
                extendedTypeName: extendedTypeName(extendedType),
                genericScope: entry(declaredAs: extendedType)?.genericScope ?? .empty
            )
        case .type(let enclosingDeclaration):
            if let enclosingType = entry(declaredAs: enclosingDeclaration)?.type {
                return .type(enclosingType.address)
            }
            guard declaration.isImportedFromC, let moduleName = Self.moduleName(of: enclosingDeclaration) else {
                throw UnreadableRecordError(reason: "the type it is declared in, \(enclosingDeclaration.declaredTypeName ?? "one without a name"), cannot be read, or has no record in this file")
            }
            // `NSImage.Name`: an Objective-C class has no descriptor in any
            // image. An extension of it is what Swift 5 has around a type that
            // is declared in one.
            return try .extension(moduleName: moduleName, extendedTypeName: extendedTypeName(enclosingDeclaration), genericScope: .empty)
        }
    }

    private func extendedTypeName(_ declarationNode: Node) throws -> String {
        guard let mangledType = try Swift3Mangling.mangledType(boundTypeNode(declarationNode)) else {
            throw UnreadableRecordError(reason: "the type it is declared in an extension of has no spelling in Swift 5")
        }
        return mangledType
    }

    /// The type with every parameter it has as its own argument,
    /// `Outer<A>.Inner<A1>`, which is what tells the depths of an extension's
    /// parameters. A type of another image, or one that is not generic, is
    /// nothing but its name.
    ///
    /// Without recursion, and for no more types in one another than a reader
    /// follows: nothing else limits how many a damaged name has.
    private func boundTypeNode(_ declarationNode: Node) throws -> Node {
        // Outermost last.
        var declarationNodes = [declarationNode]
        var nextNode = declarationNode.children.first
        while let enclosingNode = nextNode, [.structure, .enum, .class].contains(enclosingNode.kind) {
            guard declarationNodes.count < Swift3Declaration.longestContextChain else {
                throw UnreadableRecordError(reason: "the type it is declared in an extension of is declared inside more types than a reader follows")
            }
            declarationNodes.append(enclosingNode)
            nextNode = enclosingNode.children.first
        }
        var typeNode: Node?
        for declarationNode in declarationNodes.reversed() {
            typeNode = boundTypeNode(declarationNode, in: typeNode)
        }
        return typeNode ?? declarationNode
    }

    /// The same for the declaration alone. `enclosingTypeNode` is what became
    /// of the type it is declared in, `nil` for a declaration in none.
    private func boundTypeNode(_ declarationNode: Node, in enclosingTypeNode: Node?) -> Node {
        let typeNode = enclosingTypeNode.map { enclosingTypeNode in
            Node.createTransient(kind: declarationNode.kind, children: [enclosingTypeNode] + declarationNode.children.dropFirst())
        } ?? declarationNode
        guard let declaringEntry = entry(declaredAs: declarationNode), declaringEntry.type.ownParameterCount > 0 else { return typeNode }
        let boundKind: Node.Kind = switch declarationNode.kind {
        case .class: .boundGenericClass
        case .enum: .boundGenericEnum
        default: .boundGenericStructure
        }
        let depth = UInt64(declaringEntry.genericScope.parameterCountsByDepth.count - 1)
        let arguments = (0 ..< UInt64(declaringEntry.type.ownParameterCount)).map { index in
            Node.createTransient(kind: .type, child: .createTransient(kind: .dependentGenericParamType, children: [
                .createTransient(kind: .index, index: depth),
                .createTransient(kind: .index, index: index),
            ]))
        }
        return .createTransient(kind: boundKind, children: [
            .createTransient(kind: .type, child: typeNode),
            .createTransient(kind: .typeList, children: arguments),
        ])
    }

    private static func moduleName(of declarationNode: Node) -> String? {
        var node = declarationNode
        while node.kind != .module {
            guard let contextNode = node.children.first else { return nil }
            node = contextNode
        }
        return node.text
    }
}
