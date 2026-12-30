import MachOSwiftSection

/// What a field descriptor is to say. Its names are the addresses of strings.
struct FieldDescriptorSpecification {
    struct Field {
        var flags: FieldRecordFlags
        /// The type's mangled name; `nil` for a case without a payload, and for
        /// a type the file does not say.
        var typeName: UInt64?
        var name: UInt64?
    }

    var kind: FieldDescriptorKind
    /// The mangled name of the type the fields are of; `nil` for one without a
    /// spelling.
    var typeName: UInt64?
    /// Generic arguments included.
    var superclassName: UInt64?
    /// In the order of the declaration, but for the cases of an enum: those
    /// with a payload come first.
    var fields: [Field]

    /// In bytes, a multiple of 4.
    var size: Int {
        RecordFields<FieldDescriptor.Layout>.size + fields.count * RecordFields<FieldRecord.Layout>.size
    }
}
