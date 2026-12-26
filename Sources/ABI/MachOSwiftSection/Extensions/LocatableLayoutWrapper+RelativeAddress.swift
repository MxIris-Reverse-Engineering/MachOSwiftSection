import BinaryParseSupport
import MachOBase

extension LocatableLayoutWrapper {
    /// The address in `context` a relative direct pointer field leads to, or
    /// `nil` when the field is null.
    ///
    /// The context does the stepping: a relative pointer counts in memory, and in
    /// a standalone file the target may lie behind zero-filled memory, which takes
    /// no bytes there. Adding the number to the field's own offset, as
    /// `resolvedDirectOffset(from:)` does, leads short of it.
    ///
    /// The key path has to address a stored property of the concrete `Layout`, and
    /// the answer is the direct reading, as for `resolvedDirectOffset(from:in:)`.
    package func resolvedDirectAddress<Pointer: RelativePointerProtocol, Context: ReadingContext>(
        from keyPath: KeyPath<Layout, Pointer>,
        in context: Context
    ) throws -> Context.Address? {
        let pointer = layout[keyPath: keyPath]
        guard pointer.isValid else { return nil }
        return try pointer.resolveDirectAddress(at: context.addressFromOffset(offset(of: keyPath)), in: context)
    }
}
