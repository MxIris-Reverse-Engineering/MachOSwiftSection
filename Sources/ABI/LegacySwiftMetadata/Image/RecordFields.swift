/// Where the fields of the record at `address` are, by the name they have in
/// `Layout`: a struct with the record's fields in the record's order, of this
/// module for an old layout and of `MachOSwiftSection` for the current one.
struct RecordFields<Layout> {
    static var size: Int { MemoryLayout<Layout>.size }

    let address: UInt64

    init(at address: UInt64) {
        self.address = address
    }

    /// Where what follows the record starts.
    var end: UInt64 {
        address + UInt64(Self.size)
    }

    /// `field` names a stored field of `Layout`, or one of a struct it stores.
    func address(of field: PartialKeyPath<Layout>) -> UInt64 {
        guard let offset = MemoryLayout<Layout>.offset(of: field) else {
            preconditionFailure("\(field) is no stored field of \(Layout.self)")
        }
        return address + UInt64(offset)
    }
}
