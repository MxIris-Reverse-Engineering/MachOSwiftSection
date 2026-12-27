import Foundation
import MachOKit
import MachOBase

@ResolvableLocatableLayoutWrapper
public struct MethodDescriptor {
    public struct Layout: LayoutProtocol {
        public let flags: MethodDescriptorFlags
        public let implementation: RelativeDirectRawPointer
    }
}

extension MethodDescriptor {
    /// File offset of the method's implementation, or `nil` when the pointer
    /// is null (an abstract method, or one whose implementation is not in
    /// this image). Pure pointer arithmetic on the descriptor's own offset —
    /// no reader involved. Attributing symbol names to that offset is
    /// `SwiftInspection`'s `implementationSymbols(in:)`, one layer up.
    @available(*, deprecated, message: "Use implementationAddress(in:), which also reaches a target behind zero-filled memory in a standalone file")
    public var implementationOffset: Int? {
        resolvedDirectOffset(from: \.implementation)
    }
}

// MARK: - ReadingContext Support

extension MethodDescriptor {
    /// The implementation's location as an address in `context` (a file
    /// offset for `MachOContext`, a pointer in-process), or `nil` for a null
    /// pointer.
    public func implementationAddress<Context: ReadingContext>(in context: Context) throws -> Context.Address? {
        try resolvedDirectAddress(from: \.implementation, in: context)
    }
}
