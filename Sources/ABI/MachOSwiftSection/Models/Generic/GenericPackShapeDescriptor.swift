import MachOKit
import MachOBase

@ResolvableLocatableLayoutWrapper
public struct GenericPackShapeDescriptor {
    public struct Layout: LayoutProtocol {
        public let kind: UInt16
        public let index: UInt16
        public let shapeClass: UInt16
        public let unused: UInt16
    }
}

extension GenericPackShapeDescriptor {
    /// The kind, or `nil` for one this reader does not know.
    public var kind: GenericPackKind? {
        .init(rawValue: layout.kind)
    }
}
