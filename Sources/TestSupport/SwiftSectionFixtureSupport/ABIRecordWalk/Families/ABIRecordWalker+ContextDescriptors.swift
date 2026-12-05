import Foundation
import MachOFoundation
@testable import MachOSwiftSection

extension ABIRecordWalker {
    /// The `.contextDescriptors` family: every context descriptor the image
    /// lists, each with the record of its own kind.
    func walkContextDescriptors() -> [ABIRecord] {
        describeEach({ try machO.swift.contextDescriptors }, describe)
    }
}
