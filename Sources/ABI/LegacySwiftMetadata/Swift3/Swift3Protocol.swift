@_spi(Internals) import Demangling
import MachOBase
import MachOKit
import MachOSwiftSection

/// Where a conformance or a protocol refers to a protocol.
enum Swift3ProtocolReference {
    /// A record of this image, through the slot when there is one.
    case record(UInt64, slot: UInt64?)
    /// Another image's, whose symbol dyld binds into the slot.
    case external(symbolName: String, slot: UInt64)

    /// Follows `pointer`, read from `address`.
    init(_ pointer: RelativeIndirectableRawPointer, at address: UInt64, in context: LegacyImageContext) throws {
        guard let target = try context.targetAddress(of: pointer, at: address) else {
            throw UnreadableRecordError(reason: "it does not say which protocol it is to")
        }
        if pointer.isIndirect {
            try self.init(inSlotAt: target, in: context.image)
        } else {
            self = .record(target, slot: nil)
        }
    }

    /// Reads the pointer at `slot`. A new record refers to the slot itself,
    /// and has two low bits of that for flags.
    init(inSlotAt slot: UInt64, in image: LegacyImage) throws {
        guard slot.isMultiple(of: 4) else {
            throw UnreadableRecordError(reason: "a protocol is behind a pointer at \(slot.hexadecimalDescription), which is not aligned")
        }
        self = switch try image.pointerSlot(at: slot) {
        case .address(let address): .record(address, slot: slot)
        case .symbol(let symbolName): .external(symbolName: symbolName, slot: slot)
        case .null: throw UnreadableRecordError(reason: "a reference to a protocol leads to a null pointer at \(slot.hexadecimalDescription)")
        }
    }

    static func isObjectiveCProtocol(symbolName: String) -> Bool {
        symbolName.hasPrefix("_OBJC_PROTOCOL_$_")
    }
}

/// A Swift protocol's record in a Swift 3.0 to 4.0 image.
struct Swift3Protocol {
    let address: UInt64
    let declaration: Swift3Declaration
    let isClassConstrained: Bool
    let isResilient: Bool
    let isErrorProtocol: Bool
    /// The pointer slots of the protocols it refines.
    let inheritedProtocolSlots: [UInt64]

    /// Reads the record at `address`, which may be an Objective-C protocol's:
    /// the answer is `nil` then, as it is for an `@objc` protocol written in
    /// Swift. Swift 5 has no descriptor of either.
    init?(at address: UInt64, in image: LegacyImage, mangling: Swift3Mangling) throws {
        guard let descriptor = try Swift3ProtocolDescriptor.swiftProtocol(at: address, in: image.context) else { return nil }
        self.address = address
        isResilient = descriptor.flags.isResilient
        isErrorProtocol = descriptor.isErrorProtocol(in: mangling.grammar)

        guard let mangledNameAddress = try descriptor.mangledNameAddress(in: image.context) else {
            throw UnreadableRecordError(reason: "the protocol at \(address.hexadecimalDescription) has no name")
        }
        let mangledName = try image.string(at: mangledNameAddress)
        guard let protocolNode = try Self.protocolNode(in: mangling.node(mangledAs: mangledName)) else {
            throw UnreadableRecordError(reason: "'\(mangledName)' is not the name of a protocol")
        }
        declaration = try Swift3Declaration(protocolNode)

        let slots = try descriptor.inheritedProtocolSlots(in: image.context)
        inheritedProtocolSlots = slots.filter { !Self.isAnyObject(inSlotAt: $0, in: image) }
        isClassConstrained = descriptor.flags.classConstraint == .class || inheritedProtocolSlots.count < slots.count
    }

    /// Whether the slot leads to `AnyObject`. That was an `@objc` protocol of
    /// Swift 3, which every image naming it has a record of, and to refine it is
    /// to be constrained to classes now.
    private static func isAnyObject(inSlotAt slot: UInt64, in image: LegacyImage) -> Bool {
        // Any protocol at all may be there, and each begins with this.
        guard case .record(let address, _) = try? Swift3ProtocolReference(inSlotAt: slot, in: image),
              let protocolPrefix: ObjCProtocolPrefix = try? image.record(at: address),
              case .address(let nameAddress) = try? image.pointerSlot(at: protocolPrefix.address(of: \.name))
        else { return false }
        return (try? image.string(at: nameAddress)) == "_TtPs9AnyObject_"
    }

