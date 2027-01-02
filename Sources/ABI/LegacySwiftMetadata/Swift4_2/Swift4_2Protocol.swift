@_spi(Internals) import Demangling
import MachOBase
import MachOKit
import MachOSwiftSection

/// A Swift protocol's record in a Swift 4.2 image.
struct Swift4_2Protocol {
    struct Requirement {
        let kind: Swift4_2ProtocolRequirementKind
        let isInstance: Bool
        /// Set for a method, an initializer or an accessor of a resilient
        /// protocol.
        let dispatchThunk: UInt64?
        let defaultImplementation: UInt64?
    }

    /// The class every conforming type has to inherit from.
    enum Superclass {
        /// The descriptor of a Swift class of this image.
        case context(UInt64)
        case objectiveCClass(name: String)
    }

    static let section = "__swift4_protos"

    let address: UInt64
    let flags: ProtocolDescriptorFlags
    /// Where its mangled name is, `$S…P`, the private discriminator included.
    let mangledNameAddress: UInt64
    let moduleName: String
    let name: String
    let isPrivate: Bool
    /// The protocol as a mangled name spells it, `Type > Protocol`.
    let typeNode: Node
    /// The pointer slots of the protocols it refines.
    let inheritedProtocolSlots: [UInt64]
    /// `nil` in every file of a 4.2 compiler, which has a place for it and
    /// never wrote it.
    let superclass: Superclass?
    let requirements: [Requirement]
    /// Where the names of the associated types are, in one string.
    let associatedTypeNamesAddress: UInt64?
    /// By the place among the requirements.
    let associatedTypeNamesByRequirementIndex: [Int: String]

    /// Reads the record at `address`, which may be an Objective-C protocol's:
    /// the answer is `nil` then.
    init?(at address: UInt64, in image: LegacyImage) throws {
        let fields = RecordFields<Swift4_2Layout.ProtocolDescriptor>(at: address)
        let flags = ProtocolDescriptorFlags(rawValue: try image.uint32(at: fields.address(of: \.flags)))
        guard flags.isSwift else { return nil }
        self.address = address
        self.flags = flags

        guard case .address(let mangledNameAddress) = try image.pointerSlot(at: fields.address(of: \.mangledName)) else {
            throw UnreadableRecordError(reason: "the protocol at \(address.hexadecimalDescription) has no name")
        }
        self.mangledNameAddress = mangledNameAddress
        let mangledName = try image.string(at: mangledNameAddress)
        guard let protocolNode = Self.protocolNode(named: mangledName), let declaration = Self.declaration(of: protocolNode) else {
            throw UnreadableRecordError(reason: "'\(mangledName)' is not the name of a protocol")
        }
        typeNode = .createTransient(kind: .type, child: protocolNode)
        (moduleName, name, isPrivate) = declaration

        if case .address(let listAddress) = try image.pointerSlot(at: fields.address(of: \.inheritedProtocols)) {
            let pointerSize = MemoryLayout<UInt64>.size
            guard let inheritedProtocolCount = try Int(exactly: image.uint64(at: listAddress)) else {
                throw image.outOfBounds(listAddress)
            }
            inheritedProtocolSlots = try Array(image.recordAddresses(at: listAddress + UInt64(pointerSize), count: inheritedProtocolCount, stride: pointerSize))
        } else {
            inheritedProtocolSlots = []
        }

        superclass = try image.relativeTarget(at: fields.address(of: \.superclass)).map { try Self.superclass(ofClassObjectAt: $0, in: image) }

        let requirementCount = try Int(image.uint32(at: fields.address(of: \.requirementCount)))
        if requirementCount > 0 {
            guard let requirementsAddress = try image.relativeTarget(at: fields.address(of: \.requirements)) else {
                throw UnreadableRecordError(reason: "the protocol at \(address.hexadecimalDescription) does not say where its requirements are")
            }
            requirements = try image.recordAddresses(at: requirementsAddress, count: requirementCount, stride: RecordFields<Swift4_2Layout.ProtocolRequirement>.size).map {
                try Requirement(at: $0, in: image)
            }
        } else {
            requirements = []
        }

        // The names are in the order of the associated types among the
        // requirements.
        var associatedTypeNamesByRequirementIndex: [Int: String] = [:]
        associatedTypeNamesAddress = try image.relativeTarget(at: fields.address(of: \.associatedTypeNames))
        if let associatedTypeNamesAddress {
            var remainingNames = try image.string(at: associatedTypeNamesAddress).split(separator: " ")[...]
            for (requirementIndex, requirement) in requirements.enumerated() where requirement.kind == .associatedTypeAccessFunction {
                guard let associatedTypeName = remainingNames.popFirst() else { break }
                associatedTypeNamesByRequirementIndex[requirementIndex] = String(associatedTypeName)
            }
        }
        self.associatedTypeNamesByRequirementIndex = associatedTypeNamesByRequirementIndex
    }

