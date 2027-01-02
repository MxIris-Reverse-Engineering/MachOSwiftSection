import MachOBase
import MachOKit
import MachOSwiftSection

/// A step of an associated type path. A zero word follows the last one.
@ResolvableLocatableLayoutWrapper
struct Swift4_2AssociatedTypeReference {
    struct Layout: LayoutProtocol {
        let protocolDescriptor: RelativeIndirectableRawPointer
        /// Which of the protocol's requirements the associated type is.
        let requirementIndex: UInt32
    }
}

extension Swift4_2AssociatedTypeReference {
    /// The step at `address`, or `nil` where the path ends. That may be where
    /// the segment does too, without room for another step.
    static func step(at address: UInt64, in context: LegacyImageContext) throws -> Self? {
        let firstWord: RelativeIndirectableRawPointer = try context.readElement(at: Int(address))
        guard firstWord.relativeOffsetPlusIndirect != 0 else { return nil }
        return try context.image.record(at: address)
    }
}
