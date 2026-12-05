import Foundation
import MachOFoundation
@testable import MachOSwiftSection

extension ABIRecordWalker {
    /// The `.contextDescriptors` family: every context descriptor of the
    /// image, each with the record of its own kind.
    ///
    /// `__swift5_types` lists types only; the modules, extensions, anonymous
    /// contexts and opaque types are reached from them — as parents and as
    /// the contexts their mangled names refer to — so they are added after
    /// the listed ones.
    func walkContextDescriptors() -> [ABIRecord] {
        describeEach({
            let listed = try machO.swift.contextDescriptors
            return listed + (try unlistedContextDescriptors(nestingListed: listed))
        }, describe)
    }
}