    /// The record refers to the class's metadata, which for an Objective-C
    /// class is the class object.
    private static func superclass(ofClassObjectAt address: UInt64, in image: LegacyImage) throws -> Superclass {
        let fields = RecordFields<ClassMetadataObjCInterop.Layout>(at: address)
        let swiftClassFlags: UInt64 = 0b11
        guard try image.uint64(at: fields.address(of: \.data)) & swiftClassFlags != 0 else {
            return try .objectiveCClass(name: image.objectiveCClassName(at: address))
        }
        guard case .address(let context) = try image.pointerSlot(at: fields.address(of: \.descriptor)) else {
            throw UnreadableRecordError(reason: "the class at \(address.hexadecimalDescription), which conforming types have to inherit from, has no descriptor")
        }
        return .context(context)
    }

    /// `nil` for the name of anything but a protocol.
    private static func protocolNode(named mangledName: String) -> Node? {
        guard var node = try? demangleAsNodeTransient(mangledName) else { return nil }
        while node.kind == .global || node.kind == .type, let child = node.children.first {
            node = child
        }
        return node.kind == .protocol ? node : nil
    }

    private static func declaration(of protocolNode: Node) -> (moduleName: String, name: String, isPrivate: Bool)? {
        guard let moduleNode = protocolNode.children.at(0), moduleNode.kind == .module, let moduleName = moduleNode.text,
              let nameNode = protocolNode.children.at(1)
        else { return nil }
        if nameNode.kind == .identifier, let name = nameNode.text {
            return (moduleName, name, false)
        }
        if nameNode.kind == .privateDeclName, let name = nameNode.children.at(1)?.text {
            return (moduleName, name, true)
        }
        return nil
    }
}

extension Swift4_2Protocol.Requirement {
    fileprivate init(at address: UInt64, in image: LegacyImage) throws {
        let fields = RecordFields<Swift4_2Layout.ProtocolRequirement>(at: address)
        let flags = Swift4_2ProtocolRequirementFlags(rawValue: try image.uint32(at: fields.address(of: \.flags)))
        guard let kind = flags.kind else {
            throw UnreadableRecordError(reason: "the requirement at \(address.hexadecimalDescription) is of no kind Swift 4.2 has")
        }
        self.kind = kind
        isInstance = flags.isInstance
        dispatchThunk = try image.relativeTarget(at: fields.address(of: \.dispatchThunk))
        defaultImplementation = try image.relativeTarget(at: fields.address(of: \.defaultImplementation))
    }
}

/// The protocols a Swift 4.2 image refers to: its own, moved to the Swift 5
/// layout as they are asked for, and other images'.
///
/// A protocol of the image is only reserved here (``ReservedProtocol``): the
/// constraints naming it need its address, its module and its name. The rest
/// is written by ``Swift4_2ProtocolRewriter``, for each one asked for.
final class Swift4_2ProtocolTable {
    private enum Target {
        /// A record of this image, through the slot when there is one.
        case record(UInt64, slot: UInt64?)
        /// Another image's, whose symbol dyld binds into the slot.
        case external(symbolName: String, slot: UInt64)
    }

    private let image: LegacyImage
    private let emitter: ContextEmitter
    private let dependencies: any LegacyDependencyProvider

    private var results: [UInt64: Result<Swift4_2Protocol?, any Error>] = [:]
    private var externalProtocols: [String: Swift4_2Protocol?] = [:]