    /// The declaration of the protocol `node` is the type of: the tree of a
    /// mangled name, or a part of it. `nil` for one of anything else, or of
    /// several protocols.
    static func protocolNode(in node: Node) -> Node? {
        let wrapperKinds: Set<Node.Kind> = [.global, .typeMangling, .type, .protocolList, .typeList]
        var node = node
        while wrapperKinds.contains(node.kind) {
            guard node.children.count == 1, let child = node.children.first else { return nil }
            node = child
        }
        return node.kind == .protocol ? node : nil
    }
}

/// The Swift protocols of an image, of which there is no list, read before
/// anything is written.
///
/// The conformances lead to most, these to the ones they refine, and the
/// symbols to the rest.
struct Swift3ProtocolTable {
    struct Entry {
        let swiftProtocol: Swift3Protocol
        let surroundings: Swift3TypeGraph.Surroundings
        /// The section or table that led to it, or to the protocol refining
        /// it.
        let section: String
    }

    /// In the order of the file.
    private(set) var entries: [Entry] = []
    /// Descriptors with the name of another protocol, and that protocol's.
    /// Readers keep protocols by name, so there is one record for both.
    private(set) var duplicates: [UInt64: UInt64] = [:]

    private var results: [UInt64: Result<Entry?, any Error>] = [:]

    /// `swiftSymbols` are those the image defines.
    init(
        conformanceRecords: [Swift3ConformanceRecord],
        swiftSymbols: [SymbolTableRewriter.Symbol],
        graph: Swift3TypeGraph,
        image: LegacyImage,
        mangling: Swift3Mangling,
        skippedRecords: SkippedRecordList
    ) {
        var descriptors: [(address: UInt64, section: String)] = conformanceRecords.compactMap { conformanceRecord in
            // A conformance whose protocol cannot be read is reported as that.
            guard case .record(let address, _)? = try? conformanceRecord.protocolReference(in: image) else { return nil }
            return (address: address, section: Swift3ConformanceRecord.section)
        }
        // 3.x has the operator in front of the protocol, 4.0 at the end.
        descriptors += swiftSymbols
            .filter { $0.name.hasPrefix("__TMp") || $0.name.hasPrefix("__T0") && $0.name.hasSuffix("Mp") }
            .map { (address: $0.address, section: Swift3TypeFinder.symbolTable) }

        // Grows meanwhile. A protocol is looked at once, so protocols refining
        // one another come to an end.
        var foundEntries: [Entry] = []
        var position = 0
        while position < descriptors.count {
            let (address, section) = descriptors[position]
            position += 1
            guard results[address] == nil else { continue }
            let result = Result<Entry?, any Error> {
                try Swift3Protocol(at: address, in: image, mangling: mangling).map { swiftProtocol in
                    try Entry(swiftProtocol: swiftProtocol, surroundings: graph.surroundings(of: swiftProtocol.declaration), section: section)
                }
            }
            results[address] = result
            switch result {
            case .failure(let error):
                skippedRecords.append(section: section, address: address, error: error)
            case .success(.none):
                break
            case .success(let entry?):
                foundEntries.append(entry)
                for slot in entry.swiftProtocol.inheritedProtocolSlots {
                    guard case .record(let inheritedAddress, _)? = try? Swift3ProtocolReference(inSlotAt: slot, in: image) else { continue }
                    descriptors.append((address: inheritedAddress, section: section))
                }
            }
        }

        foundEntries.sort { $0.swiftProtocol.address < $1.swiftProtocol.address }
        var addressesByDeclaration: [Node: UInt64] = [:]
        for entry in foundEntries {
            let address = entry.swiftProtocol.address
            let declaration = entry.swiftProtocol.declaration
            if let knownAddress = addressesByDeclaration[declaration.node] {
                duplicates[address] = knownAddress
                skippedRecords.append(section: entry.section, address: address, reason: "it has the name of the protocol at \(knownAddress.hexadecimalDescription), \(declaration.name)")
                continue
            }
            addressesByDeclaration[declaration.node] = address
            entries.append(entry)
        }
    }

    /// The Swift protocol at the old `address`, or `nil` for an Objective-C
    /// one. Throws for one that cannot be read.
    func swiftProtocol(at address: UInt64) throws -> Swift3Protocol? {
        guard let result = results[address] else {
            throw UnreadableRecordError(reason: "the protocol at \(address.hexadecimalDescription) was not read")
        }
        return try result.get()?.swiftProtocol
    }
}
