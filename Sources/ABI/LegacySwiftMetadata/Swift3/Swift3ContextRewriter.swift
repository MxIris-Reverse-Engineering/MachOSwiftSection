@_spi(Internals) import Demangling
import MachOBase
import MachOSwiftSection

/// Emits the types of a ``Swift3TypeGraph`` in the Swift 5 layout, with the
/// contexts their names say they are declared in, and then points the metadata
/// at them.
final class Swift3ContextRewriter {
    private struct ExtensionKey: Hashable {
        let moduleName: String
        let extendedTypeName: String
    }

    private static let listSection = "__swift5_types"

    private let image: LegacyImage
    private let graph: Swift3TypeGraph
    private let mangling: Swift3Mangling
    private let fieldRecords: Swift3FieldRecords
    private let fieldRewriter: Swift3FieldRewriter
    private let classObjects: Swift3ClassObjects
    private let emitter: ContextEmitter
    private let skippedRecords: SkippedRecordList
    /// Everything that has the distance to a descriptor in it.
    private let metadata: [Swift3TypeMetadata]

    /// The new records, by the address of the old one. Two old ones of one
    /// name have one new record.
    private(set) var newAddresses: [UInt64: UInt64] = [:]
    /// What turned out to be nowhere in the file.
    private(set) var unrecordedFacts: UnrecordedSwiftFacts = []

    private var extensionAddresses: [ExtensionKey: UInt64] = [:]
    /// The records of the Core Foundation classes, which no old record has a
    /// part in, each once and in the order they were asked for.
    private var coreFoundationClassAddresses: [UInt64] = []
    private var coreFoundationClassAddressesByDeclaration: [Node: UInt64] = [:]

    init(
        graph: Swift3TypeGraph,
        metadata: [Swift3TypeMetadata],
        mangling: Swift3Mangling,
        fieldRecords: Swift3FieldRecords,
        fieldRewriter: Swift3FieldRewriter,
        emitter: ContextEmitter,
        skippedRecords: SkippedRecordList
    ) {
        image = emitter.image
        self.graph = graph
        self.mangling = mangling
        self.fieldRecords = fieldRecords
        self.fieldRewriter = fieldRewriter
        self.emitter = emitter
        self.skippedRecords = skippedRecords
        let patterns = Swift3ContextRewriter.metadataInPatterns(of: graph, in: emitter.image)
        self.metadata = metadata + patterns
        classObjects = Swift3ClassObjects(image: emitter.image, mangling: mangling, graph: graph, metadata: metadata, patterns: patterns)
    }

    /// A pattern that cannot be read costs what it would have told, and that is
    /// little: nothing of it is in the new record.
    private static func metadataInPatterns(of graph: Swift3TypeGraph, in image: LegacyImage) -> [Swift3TypeMetadata] {
        graph.entriesInOrder.compactMap { entry in
            guard let patternAddress = entry.type.genericPatternAddress else { return nil }
            return try? Swift3TypeMetadata(inPatternAt: patternAddress, ofTypeAt: entry.type.address, isClass: entry.type.isClass, in: image)
        }
    }

    // MARK: - Emitting

    /// Appends the new records. The old ones and everything else in the file
    /// are left as they are, and can still be read.
    func emitTypes() throws {
        for entry in graph.entriesInOrder {
            newAddresses[entry.type.address] = try emit(entry)
        }
        for (address, addressOfFirst) in graph.duplicates {
            newAddresses[address] = newAddresses[addressOfFirst]
        }
    }

    private func emit(_ entry: Swift3TypeGraph.Entry) throws -> UInt64 {
        let type = entry.type
        let signature = entry.genericScope.signature
        if signature != nil {
            unrecordedFacts.insert(.genericRequirements)
        }
        let kind: TypeDescriptorSpecification.Kind = switch type.kind {
        case .structure(let fieldCount, let fieldOffsetVectorOffset):
            .structure(fieldCount: fieldCount, fieldOffsetVectorOffset: fieldOffsetVectorOffset)
        case .enumeration(let payloadCaseCountAndPayloadSizeOffset, let emptyCaseCount):
            .enumeration(payloadCaseCountAndPayloadSizeOffset: payloadCaseCountAndPayloadSizeOffset, emptyCaseCount: emptyCaseCount)
        case .class(let fieldCount, let fieldOffsetVectorOffset):
            try .class(classSpecification(of: entry, fieldCount: fieldCount, fieldOffsetVectorOffset: fieldOffsetVectorOffset))
        }
        return try emitter.typeDescriptor(TypeDescriptorSpecification(
            kind: kind,
            // Every image using a type imported from C has a descriptor of it.
            isUnique: !type.declaration.isImportedFromC,
            name: type.swiftName,
            importInfo: type.declaration.importInfo(swiftName: type.swiftName),
            parent: emitParent(of: type.declaration, in: entry.surroundings),
            accessFunction: type.accessFunction,
            fieldDescriptor: fieldRewriter.emitFieldDescriptor(of: type),
            // The pattern has another layout, and the cache is found by it.
            genericContext: signature.map { TypeDescriptorSpecification.GenericContext(signature: $0) }
        ))
    }

