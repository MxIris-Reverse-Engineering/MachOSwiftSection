@_spi(Internals) import Demangling
import SwiftStdlibToolbox

/// Holds a table derived from one image's index — `ClassInheritanceTable`,
/// `MangledNameTable` — from its first use until the indexer is prepared
/// again, which starts a new storage. A storage therefore stands for one state
/// of the image's index: a reader that derived something from a table compares
/// storages by identity to learn whether it still holds, and a build that
/// outlives a preparation fills a storage nobody asks again.
package final class ImageTableStorage<Table: Sendable>: Sendable {
    @Mutex
    private var builtTable: Table? = nil

    init() {}

    /// The table, built by `build` on first use.
    ///
    /// A build demangles, prints or mangles for every declaration of the image,
    /// and a host may ask on a 512 KB cooperative thread, where each of those
    /// calls would hop to a large-stack worker on its own with the lock held.
    /// So a miss moves to a large stack first, in one hop, and takes the lock
    /// there: the build runs inline under it and nothing hops while it is held.
    /// A hit takes the lock briefly and never hops.
    func table(buildUsing build: @escaping @Sendable () -> Table) -> Table {
        if let builtTable { return builtTable }
        return StackSafeExecutor.withLargeStack {
            self._builtTable.withLock { builtTable in
                if let existingTable = builtTable { return existingTable }
                let newTable = build()
                builtTable = newTable
                return newTable
            }
        }
    }
}
