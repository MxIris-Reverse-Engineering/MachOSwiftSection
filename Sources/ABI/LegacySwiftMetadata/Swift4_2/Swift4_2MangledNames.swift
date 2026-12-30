import Demangling
import MachOBase

/// A mangled name of a Swift 4.2 image, with the contexts it refers to by
/// address instead of spelling them out.
struct Swift4_2MangledName {
    struct Reference {
        enum Target {
            /// A context descriptor of this image.
            case context(UInt64)
            /// A pointer slot with the address of one.
            case slot(UInt64, context: UInt64)
            /// A pointer slot dyld fills with another image's descriptor.
            case externalSlot
        }

        /// Where the relative reference is, behind its control byte.
        let address: UInt64
        let target: Target

        /// The descriptor of this image it leads to.
        var context: UInt64? {
            switch target {
            case .context(let context), .slot(_, let context): context
            case .externalSlot: nil
            }
        }
    }

    let address: UInt64
    /// The name with the control byte of each reference and not the four bytes
    /// behind it, as the demangler takes it.
    let text: String
    let references: [Reference]
    /// Whether `text` is not what the file has at `address`, but what is to
    /// be read instead (see ``respellingRetroactiveConformances()``).
    var isRespelled = false

    /// The context a name consisting of a reference alone stands for.
    var solelyReferencedContext: UInt64? {
        text.utf8.count == 1 ? references.first?.context : nil
    }

    /// The contexts of this image the name cannot be read without.
    var referencedContexts: [UInt64] {
        references.compactMap(\.context)
    }
}

/// The mangled names of an image, each read once however many records share
/// it.
final class Swift4_2MangledNames {
    /// No compiler writes a longer one; a damaged file can have a whole
    /// section without a zero byte.
    private static let longestName = 1 << 16
    /// Nor one with as many references: every record with the name depends on
    /// each. The names of macOS 10.14.3 have three at most.
    private static let largestReferenceCount = 1 << 8
    private static let directContextReference: UInt8 = 0x01
    private static let indirectContextReference: UInt8 = 0x02
    private static let lastControlByte: UInt8 = 0x1F

    private let image: LegacyImage
    private var results: [UInt64: Result<Swift4_2MangledName, any Error>] = [:]
    private let shorteningBudget = Swift4_2ShorteningBudget()

    init(image: LegacyImage) {
        self.image = image
    }

    /// Every name read so far that could be.
    var readableNames: [Swift4_2MangledName] {
        results.values.compactMap { try? $0.get() }
    }

    func name(at address: UInt64) throws -> Swift4_2MangledName {
        if let result = results[address] {
            return try result.get()
        }
        let result = Result { try read(at: address) }
        results[address] = result
        return try result.get()
    }

    private func read(at address: UInt64) throws -> Swift4_2MangledName {
        var textBytes: [UInt8] = []
        var references: [Swift4_2MangledName.Reference] = []
        var position = address
        while true {
            guard position - address < UInt64(Self.longestName) else {
                throw UnreadableRecordError(reason: "the mangled name at \(address.hexadecimalDescription) has no end")
            }
            let byte = try image.byte(at: position)
            position += 1
            guard byte != 0 else { break }
            textBytes.append(byte)
            guard byte <= Self.lastControlByte else { continue }
            guard references.count < Self.largestReferenceCount else {
                throw UnreadableRecordError(reason: "the mangled name at \(address.hexadecimalDescription) refers to more types than any compiler wrote in one")
            }
            references.append(try reference(at: position, controlByte: byte))
            position += UInt64(MemoryLayout<Int32>.size)
        }
        return try Swift4_2MangledName(address: address, text: String(decoding: textBytes, as: UTF8.self), references: references).respellingRetroactiveConformances(within: shorteningBudget)
    }

    private func reference(at address: UInt64, controlByte: UInt8) throws -> Swift4_2MangledName.Reference {
        guard controlByte == Self.directContextReference || controlByte == Self.indirectContextReference else {
            throw UnreadableRecordError(reason: "the mangled name has a symbolic reference of an unknown kind, \(controlByte), at \(address.hexadecimalDescription)")
        }
        guard let target = try image.relativeTarget(at: address) else {
            throw UnreadableRecordError(reason: "the mangled name has a null symbolic reference at \(address.hexadecimalDescription)")
        }
        guard controlByte == Self.indirectContextReference else {
            return .init(address: address, target: .context(target))
        }
        return switch try image.pointerSlot(at: target) {
        case .address(let context): .init(address: address, target: .slot(target, context: context))
        case .symbol: .init(address: address, target: .externalSlot)
        case .null: throw UnreadableRecordError(reason: "the mangled name refers to a null pointer at \(target.hexadecimalDescription)")
        }
    }