    /// The record of the Core Foundation class with the declaration, appended
    /// the first time it is asked for. Swift 5 has one in every image where the
    /// class conforms to something, and it says no more than the name.
    ///
    /// Called before ``writeTypeList()``, which lists it.
    func emitCoreFoundationClass(_ declaration: Swift3Declaration, swiftName: String) throws -> UInt64 {
        if let knownAddress = coreFoundationClassAddressesByDeclaration[declaration.node] {
            return knownAddress
        }
        let address = try emitter.typeDescriptor(TypeDescriptorSpecification(
            kind: .class(ClassSpecification(
                superclassName: nil,
                bounds: .fixed(negativeSizeInWords: 0, positiveSizeInWords: 0),
                areImmediateMembersNegative: false,
                immediateMemberCount: 0,
                fieldCount: 0,
                fieldOffsetVectorOffset: 0,
                vTable: nil
            )),
            isUnique: false,
            name: swiftName,
            importInfo: declaration.importInfo(swiftName: swiftName),
            parent: .direct(emitContext(for: graph.surroundings(of: declaration)))
        ))
        coreFoundationClassAddresses.append(address)
        coreFoundationClassAddressesByDeclaration[declaration.node] = address
        return address
    }

    /// The parent for the new record of a declaration, a type's or a
    /// protocol's: the context around it, and a private one's anonymous context
    /// in that. `surroundings` are the graph's for the declaration.
    ///
    /// Called once per declaration, after ``emitTypes()`` for a protocol's.
    func emitParent(of declaration: Swift3Declaration, in surroundings: Swift3TypeGraph.Surroundings) throws -> EmittedReference {
        let surroundingContext = try EmittedReference.direct(emitContext(for: surroundings))
        switch declaration.visibility {
        case .visible:
            return surroundingContext
        case .private(let mangledName):
            return try .direct(emitter.anonymousContext(parent: surroundingContext, mangledName: emitter.address(ofString: mangledName)))
        case .local(let mangledName):
            // The outer one is the function's. Without a name for the inner,
            // the type goes by the address of that.
            let functionContext = try EmittedReference.direct(emitter.anonymousContext(parent: surroundingContext))
            return try .direct(emitter.anonymousContext(parent: functionContext, mangledName: mangledName.map { try emitter.address(ofString: $0) }))
        }
    }

    private func emitContext(for surroundings: Swift3TypeGraph.Surroundings) throws -> UInt64 {
        switch surroundings {
        case .module(let name):
            return try emitter.module(named: name)
        case .type(let address):
            // The graph has the outer type first.
            guard let newAddress = newAddresses[address] else { throw image.outOfBounds(address) }
            return newAddress
        case .extension(let moduleName, let extendedTypeName, let genericScope):
            let key = ExtensionKey(moduleName: moduleName, extendedTypeName: extendedTypeName)
            if let extensionAddress = extensionAddresses[key] {
                return extensionAddress
            }
            let extensionAddress = try emitter.extensionContext(
                parent: .direct(emitter.module(named: moduleName)),
                extendedTypeName: emitter.address(ofString: extendedTypeName),
                genericSignature: genericScope.signature
            )
            extensionAddresses[key] = extensionAddress
            return extensionAddress
        }
    }

    // MARK: - Classes

    private func classSpecification(of entry: Swift3TypeGraph.Entry, fieldCount: UInt32, fieldOffsetVectorOffset: UInt32) throws -> ClassSpecification {
        let type = entry.type
        // Without the size, the class ends where what it adds would begin:
        // that is the one place in it readers look for.
        let bounds: Swift3ClassObjects.Bounds? = skippedRecords.reading(section: entry.section, address: type.address) {
            try classObjects.bounds(ofClassAt: type.address)
        } ?? nil
        let positiveSizeInWords = max(bounds?.positiveSizeInWords ?? 0, type.genericArgumentOffset)
        return try ClassSpecification(
            superclassName: superclassName(of: entry),
            bounds: .fixed(negativeSizeInWords: bounds?.negativeSizeInWords ?? Swift3ClassObjects.Bounds.headerSizeInWords, positiveSizeInWords: positiveSizeInWords),
            areImmediateMembersNegative: false,
            immediateMemberCount: positiveSizeInWords - type.genericArgumentOffset,
            fieldCount: fieldCount,
            fieldOffsetVectorOffset: fieldOffsetVectorOffset,
            // Recorded nowhere, see `UnrecordedSwiftFacts.virtualMethods`.
            vTable: nil
        )
    }

