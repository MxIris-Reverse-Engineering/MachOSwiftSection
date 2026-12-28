import Demangling
import MachOSwiftSection
import OrderedCollections
@_spi(Internals) import SwiftSymbols
@_spi(Internals) import SwiftInspection
import BinaryParseSupport

extension ExtensionDefinition: OnceIndexedDefinition {
    /// Resolves a conformance's resilient witnesses to members. Idempotent,
    /// and safe to call from several tasks at once: the first runs the pass,
    /// the others wait for it (`DefinitionIndexing`).
    package func index(in machO: some MachOSwiftSectionRepresentableWithCache) throws {
        try DefinitionIndexing.index(self) {
            try runIndexingPass(in: machO)
        }
    }

    /// The pass `index(in:)` runs once. Synchronous on purpose, and it must
    /// never index another definition: `DefinitionIndexing` blocks the
    /// callers that arrive while it runs.
    private func runIndexingPass(in machO: some MachOSwiftSectionRepresentableWithCache) throws {
        // Cheap pre-check on the retained descriptor keeps the typealias-only
        // majority from materializing at all; the one materialization below
        // is this operation's single allowed one (proposal 0002). Both early
        // returns are COMPLETED passes ("nothing to index"): returning marks
        // the definition indexed, so no later consumer (the printer's three
        // probes plus the diffable builder) re-enters the materialization per
        // print. A thrown materialization leaves it unindexed, so a failed
        // read can be retried.
        guard protocolConformanceDescriptor != nil else {
            return
        }
        guard let protocolConformance = try materializedProtocolConformance(in: machO.context), !protocolConformance.resilientWitnesses.isEmpty else {
            return
        }

        // The first of `symbols` whose conformance names this extension's
        // type and that no earlier witness claimed. The index answers the
        // first half from a grouping it builds once per address (evolution
        // proposal `faster-lazy-definition-indexing`): identical code folding
        // leaves a thousand names on one address, and checking them one by
        // one for every conformance was quadratic. `symbols` is what the index
        // listed at its offset, so the offset stands for it. Structurally
        // keyed: references can come from different stores, and
        // store-identity equality would let the same implementation symbol be
        // claimed by two witnesses.
        func _symbol(for symbols: Symbols, typeName: String, visitedNodes: borrowing OrderedSet<StructuralNodeReferenceKey> = []) throws -> DemangledSymbol? {
            for candidate in SwiftSymbolIndexStore.shared.symbols(for: symbols.offset, ownedBy: typeName, ownerKind: .conformingType, printedWith: .interfaceTypeBuilderOnly, in: machO) {
                if !visitedNodes.contains(StructuralNodeReferenceKey(candidate.demangledNode)) {
                    return candidate
                }
            }
            return nil
        }
        var visitedNodes: OrderedSet<StructuralNodeReferenceKey> = []
        var memberSymbolsByKind: OrderedDictionary<SwiftSymbolIndexStore.MemberKind, [MemberSymbol]> = [:]
        var defaultImplementationSymbolNames: Set<String> = []

        for resilientWitness in protocolConformance.resilientWitnesses {
            if let symbols = resilientWitness.implementationSymbols(in: machO), let symbol = try _symbol(for: symbols, typeName: extensionName.name, visitedNodes: visitedNodes) {
                _ = visitedNodes.append(StructuralNodeReferenceKey(symbol.demangledNode))
                addSymbol(.init(symbol), memberSymbolsByKind: &memberSymbolsByKind, inExtension: true)
            } else if let requirement = try resilientWitness.requirement(in: machO.context) {
                switch requirement {
                case .symbol(let symbol):
                    if let demangledNode = SymbolicDemangler.demangleSymbolReference(for: symbol, in: machO) {
                        addSymbol(.init(.init(symbol: symbol, demangledNode: demangledNode)), memberSymbolsByKind: &memberSymbolsByKind, inExtension: true)
                    }
                case .element(let element):
                    if let symbols = machO.symbols(offset: element.offset), let symbol = try _symbol(for: symbols, typeName: extensionName.name, visitedNodes: visitedNodes) {
                        _ = visitedNodes.append(StructuralNodeReferenceKey(symbol.demangledNode))
                        addSymbol(.init(symbol), memberSymbolsByKind: &memberSymbolsByKind, inExtension: true)
                    } else if let defaultImplementationSymbols = element.defaultImplementationSymbols(in: machO), let symbol = try _symbol(for: defaultImplementationSymbols, typeName: extensionName.name, visitedNodes: visitedNodes) {
                        _ = visitedNodes.append(StructuralNodeReferenceKey(symbol.demangledNode))
                        // The witness resolved through the requirement's
                        // DEFAULT implementation — the code lives in a
                        // protocol extension, not on the conforming type
                        // (evolution proposal 0007). Remember the symbol so
                        // the built member can carry the fact.
                        defaultImplementationSymbolNames.insert(symbol.name)
                        addSymbol(.init(symbol), memberSymbolsByKind: &memberSymbolsByKind, inExtension: true)
                    } else if !element.defaultImplementation.isNull {
                        missingSymbolWitnesses.append(resilientWitness)
                    } else if !resilientWitness.implementation.isNull {
                        missingSymbolWitnesses.append(resilientWitness)
                    } else {
                        missingSymbolWitnesses.append(resilientWitness)
                    }
                }
            } else if !resilientWitness.implementation.isNull {
                missingSymbolWitnesses.append(resilientWitness)
            } else {
                missingSymbolWitnesses.append(resilientWitness)
            }
        }

        setDefinitions(for: memberSymbolsByKind, inExtension: true)

        if !defaultImplementationSymbolNames.isEmpty {
            markProtocolExtensionDefaults(named: defaultImplementationSymbolNames)
        }
        setWitnessAccessLevels()

        orderedMembers = OrderedMember.offsetOrdered(OrderedMember.allMembers(from: self))
    }

