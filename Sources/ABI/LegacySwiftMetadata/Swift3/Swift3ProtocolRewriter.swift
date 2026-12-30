import MachOBase

/// Writes the protocols and the conformances of a Swift 3.0 to 4.0 image.
///
/// Writes none yet, and leaves `__swift2_proto` its name: under `__swift5_*`
/// the old records would be read as garbage.
final class Swift3ProtocolRewriter {
    private let image: LegacyImage
    private let conformanceRecords: [Swift3ConformanceRecord]
    private let graph: Swift3TypeGraph
    private let contextRewriter: Swift3ContextRewriter
    private let symbolTable: SymbolTableRewriter
    private let mangling: Swift3Mangling
    private let emitter: ContextEmitter
    private let skippedRecords: SkippedRecordList

    /// The new records of protocols and conformances, by the address of the
    /// old one.
    private(set) var newAddresses: [UInt64: UInt64] = [:]
    /// What turned out to be nowhere in the file.
    private(set) var unrecordedFacts: UnrecordedSwiftFacts = []

    /// Reads what it is to write; nothing has been written yet. `symbolTable`
    /// still has the symbols where the file has them.
    init(
        conformanceRecords: [Swift3ConformanceRecord],
        graph: Swift3TypeGraph,
        contextRewriter: Swift3ContextRewriter,
        symbolTable: SymbolTableRewriter,
        mangling: Swift3Mangling,
        emitter: ContextEmitter,
        skippedRecords: SkippedRecordList
    ) {
        image = emitter.image
        self.conformanceRecords = conformanceRecords
        self.graph = graph
        self.contextRewriter = contextRewriter
        self.symbolTable = symbolTable
        self.mangling = mangling
        self.emitter = emitter
        self.skippedRecords = skippedRecords
    }

    /// Appends the new records. The types have theirs already.
    func emitRecords() throws {}

    /// Points what refers to an old record at the new one, and places the lists
    /// of the protocols and of the conformances.
    func moveReferences() throws {}
}
