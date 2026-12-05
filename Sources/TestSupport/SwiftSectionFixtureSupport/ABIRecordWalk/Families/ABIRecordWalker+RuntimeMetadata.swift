import Foundation
import MachOFoundation
@testable import MachOSwiftSection

extension ABIRecordWalker {
    /// The `.runtimeMetadata` family.
    func walkRuntimeMetadata() -> [ABIRecord] {
        []
    }
}
