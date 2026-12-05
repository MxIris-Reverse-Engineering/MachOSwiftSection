import Foundation
import MachOFoundation
@testable import MachOSwiftSection

extension ABIRecordWalker {
    /// A generic context — a type's (`TypeGenericContext`) or another
    /// context's (`GenericContext`) — with its parameters and requirements.
    func describe<Header>(_ genericContext: TargetGenericContext<Header>) -> ABIRecord {
        makeRecord("TargetGenericContext", at: genericContext.offset) { _ in }
    }
}
