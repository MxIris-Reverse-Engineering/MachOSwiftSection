@_spi(Internals) import Demangling

/// What the witness tables of a Swift 3.0 to 4.0 image say of its conformances
/// that Swift 5 has in other names than these.
///
/// Until 4.0 a conformance of a generic type had the whole generic signature of
/// the type in its name. Since 4.2 it has none, but for a conditional one, which
/// there was not then. And an extension that adds constraints had the signature
/// of the type with them, where only what it adds is written now. So what a type
/// asks for itself has to be known to respell an extension of it, and the
/// conformances of the type are what says that.
struct Swift3KnownConformances {
    private struct WitnessTable {
        /// With the prefix, but without the underscore of a symbol.
        let mangledName: String
        /// The `ProtocolConformance`, as the demangler has it.
        let conformance: Node
        let isExported: Bool
    }

    /// Every pass knows the types in constrained extensions of those before:
    /// the name of such a type has the signature of the extension in it.
    private static let largestPassCount = 4

    /// By the declaration of the type, a tree of ``Swift3Mangling``.
    private var genericSignatures: [Node: Node] = [:]
    /// The conformances the importer made for types from C, as
    /// ``Swift3Mangling`` has them but for the module, which is the one the type
    /// is declared in.
    private var importerConformances: Set<Node> = []

    /// Knows nothing: neither what a type asks for nor who made a conformance.
    init() {}

    /// Reads the names of the witness tables among `swiftSymbols`, all those the
    /// image defines. `mangling` knows no conformances yet.
    init(swiftSymbols: [SymbolTableRewriter.Symbol], mangling: Swift3Mangling) {
        let witnessTableSymbols = swiftSymbols.filter { Self.isWitnessTable($0.name) }
        guard !witnessTableSymbols.isEmpty else { return }
        // The list of exports of an image without any says nothing of who made
        // a conformance. It may also be damaged.
        let hasExportedSymbols = swiftSymbols.contains { $0.isExported }
        // One change of threads for all of them, where one is needed.
        let knownConformances = StackSafeExecutor.withLargeStack {
            Self(witnessTables: witnessTableSymbols.compactMap { Self.witnessTable(of: $0) }, hasExportedSymbols: hasExportedSymbols, mangling: mangling)
        }
        genericSignatures = knownConformances.genericSignatures
        importerConformances = knownConformances.importerConformances
    }

    private init(witnessTables: [WitnessTable], hasExportedSymbols: Bool, mangling: Swift3Mangling) {
        for _ in 0 ..< Self.largestPassCount {
            let genericSignatures = Self.genericSignatures(in: witnessTables, mangling: mangling.knowing(self))
            guard genericSignatures != self.genericSignatures else { break }
            self.genericSignatures = genericSignatures
        }
        guard hasExportedSymbols else { return }
        importerConformances = Self.importerConformances(in: witnessTables, mangling: mangling.knowing(self))
    }

    // MARK: - Reading

    /// `__TWP…` in 3.x and `__T0…WP` in 4.0.
    private static func isWitnessTable(_ symbolName: String) -> Bool {
        symbolName.hasPrefix("__TWP") || symbolName.hasPrefix("__T0") && symbolName.hasSuffix("WP")
    }

    private static func witnessTable(of symbol: SymbolTableRewriter.Symbol) -> WitnessTable? {
        let mangledName = String(symbol.name.dropFirst())
        guard Swift3Mangling.isPlain(mangledName), let rootNode = try? Swift3Mangling.demangledNode(of: mangledName),
              rootNode.children.count == 1, let witnessTableNode = rootNode.children.first, witnessTableNode.kind == .protocolWitnessTable,
              let conformanceNode = witnessTableNode.children.first, conformanceNode.kind == .protocolConformance
        else { return nil }
        return WitnessTable(mangledName: mangledName, conformance: conformanceNode, isExported: symbol.isExported)
    }

    private static func genericSignatures(in witnessTables: [WitnessTable], mangling: Swift3Mangling) -> [Node: Node] {
        var genericSignatures: [Node: Node] = [:]
        for witnessTable in witnessTables {
            guard let conformingType = witnessTable.conformance.children.first, conformingType.children.first?.kind == .dependentGenericType else { continue }
            // Apart from its conformance, the type keeps the signature.
            let currentType = mangling.currentNode(for: conformingType, spelledAs: witnessTable.mangledName)
            guard let genericTypeNode = currentType.children.first, let genericSignature = genericTypeNode.children.at(0), let typeNode = genericTypeNode.children.at(1) else { continue }
            let declaration = typeNode.unboundDeclaration
            // All of them say the same.
            if genericSignatures[declaration] == nil {
                genericSignatures[declaration] = genericSignature
            }
        }
        return genericSignatures
    }

    /// The importer's conformances of types from C are made anew in every image
    /// that needs them, so it exports none. One from the source of an image is
    /// exported, as far as it is public.
    ///
    /// Of the 304 conformances of such types that macOS 10.13.6 has in common
    /// with 10.14.3, whose names say who made them, 137 are not exported, and
    /// these are the importer's. In 10.12.6 the same is true of 26. But there,
    /// what the enums for errors conform to is exported whoever made it, and
    /// passes for the source's.
    private static func importerConformances(in witnessTables: [WitnessTable], mangling: Swift3Mangling) -> Set<Node> {
        var importerConformances: Set<Node> = []
        for witnessTable in witnessTables where !witnessTable.isExported {
            let conformanceNode = mangling.currentNode(for: witnessTable.conformance, spelledAs: witnessTable.mangledName)
            guard let conformingType = conformanceNode.children.first, Swift3Mangling.isImportedFromC(conformingType) else { continue }
            importerConformances.insert(conformanceNode)
        }
        return importerConformances
    }

    // MARK: - Asking

    /// The generic signature of the type itself, or `nil` when no conformance
    /// says it, or the type is inside more others than a reader follows.
    /// `declaration` may have generic arguments, and is otherwise a node of a
    /// tree ``Swift3Mangling`` made.
    func genericSignature(ofTypeDeclaredAs declaration: Node) -> Node? {
        guard !genericSignatures.isEmpty, let unboundDeclaration = declaration.unboundDeclaration(insideAtMost: Swift3Declaration.longestContextChain) else { return nil }
        return genericSignatures[unboundDeclaration]
    }

    /// Whether the importer made the conformance: a node of a tree
    /// ``Swift3Mangling`` made, with the module the old name has.
    func isImportersConformance(_ conformanceNode: Node) -> Bool {
        importerConformances.contains(conformanceNode)
    }
}
