import MachOBase

/// Writes the field descriptors of the types of a Swift 3.0 to 4.0 image.
///
/// Writes none yet: every type reads as one without a field descriptor.
final class Swift3FieldRewriter {
    private let image: LegacyImage
    private let records: Swift3FieldRecords
    private let symbolTable: SymbolTableRewriter
    private let mangling: Swift3Mangling
    private let emitter: ContextEmitter
    private let skippedRecords: SkippedRecordList

    /// What turned out to be nowhere in the file.
    private(set) var unrecordedFacts: UnrecordedSwiftFacts = []

    /// `symbolTable` still has the symbols where the file has them.
    init(records: Swift3FieldRecords, symbolTable: SymbolTableRewriter, mangling: Swift3Mangling, emitter: ContextEmitter, skippedRecords: SkippedRecordList) {
        image = emitter.image
        self.records = records
        self.symbolTable = symbolTable
        self.mangling = mangling
        self.emitter = emitter
        self.skippedRecords = skippedRecords
    }

    /// Appends the field descriptor of `type` and returns its address, or `nil`
    /// when nothing in the file says what its fields are. Called once for each
    /// type, right before the type's own record is written.
    func emitFieldDescriptor(of type: Swift3NominalType) throws -> UInt64? {
        if type.fieldCount > 0 {
            unrecordedFacts.insert(.fieldTypes)
        }
        return nil
    }

    /// Places the section of the new field descriptors. Called once, when every
    /// record has been written.
    func placeSections() throws {}
}
