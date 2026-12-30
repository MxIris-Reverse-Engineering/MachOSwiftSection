import MachOKit

/// Rewrites the metadata of Swift 3.0 through 4.0.
///
/// The old records stay in the file, where nothing leads to them any more. A
/// descriptor has its new address in the `newAddresses` of whoever wrote it.
/// Its symbols go there with it.
struct Swift3MetadataRewriter: LegacyMetadataRewriter {
    let image: LegacyImage

    init(image: LegacyImage, dependencies: any LegacyDependencyProvider) {
        self.image = image
    }

    func rewrite() throws -> LegacyMetadataRewriteResult {
        let skippedRecords = SkippedRecordList(imagePath: image.machOFile.imagePath)

        // First everything is read,
        var symbolTableRewriter = SymbolTableRewriter(image: image, skippedRecords: skippedRecords)
        let mangling = try Swift3Mangling(of: image, symbolTable: symbolTableRewriter)
        let conformanceRecords = try Swift3ConformanceRecord.records(of: image, skippedRecords: skippedRecords)
        let fieldRecords = try Swift3FieldRecords(image: image, grammar: mangling.grammar, skippedRecords: skippedRecords)
        let finder = try Swift3TypeFinder(image: image, conformanceRecords: conformanceRecords, symbolTable: symbolTableRewriter, skippedRecords: skippedRecords)
        let graph = Swift3TypeGraph(finder: finder, image: image, mangling: mangling, skippedRecords: skippedRecords)
        let emitter = ContextEmitter(image: image)
        let fieldRewriter = Swift3FieldRewriter(
            records: fieldRecords,
            symbolTable: symbolTableRewriter,
            mangling: mangling,
            emitter: emitter,
            skippedRecords: skippedRecords
        )
        let contextRewriter = Swift3ContextRewriter(
            graph: graph,
            metadata: finder.metadata,
            mangling: mangling,
            fieldRecords: fieldRecords,
            fieldRewriter: fieldRewriter,
            emitter: emitter,
            skippedRecords: skippedRecords
        )
        let protocolRewriter = Swift3ProtocolRewriter(
            conformanceRecords: conformanceRecords,
            graph: graph,
            contextRewriter: contextRewriter,
            symbolTable: symbolTableRewriter,
            mangling: mangling,
            emitter: emitter,
            skippedRecords: skippedRecords
        )

        // then the new records are appended, with the old ones still in place.
        try contextRewriter.emitTypes()
        try protocolRewriter.emitRecords()

        // Only then does anything in the file change its target, and do the
        // lists get their `__swift5_*` names.
        try contextRewriter.moveReferences()
        try contextRewriter.writeTypeList()
        try fieldRewriter.placeSections()
        try protocolRewriter.moveReferences()

        // The names of the records go with them. A record is of one kind, so
        // no old address is in both of these.
        symbolTableRewriter.move(contextRewriter.newAddresses.merging(protocolRewriter.newAddresses) { first, _ in first })
        OldManglingNormalizer(mangling: mangling).renameSymbols(in: &symbolTableRewriter)
        try symbolTableRewriter.write()

        // No file of the time has these six, whatever is in it.
        return LegacyMetadataRewriteResult(
            unrecordedFacts: contextRewriter.unrecordedFacts
                .union(fieldRewriter.unrecordedFacts)
                .union(protocolRewriter.unrecordedFacts)
                .union([.methodOverrides, .virtualMethods, .protocolRequirements, .protocolConstraints, .retroactiveConformances, .escapingClosures]),
            skippedRecords: skippedRecords.records
        )
    }
}
