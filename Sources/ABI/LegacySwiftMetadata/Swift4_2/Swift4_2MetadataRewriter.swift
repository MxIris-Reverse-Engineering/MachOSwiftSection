import MachOKit

/// Rewrites the metadata of Swift 4.2.
///
/// The old records stay in the file, where nothing leads to them any more. A
/// descriptor has its new address in the `newAddresses` of whoever wrote it:
/// ``Swift4_2ContextRewriter``, ``Swift4_2ProtocolRewriter`` and
/// ``Swift4_2ConformanceRewriter``. Its symbols go there with it.
struct Swift4_2MetadataRewriter: LegacyMetadataRewriter {
    private static let sections = ["types", "protos", "proto", "fieldmd", "typeref", "reflstr", "builtin", "capture", "assocty"]

    let image: LegacyImage
    let dependencies: any LegacyDependencyProvider

    init(image: LegacyImage, dependencies: any LegacyDependencyProvider) {
        self.image = image
        self.dependencies = dependencies
    }

    func rewrite() throws -> LegacyMetadataRewriteResult {
        let skippedRecords = SkippedRecordList(imagePath: image.machOFile.imagePath)

        // First everything is read,
        var symbolTableRewriter = SymbolTableRewriter(image: image, skippedRecords: skippedRecords)
        let names = Swift4_2MangledNames(image: image)
        let typeList = try Swift4_2TypeList(image: image, skippedRecords: skippedRecords)
        let protocolList = try Swift4_2DescriptorList(section: Swift4_2Protocol.section, image: image, skippedRecords: skippedRecords)
        let conformanceList = try Swift4_2DescriptorList(section: Swift4_2Conformance.section, image: image, skippedRecords: skippedRecords)
        let reflectionRecords = try Swift4_2ReflectionRecords(image: image, names: names, skippedRecords: skippedRecords)
        let graph = Swift4_2ContextGraph(image: image, names: names, reflectionRecords: reflectionRecords)
        let emitter = ContextEmitter(image: image)
        let protocols = Swift4_2ProtocolTable(emitter: emitter, dependencies: dependencies)
        let contextRewriter = Swift4_2ContextRewriter(
            graph: graph,
            names: names,
            reflectionRecords: reflectionRecords,
            protocols: protocols,
            emitter: emitter,
            skippedRecords: skippedRecords
        )
        let protocolRewriter = Swift4_2ProtocolRewriter(
            list: protocolList,
            protocols: protocols,
            graph: graph,
            names: names,
            emitter: emitter,
            skippedRecords: skippedRecords
        )
        let conformanceRewriter = Swift4_2ConformanceRewriter(
            list: conformanceList,
            graph: graph,
            contextRewriter: contextRewriter,
            protocols: protocols,
            emitter: emitter,
            skippedRecords: skippedRecords
        )
        typeList.addContexts(to: graph)
        protocolRewriter.addContexts()
        conformanceRewriter.addContexts()
        reflectionRecords.addContexts(to: graph)
        graph.readReachableContexts(namedIn: symbolTableRewriter)
        for address in graph.addresses {
            guard let failure = graph.failures[address] else { continue }
            skippedRecords.append(section: failure.section, address: address, reason: failure.reason)
        }

        // then the new records are appended, with the old ones still in place.
        // The protocols come last, because all others may refer to one.
        try names.appendRespelledNames()
        try contextRewriter.emitContexts()
        try conformanceRewriter.emitConformances()
        try protocolRewriter.emitProtocols()

        // Only then does anything in the file change its target.
        try reflectionRecords.updateNameReferences(using: graph)
        try contextRewriter.moveReferences()
        try conformanceRewriter.moveReferences()
        try typeList.write(newAddresses: contextRewriter.newAddresses)
        try protocolList.write(newAddresses: protocolRewriter.newAddresses)

        // The names of requirements are made of those of functions, so these
        // come first.
        Swift4_2SymbolRespeller().renameSymbols(in: &symbolTableRewriter)

        // The names of the records go with them. A record is of one kind, so
        // no old address is in two of these.
        let newAddresses = contextRewriter.newAddresses
            .merging(protocolRewriter.newAddresses) { first, _ in first }
            .merging(conformanceRewriter.newAddresses) { first, _ in first }
        let requirementSymbols = try Swift4_2RequirementSymbols(image: image).symbols(for: protocolRewriter.dispatchThunks, namedIn: symbolTableRewriter)
        symbolTableRewriter.move(newAddresses)
        symbolTableRewriter.add(requirementSymbols)
        try symbolTableRewriter.write()

        for name in Self.sections where image.section(named: "__swift4_\(name)") != nil {
            try image.renameSection("__swift4_\(name)", to: "__swift5_\(name)")
        }
        // No file of the time has these four, whatever is in it.
        return LegacyMetadataRewriteResult(
            unrecordedFacts: contextRewriter.unrecordedFacts
                .union(conformanceRewriter.unrecordedFacts)
                .union(reflectionRecords.unrecordedFacts)
                .union([.methodOverrides, .protocolConstraints, .retroactiveConformances, .requirementNames]),
            skippedRecords: skippedRecords.records
        )
    }
}
