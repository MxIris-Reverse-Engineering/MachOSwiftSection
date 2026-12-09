@_spi(Storage) import Demangling

/// Each symbol-table row's demangled root node in the image's node store, or
/// `nil` for a name the demangler rejected — one `UInt32` per row.
///
/// A `[NodeStore.NodeIndex?]` spends eight bytes on each row: the index is a
/// `UInt32` (a Debug build adds a two-byte issuance tag) and the optional's
/// tag rounds the stride up. This table keeps the index's raw value instead
/// and spells "no tree" `UInt32.max`, a position no store reaches, so it
/// costs half as much for the hundreds of thousands of rows an image has
/// (RuntimeViewer's index-memory-slimming proposal). Reading a row gives the
/// same `NodeStore.NodeIndex?` the array held: the index is rebuilt from its
/// raw value (`NodeIndex(rawValue:)`), which reads the same node in the store
/// that issued it. A Debug build loses the issuance check on such an index,
/// since a raw value has no room for the tag; the bounds check stays.
struct RootNodeIndexTable: RandomAccessCollection, Sendable {
    /// The raw value standing for a row without a tree.
    private static let missingRootNodeRawValue = UInt32.max

    private var rootNodeRawValues: [UInt32]

    /// A table of `rowCount` rows, none of them with a tree yet.
    init(rowCount: Int) {
        self.rootNodeRawValues = [UInt32](repeating: Self.missingRootNodeRawValue, count: rowCount)
    }

    /// Records the root node of the tree `row` demangled to.
    mutating func setRootNodeIndex(_ rootNodeIndex: NodeStore.NodeIndex, forRow row: Int) {
        precondition(rootNodeIndex.rawValue != Self.missingRootNodeRawValue, "a node store holds fewer than UInt32.max nodes")
        rootNodeRawValues[row] = rootNodeIndex.rawValue
    }

    var startIndex: Int { 0 }

    var endIndex: Int { rootNodeRawValues.count }

    /// The root node of the tree `row` demangled to, or `nil` when the
    /// demangler rejected the row's name.
    subscript(row: Int) -> NodeStore.NodeIndex? {
        let rootNodeRawValue = rootNodeRawValues[row]
        guard rootNodeRawValue != Self.missingRootNodeRawValue else { return nil }
        return NodeStore.NodeIndex(rawValue: rootNodeRawValue)
    }

    /// The bytes the table keeps alive for its rows.
    var retainedByteCount: Int {
        rootNodeRawValues.capacity * MemoryLayout<UInt32>.stride
    }
}

extension Array {
    /// A copy whose buffer holds no more room than its elements need.
    ///
    /// An array built by appending keeps whatever capacity its last growth
    /// doubled to, up to twice its count, and a plain copy shares that
    /// buffer. An index frozen for the life of an image rebuilds each of its
    /// arrays with this, so the slack is not kept along with it.
    func compactedToCount() -> [Element] {
        guard capacity > count else { return self }
        return [Element](unsafeUninitializedCapacity: count) { buffer, initializedCount in
            initializedCount = buffer.initialize(fromContentsOf: self)
        }
    }
}
