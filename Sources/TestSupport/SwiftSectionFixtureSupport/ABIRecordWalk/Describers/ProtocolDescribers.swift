import Foundation
import MachOFoundation
import MachOKit
@testable import MachOSwiftSection

extension ABIRecordWalker {
    /// A protocol descriptor: its counts, its flags and the names of its
    /// associated types, with the `Protocol` read from it — the requirement
    /// signature and requirements its trailing objects carry.
    func describe(_ descriptor: ProtocolDescriptor) -> ABIRecord {
        makeRecord("ProtocolDescriptor", at: descriptor.offset) { record in
            record.position("offset") { descriptor.offset }
            record.layout { descriptor.layout }
            record.value("name") { try descriptor.name(in: context) }
            record.value("associatedTypes") { try descriptor.associatedTypes(in: context) }
            record.child {
                guard let protocolFlags = descriptor.layout.flags.kindSpecificFlags?.protocolFlags else { return nil }
                return describe(protocolFlags)
            }
            record.child { describe(try `Protocol`(descriptor: descriptor, in: context)) }
            record.child { describe(ProtocolDescriptorRef.forSwift(protocolReferenceStorage(forOffset: descriptor.offset))) }
        }
    }

    /// The protocol a descriptor describes, with its requirement signature
    /// and its requirements read from the descriptor's trailing objects.
    func describe(_ protocolType: MachOSwiftSection.`Protocol`) -> ABIRecord {
        makeRecord("Protocol", at: protocolType.descriptor.offset) { record in
            record.position("descriptor") { protocolType.descriptor.offset }
            record.value("name") { protocolType.name }
            record.bits("protocolFlags") { protocolType.protocolFlags.rawValue }
            record.value("numberOfRequirementsInSignature") { protocolType.numberOfRequirementsInSignature }
            record.value("numberOfRequirements") { protocolType.numberOfRequirements }
            record.value("readsTheSameFromItsDescriptor") {
                let reread = try `Protocol`(descriptor: protocolType.descriptor, in: context)
                return reread.name == protocolType.name
                    && reread.requirements.map(\.offset) == protocolType.requirements.map(\.offset)
                    && reread.requirementInSignatures.map(\.descriptor.offset) == protocolType.requirementInSignatures.map(\.descriptor.offset)
            }
            record.value("requirementInSignatures") {
                protocolType.requirementInSignatures.map { requirement in
                    ABIRecordValue.record(genericRequirementSummary(requirement.descriptor, resolvedContent: requirement.content))
                }
            }
            record.child { protocolType.baseRequirement.map { describe($0) } }
            record.children { protocolType.requirements.map { describe($0) } }
        }
    }

    func describe(_ flags: ProtocolContextDescriptorFlags) -> ABIRecord {
        makeRecord("ProtocolContextDescriptorFlags", at: nil) { record in
            record.bits("rawValue") { flags.rawValue }
            record.value("isResilient") { flags.isResilient }
            record.described("classConstraint") { flags.classConstraint }
            record.described("specialProtocolKind") { flags.specialProtocolKind }
            record.value("rebuildsFromRawValue") { ProtocolContextDescriptorFlags(rawValue: flags.rawValue) == flags }
        }
    }

    /// The slot before the first requirement, which a witness table's
    /// requirement offsets are measured from.
    func describe(_ baseRequirement: ProtocolBaseRequirement) -> ABIRecord {
        makeRecord("ProtocolBaseRequirement", at: baseRequirement.offset) { record in
            record.position("offset") { baseRequirement.offset }
            record.layout { baseRequirement.layout }
        }
    }

    func describe(_ requirement: ProtocolRequirement) -> ABIRecord {
        makeRecord("ProtocolRequirement", at: requirement.offset) { record in
            record.position("offset") { requirement.offset }
            record.layout { requirement.layout }
            record.position("defaultImplementationOffset") { requirement.defaultImplementationOffset }
            record.position("defaultImplementationAddress") { try requirement.defaultImplementationAddress(in: context) }
            record.child { describe(requirement.layout.flags) }
        }
    }