    /// The new records, by the address of the old one.
    private(set) var reservedProtocols: [UInt64: ReservedProtocol] = [:]
    /// Those with a new record, in the order they were asked for.
    private(set) var reservedProtocolsInOrder: [Swift4_2Protocol] = []

    init(emitter: ContextEmitter, dependencies: any LegacyDependencyProvider) {
        self.image = emitter.image
        self.emitter = emitter
        self.dependencies = dependencies
    }

    // MARK: - Protocols of the image

    /// The Swift protocol at `address`, or `nil` for an Objective-C one.
    func swiftProtocol(at address: UInt64) throws -> Swift4_2Protocol? {
        if let result = results[address] {
            return try result.get()
        }
        let result = Result { try Swift4_2Protocol(at: address, in: image) }
        results[address] = result
        return try result.get()
    }

    /// The new record of `swiftProtocol`, one however often it is asked for.
    func reservedProtocol(for swiftProtocol: Swift4_2Protocol) throws -> ReservedProtocol {
        if let reservedProtocol = reservedProtocols[swiftProtocol.address] {
            return reservedProtocol
        }
        let module = try EmittedReference.direct(emitter.module(named: swiftProtocol.moduleName))
        // Swift 5 gives a private protocol a context of its own. The old
        // record has the private discriminator in the protocol's name.
        let parent = try swiftProtocol.isPrivate
            ? EmittedReference.direct(emitter.anonymousContext(parent: module, mangledName: swiftProtocol.mangledNameAddress))
            : module
        let reservedProtocol = try emitter.reserveProtocol(ProtocolSpecification(
            name: swiftProtocol.name,
            parent: parent,
            isClassConstrained: swiftProtocol.flags.classConstraint == .class,
            isResilient: swiftProtocol.flags.isResilient,
            isErrorProtocol: swiftProtocol.flags.specialProtocolKind == .some(.error),
            signatureRequirementCapacity: swiftProtocol.inheritedProtocolSlots.count + 1,
            requirementCount: swiftProtocol.requirements.count
        ))
        reservedProtocols[swiftProtocol.address] = reservedProtocol
        reservedProtocolsInOrder.append(swiftProtocol)
        return reservedProtocol
    }

    // MARK: - References

    /// The protocol the relative reference at `address` leads to, as a new
    /// record refers to it.
    func reference(at address: UInt64) throws -> ProtocolReference {
        try reference(to: image.context.readElement(at: Int(address)), at: address)
    }

    /// The protocol `pointer`, read from `address`, leads to.
    func reference(to pointer: RelativeIndirectableRawPointer, at address: UInt64) throws -> ProtocolReference {
        try reference(to: target(of: pointer, at: address))
    }

    /// The protocol whose address is in the slot, one a protocol refines.
    func reference(toProtocolInSlotAt slot: UInt64) throws -> ProtocolReference {
        try reference(to: target(inSlotAt: slot))
    }

    /// Whether the protocol in the slot is known to admit classes only: an
    /// Objective-C protocol, or a Swift protocol whose record can be read.
    func isKnownToRequireClass(protocolInSlotAt slot: UInt64) -> Bool {
        do {
            switch try target(inSlotAt: slot) {
            case .external(let symbolName, _):
                return Self.isObjectiveCProtocol(symbolName) || externalProtocol(named: symbolName)?.flags.classConstraint == .class
            case .record(let protocolAddress, _):
                guard let swiftProtocol = try self.swiftProtocol(at: protocolAddress) else { return true }
                return swiftProtocol.flags.classConstraint == .class
            }
        } catch {
            return false
        }
    }

    private static func isObjectiveCProtocol(_ symbolName: String) -> Bool {
        symbolName.hasPrefix("_OBJC_PROTOCOL_$_")
    }

    private func reference(to target: Target) throws -> ProtocolReference {
        switch target {
        case .external(let symbolName, let slot):
            return Self.isObjectiveCProtocol(symbolName) ? .objectiveC(.indirect(throughSlotAt: slot)) : .swift(.indirect(throughSlotAt: slot))
        case .record(let protocolAddress, let slot):
            if let swiftProtocol = try self.swiftProtocol(at: protocolAddress) {
                return try .swift(.direct(reservedProtocol(for: swiftProtocol).address))
            }
            if let slot {
                return .objectiveC(.indirect(throughSlotAt: slot))
            }
            return .objectiveC(.direct(protocolAddress))
        }
    }

