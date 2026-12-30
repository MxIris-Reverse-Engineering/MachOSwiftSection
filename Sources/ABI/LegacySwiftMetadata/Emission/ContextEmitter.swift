import MachOBase
import MachOSwiftSection

/// Appends context and conformance descriptors in the Swift 5 layout to an
/// image.
///
/// Takes what a record is to say and knows nothing of the layout it was read
/// from; each method returns the new record's address. A record is written
/// once and whole, so a context is emitted after the context it is declared
/// in. The two exceptions are names and protocols: a mangled name can be
/// appended first and have its symbolic references pointed at new records
/// later, and a protocol is reserved first and completed later (see
/// ``ReservedProtocol``).
///
/// Whatever it throws means the image cannot take the new metadata at all.
/// What one old record may be missing is for the caller to find out before.
final class ContextEmitter {
    let image: LegacyImage

    private var stringAddresses: [String: UInt64] = [:]
    private var moduleAddresses: [String: UInt64] = [:]
    private var emptyFieldDescriptorAddress: UInt64?

    init(image: LegacyImage) {
        self.image = image
    }

    // MARK: - Strings

    /// The address of `string`, appended the first time it is asked for: a
    /// name, or a mangled name without symbolic references.
    func address(ofString string: String) throws -> UInt64 {
        if let address = stringAddresses[string] {
            return address
        }
        let address = try image.append(string)
        stringAddresses[string] = address
        return address
    }

    /// The address of the mangled name of an Objective-C class, or `nil` for
    /// a name that has no spelling here.
    func address(ofObjectiveCClassNamed name: String) throws -> UInt64? {
        try GenericParameterMangling.mangledIdentifier(name).map { try address(ofString: "So\($0)C") }
    }

    // MARK: - Contexts without members

    /// The module called `name`, one record however often it is asked for.
    func module(named name: String) throws -> UInt64 {
        if let address = moduleAddresses[name] {
            return address
        }
        let fields = try RecordFields<ModuleContextDescriptor.Layout>(at: image.allocate(RecordFields<ModuleContextDescriptor.Layout>.size))
        try image.setUInt32(contextFlags(kind: .module, isUnique: false, isGeneric: false), at: fields.address(of: \.flags))
        try image.setRelativeReference(at: fields.address(of: \.name), to: address(ofString: name))
        moduleAddresses[name] = fields.address
        return fields.address
    }

    /// `extendedTypeName` is the address of the extended type's mangled name,
    /// spelled in the extension's own parameters.
    func extensionContext(parent: EmittedReference, extendedTypeName: UInt64, isUnique: Bool = true, genericSignature: GenericSignatureSpecification? = nil) throws -> UInt64 {
        let core = RecordFields<ExtensionContextDescriptor.Layout>.self
        let fields = try core.init(at: image.allocate(core.size + size(of: genericSignature)))
        try image.setUInt32(contextFlags(kind: .extension, isUnique: isUnique, isGeneric: genericSignature != nil), at: fields.address(of: \.flags))
        try setReference(parent, at: fields.address(of: \.parent))
        try image.setRelativeReference(at: fields.address(of: \.extendedContext), to: extendedTypeName)
        if let genericSignature {
            try write(genericSignature, at: fields.end)
        }
        return fields.address
    }

    /// The context around a private or a local declaration. `mangledName` is
    /// the address of the declaration's whole mangled name, prefix included,
    /// which is where its private discriminator is read from.
    func anonymousContext(parent: EmittedReference, mangledName: UInt64? = nil, genericSignature: GenericSignatureSpecification? = nil) throws -> UInt64 {
        let core = RecordFields<AnonymousContextDescriptor.Layout>.self
        let signatureSize = size(of: genericSignature)
        let mangledNameSize = mangledName == nil ? 0 : MemoryLayout<Int32>.size
        let fields = try core.init(at: image.allocate(core.size + signatureSize + mangledNameSize))
        let hasMangledName: UInt16 = 1 << 0
        try image.setUInt32(
            contextFlags(kind: .anonymous, isUnique: true, isGeneric: genericSignature != nil, kindSpecificFlags: mangledName == nil ? 0 : hasMangledName),
            at: fields.address(of: \.flags)
        )
        try setReference(parent, at: fields.address(of: \.parent))
        if let genericSignature {
            try write(genericSignature, at: fields.end)
        }
        if let mangledName {
            try image.setRelativeReference(at: fields.end + UInt64(signatureSize), to: mangledName)
        }
        return fields.address
    }

    /// Makes the anonymous context at `address`, one of the old file without
    /// a generic signature, one of the new layout where it is, which takes as
    /// much room: for a context whose address is to stay.
    func rewriteAnonymousContext(at address: UInt64, parent: EmittedReference) throws {
        let fields = RecordFields<AnonymousContextDescriptor.Layout>(at: address)
        try image.setUInt32(contextFlags(kind: .anonymous, isUnique: true, isGeneric: false), at: fields.address(of: \.flags))
        try setReference(parent, at: fields.address(of: \.parent))
    }

    // MARK: - Fields every context has

    func contextFlags(kind: ContextDescriptorKind, isUnique: Bool, isGeneric: Bool, kindSpecificFlags: UInt16 = 0) -> UInt32 {
        var flags = ContextDescriptorFlags(rawValue: UInt32(kind.rawValue) | UInt32(kindSpecificFlags) << 16)
        if isUnique {
            flags.insert(.isUnique)
        }
        if isGeneric {
            flags.insert(.isGeneric)
        }
        return flags.rawValue
    }

    /// Writes a reference whose low bit says whether it is indirect: to the
    /// parent of a context, to a conformance's protocol.
    func setReference(_ reference: EmittedReference, at address: UInt64) throws {
        let indirectFlag = LegacyImage.RelativeReference.indirectFlag
        try image.setRelativeReference(at: address, to: reference.target, flags: reference.isIndirect ? indirectFlag : 0, flagMask: indirectFlag)
    }

    // MARK: - Field descriptors

    /// A field descriptor without fields, for every type that has none.
    func emptyFieldDescriptor() throws -> UInt64 {
        if let emptyFieldDescriptorAddress {
            return emptyFieldDescriptorAddress
        }
        let fields = try RecordFields<FieldDescriptor.Layout>(at: image.allocate(RecordFields<FieldDescriptor.Layout>.size))
        try image.setUInt16(FieldDescriptorKind.struct.rawValue, at: fields.address(of: \.kind))
        try image.setUInt16(UInt16(RecordFields<FieldRecord.Layout>.size), at: fields.address(of: \.fieldRecordSize))
        emptyFieldDescriptorAddress = fields.address
        return fields.address
    }
}