    func describe(_ flags: ProtocolRequirementFlags) -> ABIRecord {
        makeRecord("ProtocolRequirementFlags", at: nil) { record in
            record.bits("rawValue") { flags.rawValue }
            record.described("kind") { flags.kind }
            record.value("isInstance") { flags.isInstance }
            record.value("containsIsInstance") { flags.contains(ProtocolRequirementFlags.isInstance) }
            record.value("containsMaybeAsync") { flags.contains(ProtocolRequirementFlags.maybeAsync) }
            record.value("isCoroutine") { flags.isCoroutine }
            record.value("isAsync") { flags.isAsync }
            record.value("rebuildsFromRawValue") { ProtocolRequirementFlags(rawValue: flags.rawValue) == flags }
        }
    }

    /// An entry of `__swift5_protos`: a relative pointer to one protocol
    /// descriptor of the image.
    func describe(_ protocolRecord: ProtocolRecord) -> ABIRecord {
        makeRecord("ProtocolRecord", at: protocolRecord.offset) { record in
            record.position("offset") { protocolRecord.offset }
            record.layout { protocolRecord.layout }
            record.position("protocolDescriptor") { try protocolRecord.protocolDescriptor(in: context)?.offset }
        }
    }

    /// The Objective-C `protocol_t` a Swift requirement names, read as far
    /// as Swift reads it: its name.
    ///
    /// The record has no position: the requirement reaches it through a
    /// protocol reference the Objective-C runtime rewrites at load time, so
    /// the loaded image's reader lands on the runtime's canonical protocol
    /// while the file's lands on the image's own copy. Both name the same
    /// protocol.
    func describe(_ prefix: ObjCProtocolPrefix) -> ABIRecord {
        makeRecord("ObjCProtocolPrefix", at: nil) { record in
            record.layout { prefix.layout }
            record.value("name") { try prefix.name(in: context) }
            record.value("mangledName") { describe(try prefix.mangledName(in: context)) }
            record.value("readsTheSameAtItsOffset") {
                let reread = try ObjCProtocolPrefix.resolve(at: try context.addressFromOffset(prefix.offset), in: context)
                return try reread.name(in: context) == prefix.name(in: context)
            }
            record.child { describe(ProtocolDescriptorRef.forObjC(protocolReferenceStorage(forOffset: prefix.offset))) }
        }
    }

    /// The tagged protocol pointer the runtime builds for a protocol — a
    /// conformance check's or an existential's — built here for each of the
    /// fixture's protocols and read back through the reader.
    ///
    /// Only what both readers agree on is recorded: the pointer itself is
    /// the address the reader resolves addresses in (the file's virtual
    /// address, the loaded image's address in this process).
    func describe(_ reference: ProtocolDescriptorRef) -> ABIRecord {
        makeRecord("ProtocolDescriptorRef", at: nil) { record in
            record.value("isObjC") { reference.isObjC }
            record.described("dispatchStrategy") { reference.dispatchStrategy }
            record.value("name") { try reference.name(in: context) }
            if reference.isObjC {
                record.value("objcProtocol") { try reference.objcProtocol(in: context).name(in: context) }
                record.value("rebuildsFromStorage") { ProtocolDescriptorRef.forObjC(reference.storage).storage == reference.storage }
            } else {
                record.position("swiftProtocol") { try reference.swiftProtocol(in: context).offset }
                record.value("rebuildsFromStorage") { ProtocolDescriptorRef.forSwift(reference.storage).storage == reference.storage }
            }
        }
    }

    /// The address a protocol pointer holds for the record at `offset`, in
    /// the reader's own address space.
    func protocolReferenceStorage(forOffset offset: Int) -> StoredPointer {
        if let machOImage = machO.asMachOImage {
            return StoredPointer(UInt(bitPattern: machOImage.ptr.advanced(by: offset)))
        }
        return StoredPointer(machO.address(forOffset: offset))
    }