    /// The access levels of the extension's own members (evolution proposal
    /// `access-level-recovery`). `index(in:)` adds a conformance's witnesses
    /// later, with levels of their own, see ``setWitnessAccessLevels()``.
    package func recoverAccessLevels(in machO: some MachOSwiftSectionRepresentableWithCache) {
        guard let recovery = AccessLevelRecovery(in: machO) else { return }
        recoverMemberAccessLevels(using: recovery)
    }

    /// A witness's symbol names the requirement it answers to, which says
    /// nothing of the implementation; that a private or local type limits it
    /// is known all the same.
    private func setWitnessAccessLevels() {
        let accessLevel: RecoveredAccessLevel = DescriptorExportVerdict.isPrivateOrLocal(extensionName.node) ? .limitedByEnclosingDeclaration : .undetermined
        setMemberAccessLevels(to: accessLevel)
    }

    /// Marks the members whose witness resolved through a protocol
    /// requirement's default implementation, matched back by mangled symbol
    /// name after `setDefinitions` built them.
    func markProtocolExtensionDefaults(named symbolNames: Set<String>) {
        for index in functions.indices where symbolNames.contains(functions[index].symbol.name) {
            functions[index].isProtocolExtensionDefault = true
        }
        for index in staticFunctions.indices where symbolNames.contains(staticFunctions[index].symbol.name) {
            staticFunctions[index].isProtocolExtensionDefault = true
        }
        for index in allocators.indices where symbolNames.contains(allocators[index].symbol.name) {
            allocators[index].isProtocolExtensionDefault = true
        }
        for index in constructors.indices where symbolNames.contains(constructors[index].symbol.name) {
            constructors[index].isProtocolExtensionDefault = true
        }
        for index in variables.indices where variables[index].accessors.contains(where: { symbolNames.contains($0.symbol.name) }) {
            variables[index].isProtocolExtensionDefault = true
        }
        for index in staticVariables.indices where staticVariables[index].accessors.contains(where: { symbolNames.contains($0.symbol.name) }) {
            staticVariables[index].isProtocolExtensionDefault = true
        }
        for index in subscripts.indices where subscripts[index].accessors.contains(where: { symbolNames.contains($0.symbol.name) }) {
            subscripts[index].isProtocolExtensionDefault = true
        }
        for index in staticSubscripts.indices where staticSubscripts[index].accessors.contains(where: { symbolNames.contains($0.symbol.name) }) {
            staticSubscripts[index].isProtocolExtensionDefault = true
        }
    }
}