    // MARK: - Writing

    /// Appends the names whose text is not the file's. ``name(at:)`` answers
    /// with the new name's address from then on, for the address of the old
    /// one: whoever refers to a name takes the address from the answer.
    func appendRespelledNames() throws {
        for address in results.keys.sorted() {
            guard let name = try? results[address]?.get(), name.isRespelled else { continue }
            results[address] = try .success(append(name))
        }
    }

    private func append(_ name: Swift4_2MangledName) throws -> Swift4_2MangledName {
        let referenceSize = MemoryLayout<Int32>.size
        let address = try image.allocate(name.text.utf8.count + name.references.count * referenceSize + 1)
        var remainingReferences = name.references[...]
        var references: [Swift4_2MangledName.Reference] = []
        var position = address
        for byte in name.text.utf8 {
            try image.setByte(byte, at: position)
            position += 1
            guard byte <= Self.lastControlByte, let reference = remainingReferences.popFirst() else { continue }
            try image.setRelativeReference(at: position, to: image.relativeTarget(at: reference.address))
            references.append(.init(address: position, target: reference.target))
            position += UInt64(referenceSize)
        }
        return Swift4_2MangledName(address: address, text: name.text, references: references)
    }

    /// Appends a mangled name that is a reference to `target` and nothing
    /// else, and returns its address. `target` is a descriptor as the old file
    /// has it, or a slot; it moves with the other names'.
    func appendReference(to target: UInt64, isIndirect: Bool) throws -> UInt64 {
        let address = try image.allocate(1 + MemoryLayout<Int32>.size + 1)
        try image.setByte(isIndirect ? Self.indirectContextReference : Self.directContextReference, at: address)
        try image.setRelativeReference(at: address + 1, to: target)
        // Read like the file's own names, so that it is moved like them.
        return try name(at: address).address
    }
}

/// Which nominal type a descriptor or a mangled name stands for, for a name
/// that spells the type out. Compilers do so for types imported from C, for
/// those with a standard abbreviation, and for some declared in another file.
struct Swift4_2NominalTypeName: Hashable {
    /// The C importer keeps a tag, a typedef and an Objective-C class of one
    /// name apart, and mangles an enum tag as a struct.
    enum Category: Hashable {
        case valueType
        case `class`
        case typedef
    }

    let category: Category
    let moduleName: String
    /// Outermost first.
    let typeNames: [String]

    init(category: Category, moduleName: String, typeNames: [String]) {
        self.category = category
        // The types the importer makes up have a module of their own in a
        // mangling, and in some records the importer's other one.
        self.moduleName = moduleName == cModule ? objcModule : moduleName
        self.typeNames = typeNames
    }

    /// `nil` for a mangling that is no nominal type, or one inside anything
    /// but a module and other nominal types.
    init?(mangledType: String) {
        guard let typeNode = try? demangleAsNodeTransient(mangledType, isType: true) else { return nil }
        self.init(typeNode)
    }

    /// As ``init(mangledType:)``. `nil` also for a private type and one inside
    /// a private type.
    init?(_ typeNode: Node) {
        var node = typeNode
        while node.kind == .type, let child = node.children.first {
            node = child
        }
        let category: Category
        switch node.kind {
        case .structure, .enum: category = .valueType
        case .class: category = .class
        case .typeAlias: category = .typedef
        default: return nil
        }

        var typeNames: [String] = []
        while node.kind != .module {
            guard [.structure, .enum, .class, .typeAlias].contains(node.kind),
                  let context = node.children.at(0),
                  let nameNode = node.children.at(1)
            else { return nil }
            if nameNode.kind == .identifier, let name = nameNode.text {
                typeNames.append(name)
            } else if nameNode.kind == .relatedEntityDeclName,
                      let relatedEntityName = nameNode.children.at(0)?.text,
                      let name = nameNode.children.at(1)?.text {
                typeNames.append(Self.typeName(name, relatedEntityName: relatedEntityName))
            } else {
                return nil
            }
            node = context
        }
        guard let moduleName = node.text else { return nil }
        self.init(category: category, moduleName: moduleName, typeNames: typeNames.reversed())
    }

    /// One element of ``typeNames``; a type made up by the importer has the
    /// name of the C declaration it is for.
    static func typeName(_ name: String, relatedEntityName: String?) -> String {
        relatedEntityName.map { "\(name)\0\($0)" } ?? name
    }
}
