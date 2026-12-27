import Foundation
import MachOKit
import MachOSwiftSection
import Semantic
import Demangling
import SwiftSectionUtilities
import OrderedCollections
@_spi(Internals) import SwiftSymbols
@_spi(Internals) import SwiftInspection
@_spi(Internals) import SwiftDeclarationRendering

package struct ProtocolConformanceDumper<MachO: MachOFieldLayoutRenderable>: ConformedDumper {
    package let dumped: ProtocolConformance

    package let configuration: DumperConfiguration

    package let machO: MachO

    private var typeNameOptions: DemangleOptions { .interfaceType }

    package init(_ dumped: ProtocolConformance, using configuration: DumperConfiguration, in machO: MachO) {
        self.dumped = dumped
        self.configuration = configuration
        self.machO = machO
    }

    private var demangleResolver: DemangleResolver {
        configuration.demangleResolver
    }

    package var declaration: SemanticString {
        get async throws {
            Keyword(.extension)

            Space()

            try await fullTypeName

            Standard(":")

            Space()

            try await protocolName

            if !dumped.conditionalRequirements.isEmpty {
                Space()
                Keyword(.where)
                Space()
            }

            for (offset, conditionalRequirement) in dumped.conditionalRequirements.offsetEnumerated() {
                try await conditionalRequirement.dump(resolver: demangleResolver, in: machO.context)
                if !offset.isEnd {
                    Standard(",")
                    Space()
                }
            }
        }
    }

    package var body: SemanticString {
        get async throws {
            // A conformance of a private type, or to a private protocol, is
            // declared in that type's or protocol's file (evolution proposal
            // `private-declaration-source-files`).
            configuration.privateDeclarationSourceFileComments(
                for: [
                    (try? dumped.typeNode(in: machO.context)) ?? nil,
                    (try? dumped.protocolNode(in: machO.context)) ?? nil,
                ].compactMap { $0 },
                indentationLevel: 0
            )

            try await declaration

            let typeNameString = try await typeName.string

            if dumped.resilientWitnesses.isEmpty {
                Space()
                // A witness provider lists the requirements on its own: each
                // one's witness lines need the slot it is read from.
                if configuration.printConformancePWTAddress || configuration.witnessImplementationProvider != nil, let proto = dumped.protocol?.resolved {
                    Standard("{")
                    let protocolModel = try Protocol(descriptor: proto, in: machO.context)
                    if !protocolModel.requirements.isEmpty, let witnessTablePattern = dumped.witnessTablePattern {
                        BreakLine()
                        for (requirementIndex, requirement) in protocolModel.requirements.enumerated() {
                            if requirementIndex > 0 {
                                BreakLine()
                            }
                            let slotOffset = witnessTablePattern.offset + MemoryLayout<StoredPointer>.size * (requirementIndex + 1)
                            let requirementName = try await _requirementName(for: requirement)
                            let requirementFlags = requirement.layout.flags
                            if configuration.printConformancePWTAddress {
                                configuration.memberAddressComment(offset: slotOffset, addressString: machO.addressString(forOffset: slotOffset), label: "Protocol Witness Table[\(requirementIndex)]")
                            }
                            configuration.indentString
                            Comment("Kind: \(requirementFlags.kind?.description ?? "Unknown"), isAsync: \(requirementFlags.isAsync), isInstance: \(requirementFlags.isInstance)")
                            BreakLine()
                            if let witnessImplementationProvider = configuration.witnessImplementationProvider,
                               let recordKind = WitnessRecordKind(requirementFlags: requirementFlags) {
                                let slotAddress = ConformanceWitnessSites.slotAddress(ofRequirementAt: requirementIndex, witnessTablePatternOffset: witnessTablePattern.offset, in: machO)
                                await WitnessImplementationLines.lines(
                                    for: WitnessImplementationLines.answer(for: WitnessSite(location: .slot(address: slotAddress), recordKind: recordKind), provider: witnessImplementationProvider, in: machO),
                                    configuration: configuration
                                )
                            }
                            if let requirementName {
                                configuration.indentString
                                requirementName
                                BreakLine()
                            }
                        }
                    }
                    Standard("}")
                } else {
                    Standard("{}")
                }
            } else {
                Space()
                Standard("{")

                var visitedNodes: OrderedSet<StructuralNodeReferenceKey> = []

                for resilientWitness in dumped.resilientWitnesses {
                    BreakLine()

                    if configuration.printMemberAddress, let implementationOffset = try? resilientWitness.implementationAddress(in: machO.context), let implementationAddressString = resilientWitness.implementationAddressString(in: machO) {
                        configuration.memberAddressComment(offset: implementationOffset, addressString: implementationAddressString)
                    }

                    if let witnessImplementationProvider = configuration.witnessImplementationProvider,
                       let implementationOffset = try? resilientWitness.implementationAddress(in: machO.context),
                       let recordKind = ConformanceWitnessSites.recordKind(of: try? resilientWitness.requirement(in: machO.context), in: machO) {
                        await WitnessImplementationLines.lines(
                            for: WitnessImplementationLines.answer(for: WitnessSite(location: .record(address: machO.address(forOffset: implementationOffset)), recordKind: recordKind), provider: witnessImplementationProvider, in: machO),
                            configuration: configuration
                        )
                    }

                    Indent(level: 1)

                    if let symbols = resilientWitness.implementationSymbols(in: machO), let node = Self.demangledSymbol(for: symbols, typeName: typeNameString, visitedNodes: visitedNodes, in: machO)?.demangledNode {
                        _ = visitedNodes.append(StructuralNodeReferenceKey(node))
                        try await demangleResolver.resolve(for: node)
                    } else if let requirement = try resilientWitness.requirement(in: machO.context) {

                        switch requirement {
                        case .symbol(let symbol):
                            try await SymbolicDemangler.demangleSymbolReference(for: symbol, in: machO).asyncMap { try await demangleResolver.resolve(for: $0) }
                        case .element(let element):
                            if let symbols = machO.symbols(offset: element.offset), let node = Self.demangledSymbol(for: symbols, typeName: typeNameString, visitedNodes: visitedNodes, in: machO)?.demangledNode {
                                _ = visitedNodes.append(StructuralNodeReferenceKey(node))
                                try await demangleResolver.resolve(for: node)
                            } else if let defaultImplementationSymbols = element.defaultImplementationSymbols(in: machO), let node = Self.demangledSymbol(for: defaultImplementationSymbols, typeName: typeNameString, visitedNodes: visitedNodes, in: machO)?.demangledNode {
                                _ = visitedNodes.append(StructuralNodeReferenceKey(node))
                                // Qualifies the address comment above
                                // (evolution proposal 0007): this witness
                                // resolved to a protocol-extension DEFAULT
                                // implementation, not code on the conforming
                                // type.
                                if configuration.printMemberAddress {
                                    InlineComment("protocol-extension default")
                                    Space()
                                }
                                try await demangleResolver.resolve(for: node)
                            } else if let implementationOffset = try? resilientWitness.implementationAddress(in: machO.context) {
                                // The witness's own code before the
                                // requirement's default: the default is what
                                // a conformance providing no witness gets.
                                FunctionDeclaration(machO.addressString(forOffset: implementationOffset).insertSubFunctionPrefix)
                            } else if let defaultImplementationOffset = try? element.defaultImplementationAddress(in: machO.context) {
                                FunctionDeclaration(machO.addressString(forOffset: defaultImplementationOffset).insertSubFunctionPrefix)
                            } else {
                                Error("Symbol not found")
                            }
                        }
                    } else if let implementationOffset = try? resilientWitness.implementationAddress(in: machO.context) {
                        FunctionDeclaration(machO.addressString(forOffset: implementationOffset).insertSubFunctionPrefix)
                    } else {
                        Error("Symbol not found")
                    }
                }

                BreakLine()

                Standard("}")
            }
        }
    }

    @SemanticStringBuilder
    package var typeName: SemanticString {
        get async throws {
            try await typeName(isFull: false)
        }
    }
    
    @SemanticStringBuilder
    package var fullTypeName: SemanticString {
        get async throws {
            try await typeName(isFull: true)
        }
    }
    
    @SemanticStringBuilder
    private func typeName(isFull: Bool) async throws -> SemanticString {
        try await dumped.dumpedTypeName(isFull: isFull, resolver: demangleResolver, in: machO.context)
    }

    @SemanticStringBuilder
    package var protocolName: SemanticString {
        get async throws {
            try await dumped.dumpedProtocolName(using: demangleResolver, in: machO.context)
        }
    }

    private func _requirementName(for requirement: ProtocolRequirement) async throws -> String? {
        guard let symbols = machO.symbols(offset: requirement.offset) else { return nil }
        for symbol in symbols {
            if let node = SymbolicDemangler.demangleSymbolReference(for: symbol, in: machO) {
                return await node.print(using: typeNameOptions)
            }
        }
        return nil
    }
    
    /// The first of `symbols` whose conformance names `typeName` and that no
    /// earlier witness claimed, answered from the index's grouping of the
    /// address by conforming type (evolution proposal
    /// `faster-lazy-definition-indexing`). `symbols` is what the index
    /// listed at its offset.
    package static func demangledSymbol(for symbols: Symbols, typeName: String, visitedNodes: borrowing OrderedSet<StructuralNodeReferenceKey> = [], in machO: MachO) -> DemangledSymbol? {
        for candidate in SwiftSymbolIndexStore.shared.symbols(for: symbols.offset, ownedBy: typeName, ownerKind: .conformingType, printedWith: .interfaceType, in: machO) {
            if !visitedNodes.contains(StructuralNodeReferenceKey(candidate.demangledNode)) {
                return candidate
            }
        }
        return nil
    }
}