    /// The associated type a step of an associated type path stands for.
    func associatedType(of step: Swift4_2AssociatedTypeReference) throws -> GenericParameterMangling.AssociatedType {
        let requirementIndex = Int(step.requirementIndex)
        let swiftProtocol: Swift4_2Protocol
        switch try target(of: step.protocolDescriptor, at: step.address(of: \.protocolDescriptor)) {
        case .record(let address, _):
            guard let ownProtocol = try self.swiftProtocol(at: address) else {
                throw UnreadableRecordError(reason: "an associated type belongs to the Objective-C protocol at \(address.hexadecimalDescription)")
            }
            swiftProtocol = ownProtocol
        case .external(let symbolName, _):
            guard let externalProtocol = externalProtocol(named: symbolName) else {
                throw UnreadableRecordError(reason: "the name of an associated type is in another image, with the protocol \(symbolName)")
            }
            swiftProtocol = externalProtocol
        }
        guard let associatedTypeName = swiftProtocol.associatedTypeNamesByRequirementIndex[requirementIndex] else {
            throw UnreadableRecordError(reason: "requirement \(requirementIndex) of the protocol \(swiftProtocol.name) is no associated type with a name")
        }
        return GenericParameterMangling.AssociatedType(name: associatedTypeName, protocolNode: swiftProtocol.typeNode)
    }

    /// A reference whose distance leaves two bits for flags, which is what the
    /// new one needs: a target that is not aligned is not a protocol.
    private func target(of pointer: RelativeIndirectableRawPointer, at address: UInt64) throws -> Target {
        guard let targetAddress = try image.context.targetAddress(of: pointer, at: address) else {
            throw UnreadableRecordError(reason: "a reference to a protocol at \(address.hexadecimalDescription) is null")
        }
        guard targetAddress.isMultiple(of: 4) else {
            throw UnreadableRecordError(reason: "a reference to a protocol leads to \(targetAddress.hexadecimalDescription), which is not aligned")
        }
        guard pointer.isIndirect else {
            return .record(targetAddress, slot: nil)
        }
        return try target(inSlotAt: targetAddress)
    }

    /// A new record refers to the slot, which therefore has to leave the same
    /// two bits.
    private func target(inSlotAt slot: UInt64) throws -> Target {
        guard slot.isMultiple(of: 4) else {
            throw UnreadableRecordError(reason: "a protocol is behind a pointer at \(slot.hexadecimalDescription), which is not aligned")
        }
        switch try image.pointerSlot(at: slot) {
        case .address(let protocolAddress):
            return .record(protocolAddress, slot: slot)
        case .symbol(let symbolName):
            return .external(symbolName: symbolName, slot: slot)
        case .null:
            throw UnreadableRecordError(reason: "a reference to a protocol leads to a null pointer at \(slot.hexadecimalDescription)")
        }
    }

    // MARK: - Protocols of other images

    private func externalProtocol(named symbolName: String) -> Swift4_2Protocol? {
        if let knownAnswer = externalProtocols[symbolName] {
            return knownAnswer
        }
        // Any image may define the symbol; its name holds the module's, so at
        // most one does.
        let externalProtocol = image.machOFile.dependencies.lazy
            .compactMap { self.dependencies.image(installedAt: $0.dylib.name) }
            .compactMap { Self.exportedProtocol(named: symbolName, of: $0) }
            .first
        externalProtocols.updateValue(externalProtocol, forKey: symbolName)
        return externalProtocol
    }

    private static func exportedProtocol(named symbolName: String, of image: LegacyImage) -> Swift4_2Protocol? {
        guard let layoutVersion = try? SwiftMetadataLayoutVersion.detected(in: image.machOFile), layoutVersion == .v4_2,
              let textSegment = image.segments.first(where: { $0.name == "__TEXT" }),
              // Counted from the header, which `__TEXT` starts with.
              let symbolOffset = image.machOFile.exportTrie?.search(by: symbolName)?.offset
        else { return nil }
        let address = textSegment.address &+ UInt64(bitPattern: Int64(symbolOffset))
        return try? Swift4_2Protocol(at: address, in: image)
    }
}
