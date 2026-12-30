import MachOBase
import MachOSwiftSection

extension ContextEmitter {
    func typeDescriptor(_ specification: TypeDescriptorSpecification) throws -> UInt64 {
        let coreSize: Int
        let classRecordsSize: Int
        let contextKind: ContextDescriptorKind
        switch specification.kind {
        case .structure:
            (coreSize, classRecordsSize, contextKind) = (RecordFields<StructDescriptor.Layout>.size, 0, .struct)
        case .enumeration:
            (coreSize, classRecordsSize, contextKind) = (RecordFields<EnumDescriptor.Layout>.size, 0, .enum)
        case .class(let classSpecification):
            (coreSize, classRecordsSize, contextKind) = (RecordFields<ClassDescriptor.Layout>.size, trailingSize(of: classSpecification), .class)
        }
        let genericContextSize = size(of: specification.genericContext)
        let address = try image.allocate(coreSize + genericContextSize + classRecordsSize)

        // The three kinds begin with the same fields.
        let fields = RecordFields<StructDescriptor.Layout>(at: address)
        try image.setUInt32(
            contextFlags(kind: contextKind, isUnique: specification.isUnique, isGeneric: specification.genericContext != nil, kindSpecificFlags: typeFlags(of: specification)),
            at: fields.address(of: \.flags)
        )
        try setReference(specification.parent, at: fields.address(of: \.parent))
        try image.setRelativeReference(at: fields.address(of: \.name), to: nameAddress(of: specification))
        try image.setRelativeReference(at: fields.address(of: \.accessFunctionPtr), to: specification.accessFunction)
        try image.setRelativeReference(at: fields.address(of: \.fieldDescriptor), to: specification.fieldDescriptor ?? emptyFieldDescriptor())

        let genericContextAddress = address + UInt64(coreSize)
        if let genericContext = specification.genericContext {
            let header = RecordFields<TypeGenericContextDescriptorHeader.Layout>(at: genericContextAddress)
            try image.setRelativeReference(at: header.address(of: \.instantiationCache), to: genericContext.instantiationCache)
            try image.setRelativeReference(at: header.address(of: \.defaultInstantiationPattern), to: genericContext.defaultInstantiationPattern)
            try write(genericContext.signature, at: header.address(of: \.base))
        }

        switch specification.kind {
        case .structure(let fieldCount, let fieldOffsetVectorOffset):
            try image.setUInt32(fieldCount, at: fields.address(of: \.numFields))
            try image.setUInt32(fieldOffsetVectorOffset, at: fields.address(of: \.fieldOffsetVector))
        case .enumeration(let payloadCaseCountAndPayloadSizeOffset, let emptyCaseCount):
            let enumFields = RecordFields<EnumDescriptor.Layout>(at: address)
            try image.setUInt32(payloadCaseCountAndPayloadSizeOffset, at: enumFields.address(of: \.numPayloadCasesAndPayloadSizeOffset))
            try image.setUInt32(emptyCaseCount, at: enumFields.address(of: \.numEmptyCases))
        case .class(let classSpecification):
            try write(classSpecification, of: RecordFields(at: address), trailingAddress: genericContextAddress + UInt64(genericContextSize))
        }
        return address
    }

    /// Where the class descriptor at `address`, written with `genericContext`,
    /// refers to its resilient superclass: for a superclass whose own record
    /// is written after the class's.
    func resilientSuperclassAddress(ofClassAt address: UInt64, genericContext: TypeDescriptorSpecification.GenericContext?) -> UInt64 {
        address + UInt64(RecordFields<ClassDescriptor.Layout>.size + size(of: genericContext))
    }

    private func size(of genericContext: TypeDescriptorSpecification.GenericContext?) -> Int {
        guard let genericContext else { return 0 }
        return typeGenericHeaderPrefixSize + size(of: genericContext.signature)
    }

    /// The instantiation cache and pattern in front of a type's signature.
    private var typeGenericHeaderPrefixSize: Int {
        RecordFields<TypeGenericContextDescriptorHeader.Layout>.size - RecordFields<GenericContextDescriptorHeader.Layout>.size
    }

    // MARK: - Flags

