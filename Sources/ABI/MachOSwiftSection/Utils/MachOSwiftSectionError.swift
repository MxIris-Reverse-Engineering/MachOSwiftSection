import Foundation
import MachOKit
import MachOBase

public enum MachOSwiftSectionError: LocalizedError, Sendable {
    case sectionNotFound(section: MachOSwiftSectionName, allSectionNames: [String])
    case invalidSectionAlignment(section: MachOSwiftSectionName, align: Int)
    case unknownMetadataKind(rawValue: UInt)
    /// The context descriptor at `contextDescriptorOffset` has more parents
    /// than any compiler emits — `ContextDescriptorParentChain.maximumLength`
    /// — which only a parent leading back into its own chain gives.
    case parentChainTooLong(contextDescriptorOffset: Int)
    /// The conformance descriptor at `conformanceDescriptorOffset` names its
    /// conforming type by a reference kind no compiler this reader knows
    /// emits (`ProtocolConformanceFlags.typeReferenceKind` is `nil`).
    case unknownTypeReferenceKind(conformanceDescriptorOffset: Int)
    /// The generic requirement at `requirementOffset` is of a kind — or a
    /// layout requirement of a layout — this reader does not know, so what
    /// its content field holds is unknown.
    case unknownGenericRequirement(requirementOffset: Int)
    /// A symbolic reference in the mangled name at `mangledNameOffset` has a
    /// relative offset no 32-bit field can hold once measured from the
    /// reference's tag byte.
    case symbolicReferenceOutOfRange(mangledNameOffset: Int)
    /// The multi-payload enum descriptor at `descriptorOffset` says it
    /// uses payload spare bits, but its contents are too short to hold the
    /// spare-bit mask's header.
    case multiPayloadEnumContentsTooShort(descriptorOffset: Int)
    /// The section's header claims bytes past the last offset an `Int` can
    /// name, `size` of them from `offset` on, which no file holds: the header
    /// is damaged.
    case sectionOutOfRange(section: MachOSwiftSectionName, offset: UInt64, size: UInt64)

    public var errorDescription: String? {
        switch self {
        case .sectionNotFound(let section, let allSectionNames):
            return "Swift section \(section.rawValue) not found in Mach-O. Available sections: \(allSectionNames.joined(separator: ", "))"
        case .invalidSectionAlignment(let section, let align):
            return "Invalid alignment for Swift section \(section.rawValue). Expected alignment is 4, but found \(align)."
        case .unknownMetadataKind(let rawValue):
            return "Unknown metadata kind: 0x\(String(rawValue, radix: 16)). MetadataWrapper cannot resolve metadata of an unrecognized kind."
        case .parentChainTooLong(let contextDescriptorOffset):
            return "The context descriptor at 0x\(String(contextDescriptorOffset, radix: 16)) has more than \(ContextDescriptorParentChain.maximumLength) parents: its parent chain leads back into itself."
        case .unknownTypeReferenceKind(let conformanceDescriptorOffset):
            return "The protocol conformance descriptor at 0x\(String(conformanceDescriptorOffset, radix: 16)) names its conforming type by an unknown reference kind."
        case .unknownGenericRequirement(let requirementOffset):
            return "The generic requirement at 0x\(String(requirementOffset, radix: 16)) is of an unknown kind or layout."
        case .symbolicReferenceOutOfRange(let mangledNameOffset):
            return "The mangled name at 0x\(String(mangledNameOffset, radix: 16)) has a symbolic reference whose offset is out of range."
        case .multiPayloadEnumContentsTooShort(let descriptorOffset):
            return "The multi-payload enum descriptor at 0x\(String(descriptorOffset, radix: 16)) uses payload spare bits but its contents hold no spare-bit mask header."
        case .sectionOutOfRange(let section, let offset, let size):
            return "Swift section \(section.rawValue) claims 0x\(String(size, radix: 16)) bytes at 0x\(String(offset, radix: 16)), more than any file holds: its header is damaged."
        }
    }
}