    /// The address of the superclass's mangled name; `nil` for a class without
    /// one, and for one whose superclass the file does not say.
    ///
    /// The field descriptor has it with its generic arguments, and has none for
    /// a class without. The class object has the class itself, and knows an
    /// Objective-C class by the name it has there, where Swift 4.0 spells the
    /// one it has in Swift. That is `FileManager` for what Swift 5 mangles as
    /// `NSFileManager`, and not every such name is known here.
    private func superclassName(of entry: Swift3TypeGraph.Entry) throws -> UInt64? {
        var problem: String?
        func reading<Result>(_ body: () throws -> Result?) -> Result? {
            do {
                return try body()
            } catch {
                problem = problem ?? SkippedRecordList.reason(of: error)
                return nil
            }
        }

        let type = entry.type
        let superclass = reading { try classObjects.superclass(ofClassAt: type.address) }
        var recordedSuperclass: String?
        if let fieldRecord = fieldRecords.record(of: type) {
            let superclassField = RecordFields<FieldDescriptor.Layout>(at: fieldRecord.address).address(of: \.superclass)
            if (try? image.uint32(at: superclassField)) == 0 {
                return nil
            }
            recordedSuperclass = reading {
                try image.relativeTarget(at: superclassField).map { try mangling.currentMangledType(for: image.string(at: $0)) }
            }
        }
        // A Swift class can have an Objective-C name as well, and an
        // Objective-C class generic arguments, and then only the field
        // descriptor tells.
        let isPlainObjectiveCClass = recordedSuperclass.map { $0.hasPrefix("So") && $0.hasSuffix("C") } ?? true
        if case .objectiveCClass(let name)? = superclass, isPlainObjectiveCClass, let nameAddress = try emitter.address(ofObjectiveCClassNamed: name) {
            return nameAddress
        }
        if let recordedSuperclass {
            return try emitter.address(ofString: recordedSuperclass)
        }
        switch superclass {
        case .runtimeRoot?:
            return nil
        case .swiftClass(let declarationNode)?:
            if let mangledType = Swift3Mangling.mangledType(declarationNode) {
                return try emitter.address(ofString: mangledType)
            }
            problem = problem ?? "the name of its superclass has no spelling in Swift 5"
        case .objectiveCClass(let name)?:
            problem = problem ?? "its superclass has the name '\(name)', which has no spelling here"
        case nil:
            break
        }
        // It would look like a class that has none, which a reader draws
        // conclusions from. Where nothing is damaged there is nothing to report
        // but that.
        unrecordedFacts.insert(.superclasses)
        if let problem {
            skippedRecords.append(section: entry.section, address: type.address, reason: "the class is kept without its superclass: \(problem)")
        }
        return nil
    }

    // MARK: - Moving references

    /// Writes the address of each new record into the metadata of its type,
    /// where the distance to the old one is, and null where there is no new
    /// record. The old ones can no longer be found from there afterwards.
    func moveReferences() throws {
        for typeMetadata in metadata {
            try image.setUInt64(newAddresses[typeMetadata.descriptorAddress] ?? 0, at: typeMetadata.descriptorSlot)
        }
    }

    /// Places the list of the types, each once and in the order the old
    /// records are in, and then the ones that had none.
    func writeTypeList() throws {
        let addresses = graph.entriesInOrder.map(\.type.address).sorted().compactMap { newAddresses[$0] } + coreFoundationClassAddresses
        guard !addresses.isEmpty else {
            // Nothing to list, but what is listed is not to be read again.
            if let oldList = image.section(named: Swift3TypeFinder.typeSection) {
                try image.placeSection(Self.listSection, insteadOf: Swift3TypeFinder.typeSection, at: oldList.address, size: 0)
            }
            return
        }
        let recordSize = RecordFields<TypeMetadataRecord.Layout>.size
        let kindMask: UInt32 = 0b11
        let listAddress = try image.allocate(addresses.count * recordSize)
        for (index, newAddress) in addresses.enumerated() {
            try image.setRelativeReference(at: listAddress + UInt64(index * recordSize), to: newAddress, flags: UInt32(TypeReferenceKind.directTypeDescriptor.rawValue), flagMask: kindMask)
        }
        try image.placeSection(Self.listSection, insteadOf: Swift3TypeFinder.typeSection, at: listAddress, size: addresses.count * recordSize)
    }
}

extension Swift3Declaration {
    /// What Swift 5 has beside `swiftName`, a type's name in Swift, to say which
    /// C declaration it is. Empty for a type that is not from C.
    fileprivate func importInfo(swiftName: String) -> TypeDescriptorSpecification.ImportInfo {
        guard isImportedFromC else { return TypeDescriptorSpecification.ImportInfo() }
        let nameNode = node.children.at(1)
        return TypeDescriptorSpecification.ImportInfo(
            abiName: name == swiftName ? nil : name,
            isCTypedef: node.kind == .typeAlias,
            relatedEntityName: nameNode?.kind == .relatedEntityDeclName ? nameNode?.children.first?.text : nil
        )
    }
}