    /// The bits `TypeContextDescriptorFlags` reads.
    private func typeFlags(of specification: TypeDescriptorSpecification) -> UInt16 {
        var flags: UInt16 = 0
        if !specification.importInfo.isEmpty {
            flags |= 1 << 2
        }
        if case .class(let classSpecification) = specification.kind {
            if case .resilient(_, let superclassKind, _) = classSpecification.bounds {
                flags |= 1 << 13 | UInt16(superclassKind.rawValue) << 9
            }
            if classSpecification.areImmediateMembersNegative {
                flags |= 1 << 12
            }
            if classSpecification.vTable != nil {
                flags |= 1 << 15
            }
        }
        return flags
    }

    // MARK: - Names

    private func nameAddress(of specification: TypeDescriptorSpecification) throws -> UInt64 {
        let importInfo = specification.importInfo
        guard !importInfo.isEmpty else {
            return try address(ofString: specification.name)
        }
        // The name, then one string per component, then an empty one.
        var strings = [specification.name]
        if let abiName = importInfo.abiName {
            strings.append("N" + abiName)
        }
        if importInfo.isCTypedef {
            strings.append("S" + TypeImportInfo.cTypedefSymbolNamespace)
        }
        if let relatedEntityName = importInfo.relatedEntityName {
            strings.append("R" + relatedEntityName)
        }
        strings.append("")
        return try image.append(strings.flatMap { Array($0.utf8) + [0] })
    }

    // MARK: - Classes

    private func trailingSize(of specification: ClassSpecification) -> Int {
        var size = 0
        if case .resilient = specification.bounds {
            size += RecordFields<ResilientSuperclass.Layout>.size
        }
        if let vTable = specification.vTable {
            size += RecordFields<VTableDescriptorHeader.Layout>.size + vTable.methods.count * RecordFields<MethodDescriptor.Layout>.size
        }
        return size
    }

    private func write(_ specification: ClassSpecification, of fields: RecordFields<ClassDescriptor.Layout>, trailingAddress: UInt64) throws {
        try image.setRelativeReference(at: fields.address(of: \.superclassType), to: specification.superclassName)
        try image.setUInt32(specification.immediateMemberCount, at: fields.address(of: \.numImmediateMembers))
        try image.setUInt32(specification.fieldCount, at: fields.address(of: \.numFields))
        try image.setUInt32(specification.fieldOffsetVectorOffset, at: fields.address(of: \.fieldOffsetVectorOffset))

        let negativeSizeAddress = fields.address(of: \.metadataNegativeSizeInWordsOrResilientMetadataBounds)
        var trailingAddress = trailingAddress
        switch specification.bounds {
        case .fixed(let negativeSizeInWords, let positiveSizeInWords):
            try image.setUInt32(negativeSizeInWords, at: negativeSizeAddress)
            try image.setUInt32(positiveSizeInWords, at: fields.address(of: \.metadataPositiveSizeInWordsOrExtraClassFlags))
        case .resilient(let boundsAddress, _, let superclass):
            // No positive size: the field holds further flags then, none of
            // which an old class has.
            try image.setRelativeReference(at: negativeSizeAddress, to: boundsAddress)
            let resilientSuperclass = RecordFields<ResilientSuperclass.Layout>(at: trailingAddress)
            try image.setRelativeReference(at: resilientSuperclass.address(of: \.superclass), to: superclass)
            trailingAddress = resilientSuperclass.end
        }

        guard let vTable = specification.vTable else { return }
        let vTableHeader = RecordFields<VTableDescriptorHeader.Layout>(at: trailingAddress)
        try image.setUInt32(vTable.offsetInWords, at: vTableHeader.address(of: \.vTableOffset))
        try image.setUInt32(UInt32(vTable.methods.count), at: vTableHeader.address(of: \.vTableSize))
        var methodFields = RecordFields<MethodDescriptor.Layout>(at: vTableHeader.end)
        for method in vTable.methods {
            try image.setUInt32(method.flags.rawValue, at: methodFields.address(of: \.flags))
            try image.setRelativeReference(at: methodFields.address(of: \.implementation), to: method.implementation)
            methodFields = RecordFields(at: methodFields.end)
        }
    }
}
