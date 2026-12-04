import Foundation
import MachOKit
import MachOBase

@ResolvableLocatableLayoutWrapper
public struct ProtocolConformanceDescriptor {
    public struct Layout: LayoutProtocol {
        public let protocolDescriptor: RelativeSymbolOrElementPointer<ProtocolDescriptor?>
        public let typeReference: RelativeOffset
        public let witnessTablePattern: RelativeDirectPointer<ProtocolWitnessTable>
        public let flags: ProtocolConformanceFlags
    }
}

extension ProtocolConformanceDescriptor {
    /// The conforming type, or `nil` for a reference kind this reader does
    /// not know — a malformed binary's, or a future compiler's. It used to
    /// stop the program, and every read of the image's conformances with it
    /// (2026-12-04 codebase audit, finding 9).
    public var typeReference: TypeReference? {
        layout.flags.typeReferenceKind.map { .forKind($0, at: layout.typeReference) }
    }
}

// MARK: - ReadingContext Support

extension ProtocolConformanceDescriptor {
    public func protocolDescriptor(in context: some ReadingContext) throws -> SymbolOrElement<ProtocolDescriptor>? {
        try layout.protocolDescriptor.resolve(at: try context.addressFromOffset(offset(of: \.protocolDescriptor)), in: context).asOptional
    }

    public func resolvedTypeReference(in context: some ReadingContext) throws -> ResolvedTypeReference {
        guard let typeReference else { throw MachOSwiftSectionError.unknownTypeReferenceKind(conformanceDescriptorOffset: offset) }
        return try typeReference.resolve(at: offset(of: \.typeReference), in: context)
    }

    public func witnessTablePattern(in context: some ReadingContext) throws -> ProtocolWitnessTable? {
        try layout.witnessTablePattern.resolve(at: try context.addressFromOffset(offset(of: \.witnessTablePattern)), in: context)
    }
}
