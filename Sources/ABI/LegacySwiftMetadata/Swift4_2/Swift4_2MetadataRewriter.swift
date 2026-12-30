import MachOKit

/// Rewrites the metadata of Swift 4.2.
///
/// Contexts and types are rewritten. Protocols are only reserved where a
/// constraint names one, and `__swift4_protos` and `__swift4_proto` keep their
/// names: under `__swift5_*` their old records would be read as garbage.
struct Swift4_2MetadataRewriter: LegacyMetadataRewriter {
    private static let rewrittenSections = ["types", "fieldmd", "typeref", "reflstr", "builtin", "capture", "assocty"]

    let image: LegacyImage
    let dependencies: any LegacyDependencyProvider

    init(image: LegacyImage, dependencies: any LegacyDependencyProvider) {
        self.image = image
        self.dependencies = dependencies
    }

    func rewrite() throws -> LegacyMetadataRewriteResult {
        let skippedRecords = SkippedRecordList(imagePath: image.machOFile.imagePath)

        // First everything is read,
        let names = Swift4_2MangledNames(image: image)
        let typeList = try Swift4_2TypeList(image: image, skippedRecords: skippedRecords)
        let reflectionRecords = try Swift4_2ReflectionRecords(image: image, names: names, skippedRecords: skippedRecords)
        let graph = Swift4_2ContextGraph(image: image, names: names)
        typeList.addContexts(to: graph)
        reflectionRecords.addContexts(to: graph)
        graph.readReachableContexts()
        for address in graph.addresses {
            guard let failure = graph.failures[address] else { continue }
            skippedRecords.append(section: failure.section, address: address, reason: failure.reason)
        }

        // then the new records are appended, with the old ones still in place,
        let emitter = ContextEmitter(image: image)
        let contextRewriter = Swift4_2ContextRewriter(
            graph: graph,
            names: names,
            reflectionRecords: reflectionRecords,
            protocols: Swift4_2ProtocolTable(emitter: emitter, dependencies: dependencies),
            emitter: emitter,
            skippedRecords: skippedRecords
        )
        try contextRewriter.emitContexts()

        // and only then does anything in the file change its target.
        try reflectionRecords.dropUnreadableNames(using: graph)
        try contextRewriter.moveReferences()
        try typeList.write(newAddresses: contextRewriter.newAddresses)
        for name in Self.rewrittenSections where image.section(named: "__swift4_\(name)") != nil {
            try image.renameSection("__swift4_\(name)", to: "__swift5_\(name)")
        }
        return LegacyMetadataRewriteResult(
            unrecordedFacts: contextRewriter.unrecordedFacts.union(.methodOverrides),
            skippedRecords: skippedRecords.records
        )
    }
}
