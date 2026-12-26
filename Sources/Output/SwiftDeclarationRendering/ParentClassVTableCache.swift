import MachOSwiftSection

/// Resolves vtable slots for `MethodOverrideDescriptor` values by looking up
/// the original method in the parent class's vtable, caching where each parent
/// class's vtable starts and its method-descriptor offsets so that sibling
/// overrides share work.
package struct ParentClassVTableCache {
    private struct Entry {
        let vtableStart: VTableStart
        let methodDescriptorOffsets: [Int]
    }

    private var entriesByParentOffset: [Int: Entry] = [:]

    package init() {}

    /// Returns the vtable slot of `descriptor`, or `nil` if the
    /// override cannot be resolved (missing original method, missing parent class
    /// context, parent class without a vtable, or original method not found in
    /// the parent's vtable).
    package mutating func slot(
        for descriptor: MethodOverrideDescriptor,
        in context: some ReadingContext
    ) throws -> VTableSlot? {
        guard let methodResult = try descriptor.methodDescriptor(in: context),
              case .element(let originalMethod) = methodResult else {
            return nil
        }

        guard let classResult = try descriptor.classDescriptor(in: context),
              case .element(let parentContext) = classResult,
              case .type(.class(let parentClassDescriptor)) = parentContext else {
            return nil
        }

        let parentOffset = parentClassDescriptor.offset

        if entriesByParentOffset[parentOffset] == nil {
            let parentClass = try Class(descriptor: parentClassDescriptor, in: context)
            if let vtableStart = VTableStart(of: parentClass, in: context) {
                entriesByParentOffset[parentOffset] = Entry(
                    vtableStart: vtableStart,
                    methodDescriptorOffsets: parentClass.methodDescriptors.map(\.offset)
                )
            }
        }

        guard let cached = entriesByParentOffset[parentOffset],
              let index = cached.methodDescriptorOffsets.firstIndex(of: originalMethod.offset) else {
            return nil
        }

        return cached.vtableStart.overriddenSlot(at: index)
    }
}
