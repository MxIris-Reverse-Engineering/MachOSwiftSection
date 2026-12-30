import MachOBase
import MachOSwiftSection

extension ContextEmitter {
    /// Appends the descriptors, one right behind the other as the section of
    /// them has it, and returns the address of each.
    func fieldDescriptors(_ specifications: [FieldDescriptorSpecification]) throws -> [UInt64] {
        guard !specifications.isEmpty else { return [] }
        var nextAddress = try image.allocate(specifications.reduce(0) { $0 + $1.size })
        var addresses: [UInt64] = []
        addresses.reserveCapacity(specifications.count)
        for specification in specifications {
            try write(specification, at: nextAddress)
            addresses.append(nextAddress)
            nextAddress += UInt64(specification.size)
        }
        return addresses
    }

    private func write(_ specification: FieldDescriptorSpecification, at address: UInt64) throws {
        let fields = RecordFields<FieldDescriptor.Layout>(at: address)
        try image.setRelativeReference(at: fields.address(of: \.mangledTypeName), to: specification.typeName)
        try image.setRelativeReference(at: fields.address(of: \.superclass), to: specification.superclassName)
        try image.setUInt16(specification.kind.rawValue, at: fields.address(of: \.kind))
        try image.setUInt16(UInt16(RecordFields<FieldRecord.Layout>.size), at: fields.address(of: \.fieldRecordSize))
        try image.setUInt32(UInt32(clamping: specification.fields.count), at: fields.address(of: \.numFields))
        var record = RecordFields<FieldRecord.Layout>(at: fields.end)
        for field in specification.fields {
            try image.setUInt32(field.flags.rawValue, at: record.address(of: \.flags))
            try image.setRelativeReference(at: record.address(of: \.mangledTypeName), to: field.typeName)
            try image.setRelativeReference(at: record.address(of: \.fieldName), to: field.name)
            record = RecordFields(at: record.end)
        }
    }
}
