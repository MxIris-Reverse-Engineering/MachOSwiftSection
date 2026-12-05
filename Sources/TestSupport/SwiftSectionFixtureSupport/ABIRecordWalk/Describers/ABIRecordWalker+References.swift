import Foundation
import MachOFoundation
@testable import MachOSwiftSection

extension ABIRecordWalker {
    /// A reference that leads either to a record of this image or to a
    /// symbol another image binds: the record's position, or the symbol's
    /// name.
    package func referenceValue<Element>(
        _ reference: SymbolOrElement<Element>?,
        position: (Element) -> Int
    ) -> ABIRecordValue {
        switch reference {
        case .none:
            return .absent
        case .symbol(let symbol):
            return .text("symbol \(symbol.name)")
        case .element(let element):
            return .position(position(element))
        }
    }
}
