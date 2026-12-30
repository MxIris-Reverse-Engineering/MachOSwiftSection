@_spi(Internals) import Demangling
import MachOBase
import MachOSwiftSection
import SwiftStdlibToolbox

extension Swift3Layout {
    /// A protocol, in the shape of an Objective-C one. Of its requirements it
    /// says nothing.
    struct ProtocolDescriptor {
        let isa: UInt64
        /// The mangled name of the type any value conforming to the protocol
        /// has, `_T07Drawing9Container_pD`, prefix included.
        let mangledName: UInt64
        /// The number of inherited protocols and a pointer to each.
        let inheritedProtocols: UInt64
        let requiredInstanceMethods: UInt64
        let requiredClassMethods: UInt64
        let optionalInstanceMethods: UInt64
        let optionalClassMethods: UInt64
        let instanceProperties: UInt64
        /// Always 72.
        let size: UInt32
        /// `ProtocolDescriptorFlags`, but for ``Swift3SpecialProtocolFlags``.
        let flags: UInt32
        /// What a resilient protocol has of its witness table, and no protocol
        /// of the time is one.
        let minimumWitnessTableSizeInWords: UInt16
        let defaultWitnessTableSizeInWords: UInt16
        let reserved: UInt32
    }

    /// What is in front of the metadata of a type imported from C that can be
    /// in several images, up to the metadata itself.
    struct ForeignMetadataHeader {
        /// The type's whole mangling, without a prefix.
        let name: UInt64
        let uniqueMetadata: UInt64
        let flags: UInt64
        let valueWitnessTable: UInt64
    }
}

/// The one part of a protocol's flags that has changed since: Swift 3 had a
/// number for `AnyObject` too, in front of the one for `Error`.
struct Swift3SpecialProtocolFlags {
    let rawValue: UInt32

    init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    @BitField(bits: 6..<10)
    private var specialProtocolNumber: UInt8

    func isErrorProtocol(in grammar: Swift3Mangling.Grammar) -> Bool {
        switch grammar {
        case .swift3: specialProtocolNumber == 2
        case .swift4: specialProtocolNumber == 1
        }
    }
}

/// Where a conformance or a protocol refers to a protocol.
enum Swift3ProtocolReference {
    /// A record of this image, through the slot when there is one.
    case record(UInt64, slot: UInt64?)
    /// Another image's, whose symbol dyld binds into the slot.
    case external(symbolName: String, slot: UInt64)

    /// Reads the relative reference at `address`.
    init(at address: UInt64, in image: LegacyImage) throws {
        guard let reference = try image.relativeReference(at: address, flagMask: LegacyImage.RelativeReference.indirectFlag) else {
            throw UnreadableRecordError(reason: "it does not say which protocol it is to")
        }
        if reference.isIndirect {
            try self.init(inSlotAt: reference.target, in: image)
        } else {
            self = .record(reference.target, slot: nil)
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
        let fields = RecordFields<Swift3Layout.ProtocolDescriptor>(at: address)
        let rawFlags = try image.uint32(at: fields.address(of: \.flags))
        let flags = ProtocolDescriptorFlags(rawValue: rawFlags)
        guard flags.isSwift, flags.dispatchStrategy != .objc else { return nil }
        self.address = address
        isResilient = flags.isResilient
        isErrorProtocol = Swift3SpecialProtocolFlags(rawValue: rawFlags).isErrorProtocol(in: mangling.grammar)

        guard case .address(let mangledNameAddress) = try image.pointerSlot(at: fields.address(of: \.mangledName)) else {
            throw UnreadableRecordError(reason: "the protocol at \(address.hexadecimalDescription) has no name")
        }
        let mangledName = try image.string(at: mangledNameAddress)
        guard let protocolNode = try Self.protocolNode(in: mangling.node(mangledAs: mangledName)) else {
            throw UnreadableRecordError(reason: "'\(mangledName)' is not the name of a protocol")
        }
        declaration = try Swift3Declaration(protocolNode)

        guard case .address(let listAddress) = try image.pointerSlot(at: fields.address(of: \.inheritedProtocols)) else {
            isClassConstrained = flags.classConstraint == .class
            inheritedProtocolSlots = []
            return
        }
        let pointerSize = MemoryLayout<UInt64>.size
        guard let inheritedProtocolCount = try Int(exactly: image.uint64(at: listAddress)) else {
            throw image.outOfBounds(listAddress)
        }
        let slots = try Array(image.recordAddresses(at: listAddress + UInt64(pointerSize), count: inheritedProtocolCount, stride: pointerSize))
        inheritedProtocolSlots = slots.filter { !Self.isAnyObject(inSlotAt: $0, in: image) }
        isClassConstrained = flags.classConstraint == .class || inheritedProtocolSlots.count < slots.count
    }

    /// Whether the slot leads to `AnyObject`. That was an `@objc` protocol of
    /// Swift 3, which every image naming it has a record of, and to refine it is
    /// to be constrained to classes now.
    private static func isAnyObject(inSlotAt slot: UInt64, in image: LegacyImage) -> Bool {
        guard case .record(let address, _) = try? Swift3ProtocolReference(inSlotAt: slot, in: image) else { return false }
        let fields = RecordFields<Swift3Layout.ProtocolDescriptor>(at: address)
        guard case .address(let nameAddress) = try? image.pointerSlot(at: fields.address(of: \.mangledName)) else { return false }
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
