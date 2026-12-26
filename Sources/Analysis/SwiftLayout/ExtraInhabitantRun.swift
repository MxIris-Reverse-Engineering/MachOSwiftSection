/// The extra inhabitants of a type, which are always consecutive integers:
/// number `index` is the little-endian integer `firstValue + index`,
/// `byteCount` bytes wide, at `byteOffset`. The other bytes of the value play no
/// part in it.
///
/// Every type the engine knows the extra inhabitants of has this shape, and so
/// has everything made of them: a struct lends one field's, an enum with one
/// payload what its empty cases left.
struct ExtraInhabitantRun: Hashable {
    let byteOffset: Int
    let byteCount: Int
    let firstValue: UInt64
    let count: Int

    /// Those left once `usedCount` of them stand for the empty cases of an enum.
    func droppingFirst(_ usedCount: Int) -> ExtraInhabitantRun {
        ExtraInhabitantRun(
            byteOffset: byteOffset,
            byteCount: byteCount,
            firstValue: firstValue + UInt64(usedCount),
            count: max(0, count - usedCount)
        )
    }

    /// The same bytes seen from the start of an aggregate holding the type at
    /// `fieldOffset`.
    func shifted(byFieldOffset fieldOffset: Int) -> ExtraInhabitantRun {
        ExtraInhabitantRun(byteOffset: byteOffset + fieldOffset, byteCount: byteCount, firstValue: firstValue, count: count)
    }

    func pattern(at index: Int) throws(ExtraInhabitantError) -> FixedBytePattern {
        guard index >= 0, index < count else { throw .indexOutOfRange(count: count) }
        let value = firstValue + UInt64(index)
        return FixedBytePattern(bytes: (0 ..< byteCount).map { byteIndex in
            FixedBytePattern.FixedByte(offset: byteOffset + byteIndex, value: UInt8(truncatingIfNeeded: value >> UInt64(8 * byteIndex)))
        })
    }
}

extension ExtraInhabitantRun {
    /// A pointer no valid value of which lies in the low 4 GiB: a heap object,
    /// function or metadata pointer on 64-bit Darwin. Number `index` is the
    /// address `index` (IRGen's `PointerInfo::getFixedExtraInhabitantValue`, the
    /// runtime's `swift_storeHeapObjectExtraInhabitant`); on arm64 Objective-C
    /// reserves no low bit, so nothing is shifted.
    static let managedPointer = ExtraInhabitantRun(
        byteOffset: 0,
        byteCount: 8,
        firstValue: 0,
        count: StaticTypeLayout.pointerSized.extraInhabitantCount
    )

    /// A pointer that may hold any address but null.
    static let nonNullPointer = ExtraInhabitantRun(byteOffset: 0, byteCount: 8, firstValue: 0, count: 1)

    /// `Bool`: `false` is 0, `true` is 1.
    static let bool = ExtraInhabitantRun(byteOffset: 0, byteCount: 1, firstValue: 2, count: 254)

    /// `String`: its second word, the object reference; the first, the count
    /// and flags, has none.
    static let string = managedPointer.shifted(byFieldOffset: 8)

    /// An opaque existential: the metadata pointer behind the three-word value
    /// buffer.
    static let opaqueExistential = managedPointer.shifted(byFieldOffset: 24)
}
