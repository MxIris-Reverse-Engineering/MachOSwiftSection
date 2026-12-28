import Semantic
import SwiftDeclaration
@_spi(Support) import SwiftPrinting

extension SwiftDeclarationPrinter {
    /// One block of an entry's interface. Empty when the exported-only filter
    /// leaves the definition out.
    ///
    /// Install the export filter scope
    /// (`installExportFilterScope(types:protocols:)`) before a print the
    /// filter takes part in: only the indexer's tables say whether an
    /// extension's target is exported.
    @_spi(Support)
    public func printDefinition(_ definition: SwiftInterfaceDefinition) async throws -> SemanticString {
        switch definition {
        case .type(let typeDefinition):
            try await printTypeDefinition(typeDefinition)
        case .protocol(let protocolDefinition):
            try await printProtocolDefinition(protocolDefinition)
        case .extension(let extensionDefinition):
            try await printExtensionDefinition(extensionDefinition)
        case .objcProtocol(let objcProtocolDefinition):
            try await printObjCProtocolDefinition(objcProtocolDefinition)
        case .objcCategoryConformance(let conformance, let isNotExported):
            // The printer never sees the filter's verdict on a category
            // conformance, which has no descriptor: without this a filtered
            // print would keep it.
            if let visibility = exportFilterVisibility(excluded: isNotExported && evaluatesExportFilter) {
                try await printObjCCategoryConformance(conformance).visible(under: visibility)
            } else {
                SemanticString()
            }
        }
    }

    /// The blocks one after another, a blank line between two. A block that
    /// prints nothing takes no blank line, so an entry the exported-only
    /// filter leaves out whole prints as nothing. In a marked print a blank
    /// line is visible only when a block on either side of it is.
    @_spi(Support)
    public func printDefinitions(_ definitions: [SwiftInterfaceDefinition]) async throws -> SemanticString {
        var definitionPrints: [SemanticString] = []
        definitionPrints.reserveCapacity(definitions.count)
        for definition in definitions {
            definitionPrints.append(try await printDefinition(definition))
        }
        return definitionPrints.joined(separator: SemanticString(stringLiteral: "\n\n"))
    }
}
