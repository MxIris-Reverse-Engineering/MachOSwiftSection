import Foundation
import MachOKit
import MachOBase

@ResolvableLocatableLayoutWrapper
public struct GenericValueDescriptor {
    public struct Layout: LayoutProtocol {
        public let type: UInt32
    }
}

extension GenericValueDescriptor {
    /// The value's type, or `nil` for one this reader does not know.
    public var type: GenericValueType? {
        .init(rawValue: layout.type)
    }
}
