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
        }
    }
}
