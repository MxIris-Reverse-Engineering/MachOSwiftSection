import Foundation
import MachOFoundation
@testable import MachOSwiftSection

extension ABIRecordWalker {
    /// The `.builtinTypes` family: every `__swift5_builtin` record, each with
    /// the `BuiltinType` built from it.
    func walkBuiltinTypes() -> [ABIRecord] {
        describeEach({ try machO.swift.builtinTypeDescriptors }, describe)
    }
}