    /// A generic requirement read off a protocol's requirement signature or
    /// a conformance's conditions: where it lies, its flags, its parameter
    /// and what it requires. The requirement descriptor itself is described
    /// where generic contexts are.
    func genericRequirementSummary(
        _ requirementDescriptor: GenericRequirementDescriptor,
        resolvedContent: ResolvedGenericRequirementContent? = nil
    ) -> ABIRecord {
        makeRecord("GenericRequirement", at: requirementDescriptor.offset) { record in
            record.bits("flags") { requirementDescriptor.layout.flags.rawValue }
            record.value("param") { describe(try requirementDescriptor.paramMangledName(in: context)) }
            record.field("content") {
                try genericRequirementContentValue(resolvedContent ?? requirementDescriptor.resolvedContent(in: context))
            }
        }
    }

    /// What a generic requirement requires, with every reference spelled as
    /// a position or a symbol.
    func genericRequirementContentValue(_ content: ResolvedGenericRequirementContent) -> ABIRecordValue {
        switch content {
        case .type(let mangledName):
            return .record(describe(mangledName))
        case .protocol(let reference):
            switch reference {
            case .symbol(let symbol):
                return .text("protocol symbol \(symbol.name)")
            case .element(.swift(let protocolDescriptor)):
                if let symbolName = symbolNameInAnotherImage(atOffset: protocolDescriptor.offset) {
                    return .text("protocol symbol \(symbolName)")
                }
                return .list([.text("swift protocol"), .position(protocolDescriptor.offset)])
            case .element(.objc(let prefix)):
                return .record(describe(prefix))
            }
        case .layout(let layoutKind):
            return .text("layout \(layoutKind)")
        case .conformance(let conformanceDescriptor):
            return .list([.text("conformance"), positionOrSymbolInAnotherImage(conformanceDescriptor.offset)])
        case .invertedProtocols(let invertedProtocols):
            return .text("inverted protocols of parameter \(invertedProtocols.genericParamIndex): \(invertedProtocols.protocols)")
        }
    }

    // MARK: - References into other images

    /// A reference spelled as `referenceValue(_:position:)` does, except that
    /// an element the loaded image's reader found in another image is
    /// spelled by the symbol there.
    ///
    /// A `MachOFile` resolves a pointer dyld binds to the symbol it names; a
    /// `MachOImage` has no bind information and follows the bound pointer
    /// into the other image, reporting an element at an offset outside its
    /// own. Spelling both by the symbol makes the two readers agree — and
    /// checks that the image's pointer leads where the file's bind says.
    func crossImageReferenceValue<Element>(
        _ reference: SymbolOrElement<Element>?,
        position: (Element) -> Int
    ) -> ABIRecordValue {
        if case .element(let element) = reference,
           let symbolName = symbolNameInAnotherImage(atOffset: position(element)) {
            return .text("symbol \(symbolName)")
        }
        return referenceValue(reference, position: position)
    }

    /// A position, or the symbol in another image it lies at.
    func positionOrSymbolInAnotherImage(_ offset: Int) -> ABIRecordValue {
        if let symbolName = symbolNameInAnotherImage(atOffset: offset) {
            return .text("symbol \(symbolName)")
        }
        return .position(offset)
    }

    /// The symbol at `offset` from the loaded image's header when that lies
    /// in another loaded image, spelled as the symbol table spells it (with
    /// the leading underscore). `nil` when walking a file, or when the
    /// offset lies in the image itself.
    func symbolNameInAnotherImage(atOffset offset: Int) -> String? {
        guard let machOImage = machO.asMachOImage else { return nil }
        let address = machOImage.ptr.advanced(by: offset)
        var information = Dl_info()
        guard dladdr(address, &information) != 0,
              let imageBase = information.dli_fbase,
              UnsafeRawPointer(imageBase) != machOImage.ptr
        else { return nil }
        guard let symbolName = information.dli_sname,
              let symbolAddress = information.dli_saddr,
              UnsafeRawPointer(symbolAddress) == address
        else {
            let imagePath = information.dli_fname.map { String(cString: $0) } ?? "an unnamed image"
            return "<no symbol at this address in \(imagePath)>"
        }
        return "_" + String(cString: symbolName)
    }
}
