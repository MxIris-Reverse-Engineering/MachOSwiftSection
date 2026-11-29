/// The result of folding a sequence of field layouts into an aggregate: the
/// per-field byte offsets plus the aggregate's own `StaticTypeLayout` components.
public struct AggregateLayout: Sendable, Hashable {
    /// The byte offset of each field, in declaration order.
    public let fieldOffsets: [Int]
    /// The aggregate's significant size (offset of the last field plus its
    /// size), excluding trailing stride padding.
    public let size: Int
    /// The aggregate's stride (`size` rounded up to `alignmentMask`).
    public let stride: Int
    /// The aggregate's alignment mask (max of the start and all field masks).
    public let alignmentMask: Int
    /// Whether every field is bitwise-takable.
    public let isBitwiseTakable: Bool
    /// Whether every field is bitwise-borrowable (`StaticTypeLayout.isBitwiseBorrowable`).
    public let isBitwiseBorrowable: Bool
    /// Whether any field is addressable-for-dependencies
    /// (`StaticTypeLayout.isAddressableForDependencies`); the runtime folds
    /// this flag with OR across an aggregate's fields.
    public let isAddressableForDependencies: Bool
    /// The value-aggregate extra-inhabitant count: the maximum over the
    /// fields' extra inhabitants, matching the runtime's value-type rule
    /// (`swift_initStructMetadata` / `swift_getTupleTypeMetadata`: "use the
    /// field with the most"). For a **class instance** layout this word is not
    /// a class *value*'s XI — a class reference's extra inhabitants are supplied
    /// at the field site (`.pointerSized`), so this value is simply unused
    /// there.
    public let extraInhabitantCount: Int

    /// The aggregate viewed as a `StaticTypeLayout`, carrying the value-aggregate
    /// extra-inhabitant count derived in `compute` (the max over fields).
    public func asStaticTypeLayout() -> StaticTypeLayout {
        StaticTypeLayout(
            size: size,
            stride: stride,
            alignmentMask: alignmentMask,
            extraInhabitantCount: extraInhabitantCount,
            isBitwiseTakable: isBitwiseTakable,
            isBitwiseBorrowable: isBitwiseBorrowable,
            isAddressableForDependencies: isAddressableForDependencies
        )
    }
}

/// Offline port of the Swift runtime's `performBasicLayout`
/// (`stdlib/public/runtime/Metadata.cpp`), the shared core that lays out
/// struct, class, and tuple fields.
public enum BasicLayout {
    /// Folds `fieldLayouts` into an `AggregateLayout`, starting the offset
    /// accumulator at `startOffset` (0 for structs/tuples, the superclass
    /// instance size for classes) with initial alignment `startAlignmentMask`.
    ///
    /// Mirrors the runtime exactly: each field is placed at the accumulator
    /// rounded up to the field's alignment, the accumulator then advances by
    /// the field's **size** (not stride), and trailing padding lands only in
    /// `stride`, never in `size`.
    ///
    /// Throws ``LayoutSizeOverflow`` when an offset or the size does not fit
    /// an `Int`: no binary holds such a type, but a malformed one can name
    /// it (`InlineArray<9223372036854775807, Int8>` followed by a field),
    /// and the arithmetic trapped (2026-11-29 codebase audit, finding 8).
    public static func compute(
        startOffset: Int,
        startAlignmentMask: Int,
        fieldLayouts: [StaticTypeLayout]
    ) throws(LayoutSizeOverflow) -> AggregateLayout {
        var offsetAccumulator = startOffset
        var alignmentMask = startAlignmentMask
        var isBitwiseTakable = true
        var isBitwiseBorrowable = true
        var isAddressableForDependencies = false
        var extraInhabitantCount = 0
        var fieldOffsets: [Int] = []
        fieldOffsets.reserveCapacity(fieldLayouts.count)

        for fieldLayout in fieldLayouts {
            let fieldAlignmentMask = fieldLayout.alignmentMask
            let alignedOffset = try alignedUp(offsetAccumulator, toAlignmentMask: fieldAlignmentMask)
            fieldOffsets.append(alignedOffset)
            offsetAccumulator = try adding(alignedOffset, fieldLayout.size)
            alignmentMask = max(alignmentMask, fieldAlignmentMask)
            isBitwiseTakable = isBitwiseTakable && fieldLayout.isBitwiseTakable
            isBitwiseBorrowable = isBitwiseBorrowable && fieldLayout.isBitwiseBorrowable
            isAddressableForDependencies = isAddressableForDependencies || fieldLayout.isAddressableForDependencies
            // A value aggregate takes its extra inhabitants from the field with
            // the most (runtime `swift_initStructMetadata` / tuple metadata).
            extraInhabitantCount = max(extraInhabitantCount, fieldLayout.extraInhabitantCount)
        }

        let size = offsetAccumulator
        let stride = max(1, try alignedUp(size, toAlignmentMask: alignmentMask))

        return AggregateLayout(
            fieldOffsets: fieldOffsets,
            size: size,
            stride: stride,
            alignmentMask: alignmentMask,
            isBitwiseTakable: isBitwiseTakable,
            isBitwiseBorrowable: isBitwiseBorrowable,
            isAddressableForDependencies: isAddressableForDependencies,
            extraInhabitantCount: extraInhabitantCount
        )
    }
}

/// An offset or a size of a layout that does not fit an `Int`: a type no
/// binary can hold, which only a malformed one names.
public struct LayoutSizeOverflow: Error, Sendable, Hashable {
    public init() {}
}

extension BasicLayout {
    /// The most bytes one value may take: what a 48-bit address space holds.
    /// A layout past it is a malformed binary's, and kept below it, the
    /// sums of a few of them stay far from `Int.max`.
    public static let maximumValueSize = 1 << 48

    /// `augend + addend`, or ``LayoutSizeOverflow`` when it does not fit.
    static func adding(_ augend: Int, _ addend: Int) throws(LayoutSizeOverflow) -> Int {
        let (sum, didOverflow) = augend.addingReportingOverflow(addend)
        guard !didOverflow else { throw LayoutSizeOverflow() }
        return sum
    }

    /// `offset` rounded up to a multiple of `alignmentMask + 1`, or
    /// ``LayoutSizeOverflow`` when that does not fit.
    static func alignedUp(_ offset: Int, toAlignmentMask alignmentMask: Int) throws(LayoutSizeOverflow) -> Int {
        try adding(offset, alignmentMask) & ~alignmentMask
    }
}
