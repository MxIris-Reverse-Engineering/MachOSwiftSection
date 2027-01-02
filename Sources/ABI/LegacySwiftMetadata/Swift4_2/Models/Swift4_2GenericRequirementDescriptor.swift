import MachOBase
import MachOKit
import MachOSwiftSection
import SwiftStdlibToolbox

/// A constraint of a `where` clause.
@ResolvableLocatableLayoutWrapper
struct Swift4_2GenericRequirementDescriptor {
    struct Layout: LayoutProtocol {
        let flags: Swift4_2GenericRequirementFlags
        let parameter: Swift4_2GenericRequirementParameter
        /// By the kind in the flags: a protocol, a mangled name, a layout.
        let content: RelativeOffset
    }
}

extension Swift4_2GenericRequirementDescriptor {
    /// `nil` for a kind Swift 5 does not have either.
    var kind: GenericRequirementKind? {
        GenericRequirementKind(rawValue: layout.flags.kind)
    }

    /// The path to the constrained associated type: twice the parameter's index
    /// in a ``Swift4_2GenericRequirementParameter``, and the steps from there
    /// (``Swift4_2AssociatedTypeReference``). `nil` when the constraint is on
    /// the parameter itself.
    func associatedTypePathAddress(in context: LegacyImageContext) throws -> UInt64? {
        guard let associatedTypePath = layout.parameter.associatedTypePath else { return nil }
        guard let pathAddress = try context.targetAddress(of: associatedTypePath, at: address(of: \.parameter)) else {
            throw UnreadableRecordError(reason: "the constraint does not say what it constrains")
        }
        return pathAddress
    }

    /// The protocol a conformance constraint asks for.
    var protocolDescriptor: RelativeIndirectableRawPointer {
        RelativeIndirectableRawPointer(relativeOffsetPlusIndirect: layout.content)
    }

    /// The mangled name of the type a same-type or a superclass constraint
    /// asks for.
    func typeNameAddress(in context: LegacyImageContext) throws -> UInt64? {
        try context.targetAddress(of: RelativeDirectRawPointer(relativeOffset: layout.content), at: address(of: \.content))
    }

    /// The number of what a layout constraint asks for.
    var layoutNumber: UInt32 {
        UInt32(bitPattern: layout.content)
    }
}

struct Swift4_2GenericRequirementFlags: Sendable, Equatable {
    let rawValue: UInt32

    init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    @BitField(bits: 0..<5)
    var kind: UInt8

    @BitField(bits: 6)
    var hasExtraArgument: Bool

    @BitField(bits: 7)
    var hasKeyArgument: Bool
}

/// Twice the parameter's index, or with the low bit set a relative reference to
/// an associated type path.
struct Swift4_2GenericRequirementParameter: Sendable, Equatable {
    private static let associatedTypePathFlag: UInt32 = 1

    let rawValue: UInt32

    /// Without the flag, which is no part of the distance; `nil` for an index.
    var associatedTypePath: RelativeDirectRawPointer? {
        guard rawValue & Self.associatedTypePathFlag != 0 else { return nil }
        return RelativeDirectRawPointer(relativeOffset: RelativeOffset(bitPattern: rawValue & ~Self.associatedTypePathFlag))
    }

    /// Of no meaning for a reference to a path.
    var index: Int {
        // Both the field and the start of a path have the index shifted out of
        // the way of the flag.
        Int(rawValue >> 1)
    }
}
