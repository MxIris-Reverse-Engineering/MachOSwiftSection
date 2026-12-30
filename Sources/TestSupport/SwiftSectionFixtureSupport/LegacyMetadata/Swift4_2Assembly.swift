#if os(macOS)

/// Writes the records of Swift 4.2 as assembly, for ``LegacyMetadataFixture``.
///
/// Every record starts with a symbol of its own, given without the underscore
/// that begins it, and ends 4-byte aligned. The strings a record needs follow
/// it under symbols derived from its own.
package enum Swift4_2Assembly {
    /// A relative reference, with the bits that say what kind it is.
    package static func reference(to symbol: String?, flags: Int = 0) -> String {
        guard let symbol else { return ".long 0" }
        return ".long \"_\(symbol)\" - . + \(flags)"
    }

    // MARK: - Contexts

    package static func module(_ symbol: String, name: String) -> String {
        """
        "_\(symbol)":
        .long 0
        .long 0
        \(reference(to: "\(symbol)_name"))
        \(string("\(symbol)_name", name))
        """
    }

    package static func anonymousContext(_ symbol: String, parent: String) -> String {
        """
        "_\(symbol)":
        .long 0x42
        \(reference(to: parent))
        """
    }

    /// The metadata of a class with the name the Objective-C runtime knows it
    /// by; for `__DATA`. The class list has the address of it.
    package static func classMetadata(_ symbol: String, descriptor: String, runtimeName: String) -> String {
        // The low bit of the pointer to the class's data marks a Swift class.
        """
        .p2align 3
        "_\(symbol)":
        .space 32
        .quad "_\(symbol)_data" + 1
        .space 24
        .quad "_\(descriptor)"
        .quad 0
        "_\(symbol)_data":
        .space 24
        .quad "_\(symbol)_name"
        "_\(symbol)_name":
        .asciz "\(runtimeName)"
        .p2align 3
        """
    }

    package static func extensionContext(_ symbol: String, module: String, extendedTypeName: String, genericSignature: GenericSignature? = nil) -> String {
        """
        "_\(symbol)":
        .long \(genericSignature == nil ? "0x41" : "0xC1")
        \(reference(to: module))
        \(reference(to: extendedTypeName))
        \(genericSignature?.assembly ?? "")
        """
    }

    /// `kindFlags` are the high half of the flags: 4, reflectable, is what
    /// nearly every type has.
    package static func type(
        _ symbol: String,
        kind: Int,
        name: String,
        nameSuffix: String? = nil,
        parent: String,
        kindFlags: Int = 4,
        isUnique: Bool = true,
        accessFunction: String? = "legacy_fixture_function",
        layout: [String],
        genericSignature: GenericSignature? = nil,
        trailingRecords: String = ""
    ) -> String {
        let flags = kindFlags << 16 | (genericSignature == nil ? 0 : 0x80) | (isUnique ? 0x40 : 0) | kind
        let genericRecords = genericSignature.map { signature in
            [reference(to: signature.instantiationCache), reference(to: signature.instantiationPattern), signature.assembly].joined(separator: "\n")
        }
        let nameSuffixString = nameSuffix.map { ".asciz \"\($0)\"" }
        return """
        "_\(symbol)":
        .long \(flags)
        \(reference(to: parent))
        \(reference(to: "\(symbol)_name"))
        \(reference(to: accessFunction))
        \(layout.joined(separator: "\n"))
        \(genericRecords ?? "")
        \(trailingRecords)
        "_\(symbol)_name":
        .asciz "\(name)"
        \(nameSuffixString ?? "")
        .p2align 2
        """
    }

    package static func structure(_ symbol: String, name: String, parent: String, fieldCount: Int = 0, genericSignature: GenericSignature? = nil) -> String {
        type(symbol, kind: 17, name: name, parent: parent, layout: [".long \(fieldCount)", ".long 2"], genericSignature: genericSignature)
    }

    package static func enumeration(_ symbol: String, name: String, parent: String, payloadCaseCount: Int, emptyCaseCount: Int) -> String {
        type(symbol, kind: 18, name: name, parent: parent, layout: [".long \(payloadCaseCount)", ".long \(emptyCaseCount)"])
    }

    package struct Superclass {
        /// 0 for a descriptor, 1 for a slot with its address, 3 for a slot with
        /// the address of an Objective-C class.
        package let kind: Int
        package let symbol: String

        package init(kind: Int, symbol: String) {
            self.kind = kind
            self.symbol = symbol
        }
    }

    package struct Method {
        package let flags: Int
        package let implementation: String?

        package init(flags: Int, implementation: String?) {
            self.flags = flags
            self.implementation = implementation
        }
    }

    package static func `class`(
        _ symbol: String,
        name: String,
        parent: String,
        superclass: Superclass? = nil,
        resilientBounds: String? = nil,
        fieldCount: Int = 0,
        methods: [Method] = [],
        genericSignature: GenericSignature? = nil
    ) -> String {
        let kindFlags = 4
            | (superclass?.kind ?? 0) << 12
            | (resilientBounds == nil ? 0 : 1 << 14)
            | (methods.isEmpty ? 0 : 1 << 15)
        let methodRecords = methods.map { "\(reference(to: $0.implementation))\n.long \($0.flags)" }
        return type(
            symbol,
            kind: 16,
            name: name,
            parent: parent,
            kindFlags: kindFlags,
            layout: [
                reference(to: superclass?.symbol),
                resilientBounds == nil ? ".long 2" : reference(to: resilientBounds),
                resilientBounds == nil ? ".long 13" : ".long 0",
                ".long \(methods.count + fieldCount)",
                ".long \(fieldCount)",
                ".long 10",
            ],
            genericSignature: genericSignature,
            trailingRecords: methods.isEmpty ? "" : ([".long 11", ".long \(methods.count)"] + methodRecords).joined(separator: "\n")
        )
    }

    // MARK: - Generic signatures

    package struct GenericSignature {
        /// Every parameter in scope.
        package var parameterCount: Int
        package var requirements: [Requirement] = []
        package var instantiationCache: String?
        package var instantiationPattern: String?

        package init(parameterCount: Int, requirements: [Requirement] = [], instantiationCache: String? = nil, instantiationPattern: String? = nil) {
            self.parameterCount = parameterCount
            self.requirements = requirements
            self.instantiationCache = instantiationCache
            self.instantiationPattern = instantiationPattern
        }

        /// Without the two references a type has in front.
        package var assembly: String {
            let witnessTableCount = requirements.count { $0.flags & 0x40 != 0 }
            let padding = (4 - parameterCount % 4) % 4
            let header = [
                ".short \(parameterCount)",
                ".short \(requirements.count)",
                ".short \(parameterCount)",
                ".short \(witnessTableCount)",
            ]
            let parameters = Array(repeating: ".byte 0x80", count: parameterCount) + Array(repeating: ".byte 0", count: padding)
            return (header + parameters + requirements.map(\.assembly)).joined(separator: "\n")
        }
    }

    package struct Requirement {
        package let flags: Int
        package let parameter: String
        package let content: String

        package init(flags: Int, parameter: String, content: String) {
            self.flags = flags
            self.parameter = parameter
            self.content = content
        }

        package var assembly: String {
            ".long \(flags)\n\(parameter)\n\(content)"
        }

        /// The parameter at `index` of all in scope.
        package static func parameter(_ index: Int) -> String {
            ".long \(index << 1)"
        }

        /// The associated type at the end of the path at `symbol`.
        package static func associatedType(path symbol: String) -> String {
            Swift4_2Assembly.reference(to: symbol, flags: 1)
        }

        package static func conformance(of parameter: String, toProtocolAt symbol: String) -> Requirement {
            Requirement(flags: 0x40, parameter: parameter, content: Swift4_2Assembly.reference(to: symbol))
        }

        package static func conformance(of parameter: String, toProtocolInSlot symbol: String, hasWitnessTable: Bool = true) -> Requirement {
            Requirement(flags: hasWitnessTable ? 0x40 : 0, parameter: parameter, content: Swift4_2Assembly.reference(to: symbol, flags: 1))
        }

        package static func sameType(_ parameter: String, name symbol: String) -> Requirement {
            Requirement(flags: 1, parameter: parameter, content: Swift4_2Assembly.reference(to: symbol))
        }

        package static func superclass(of parameter: String, name symbol: String) -> Requirement {
            Requirement(flags: 2, parameter: parameter, content: Swift4_2Assembly.reference(to: symbol))
        }

        package static func anyObject(_ parameter: String) -> Requirement {
            Requirement(flags: 0x1F, parameter: parameter, content: ".long 0")
        }
    }

    /// One step from the parameter at `parameterIndex`: requirement
    /// `requirementIndex` of the protocol. The compiler doubles the index.
    package static func associatedTypePath(_ symbol: String, parameterIndex: Int, protocolReference: String, requirementIndex: Int) -> String {
        """
        "_\(symbol)":
        .long \(parameterIndex << 1)
        \(protocolReference)
        .long \(requirementIndex)
        .long 0
        """
    }

    // MARK: - Protocols

    package struct ProtocolRequirement {
        /// The kind, and 0x10 for an instance member.
        package let flags: Int
        package var dispatchThunk: String?
        package var defaultImplementation: String?

        package init(flags: Int, dispatchThunk: String? = nil, defaultImplementation: String? = nil) {
            self.flags = flags
            self.dispatchThunk = dispatchThunk
            self.defaultImplementation = defaultImplementation
        }
    }

    package static let classProtocolFlags = 0x5
    package static let anyProtocolFlags = 0x7
    package static let resilientProtocolFlag = 0x400

    /// A record for `__DATA`: it has pointers. The inherited protocols are
    /// symbols, of this library or another.
    package static func `protocol`(
        _ symbol: String,
        mangledName: String,
        flags: Int = Swift4_2Assembly.anyProtocolFlags,
        inheritedProtocols: [String] = [],
        superclass: String? = nil,
        requirements: [ProtocolRequirement],
        associatedTypeNames: String? = nil,
        isExported: Bool = false
    ) -> String {
        let export = isExported ? ".globl \"_\(symbol)\"" : ""
        let inheritedProtocolList = inheritedProtocols.isEmpty ? "" : """
        "_\(symbol)_inherited":
        .quad \(inheritedProtocols.count)
        \(inheritedProtocols.map { ".quad \"_\($0)\"" }.joined(separator: "\n"))
        """
        let requirementRecords = requirements.map { requirement in
            [".long \(requirement.flags)", reference(to: requirement.dispatchThunk), reference(to: requirement.defaultImplementation)].joined(separator: "\n")
        }
        return """
        .p2align 3
        \(export)
        "_\(symbol)":
        .quad 0
        .quad "_\(symbol)_name"
        .quad \(inheritedProtocols.isEmpty ? "0" : "\"_\(symbol)_inherited\"")
        .space 40
        .long 72
        .long \(flags)
        .long \(requirements.count)
        \(reference(to: requirements.isEmpty ? nil : "\(symbol)_requirements"))
        \(reference(to: superclass))
        \(reference(to: associatedTypeNames == nil ? nil : "\(symbol)_associated_types"))
        \(inheritedProtocolList)
        "_\(symbol)_requirements":
        \(requirementRecords.joined(separator: "\n"))
        "_\(symbol)_name":
        .asciz "\(mangledName)"
        "_\(symbol)_associated_types":
        .asciz "\(associatedTypeNames ?? "")"
        .p2align 3
        """
    }

    /// One whose requirements have a kind and nothing else.
    package static func `protocol`(_ symbol: String, mangledName: String, requirementKinds: [Int] = [], associatedTypeNames: String? = nil, isExported: Bool = false) -> String {
        `protocol`(
            symbol,
            mangledName: mangledName,
            requirements: requirementKinds.map { ProtocolRequirement(flags: $0) },
            associatedTypeNames: associatedTypeNames,
            isExported: isExported
        )
    }

    // MARK: - Conformances

    package struct ConformingType {
        package let kind: Int
        package let symbol: String

        package init(kind: Int, symbol: String) {
            self.kind = kind
            self.symbol = symbol
        }

        package static func descriptor(_ symbol: String) -> Self { Self(kind: 0, symbol: symbol) }
        package static func descriptor(inSlot symbol: String) -> Self { Self(kind: 1, symbol: symbol) }
        package static func objectiveCClassName(_ symbol: String) -> Self { Self(kind: 2, symbol: symbol) }
        package static func objectiveCClass(inSlot symbol: String) -> Self { Self(kind: 3, symbol: symbol) }
    }

    package struct WitnessTableReference {
        package let kind: Int
        package let symbol: String

        package static func table(_ symbol: String) -> Self { Self(kind: 0, symbol: symbol) }
        package static func function(_ symbol: String) -> Self { Self(kind: 1, symbol: symbol) }
        package static func conditionalFunction(_ symbol: String) -> Self { Self(kind: 2, symbol: symbol) }
    }

    /// `protocolReference` and `module` are whole directives, see
    /// ``reference(to:flags:)``.
    package static func conformance(
        _ symbol: String,
        of type: ConformingType,
        to protocolReference: String,
        witnessTable: WitnessTableReference,
        isSynthesizedNonUnique: Bool = false,
        retroactiveIn module: String? = nil,
        conditionalRequirements: [Requirement] = []
    ) -> String {
        let flags = witnessTable.kind
            | type.kind << 3
            | (module == nil ? 0 : 0x40)
            | (isSynthesizedNonUnique ? 0x80 : 0)
            | conditionalRequirements.count << 8
        return """
        "_\(symbol)":
        \(protocolReference)
        \(reference(to: type.symbol))
        \(reference(to: witnessTable.symbol))
        .long \(flags)
        \(module ?? "")
        \(conditionalRequirements.map(\.assembly).joined(separator: "\n"))
        """
    }

    /// A record for `__DATA`: the conformance's address and one witness.
    package static func witnessTable(_ symbol: String, conformance: String) -> String {
        """
        .p2align 3
        "_\(symbol)":
        .quad "_\(conformance)"
        .quad "_legacy_fixture_function"
        """
    }

    /// What a witness table made at run time is made from.
    package static func genericWitnessTable(_ symbol: String, witnessTable: String, resilientWitnesses: String? = nil) -> String {
        """
        "_\(symbol)":
        .short 2
        .short 0
        .long 0
        \(reference(to: witnessTable))
        \(reference(to: resilientWitnesses))
        .long 0
        .long 0
        """
    }

    /// The witnesses of another image's protocol: the slot of the
    /// requirement's dispatch thunk and the implementation of each.
    package static func resilientWitnesses(_ symbol: String, claimedCount: Int? = nil, _ witnesses: [(slot: String, implementation: String?)]) -> String {
        """
        "_\(symbol)":
        .long \(claimedCount ?? witnesses.count)
        \(witnesses.map { "\(reference(to: $0.slot))\n\(reference(to: $0.implementation))" }.joined(separator: "\n"))
        """
    }

    package enum WitnessTableFunction {
        /// Hands the ``genericWitnessTable(_:witnessTable:resilientWitnesses:)``
        /// at the symbol to the runtime.
        case instantiating(String)
        /// As ``instantiating(_:)``, for a function with arguments to pass on.
        case instantiatingWithArguments(String)
        case returning(String)
        /// Written in no way a 4.2 compiler does.
        case unknown

        /// Up to the four bytes with the distance.
        fileprivate var opcodes: String {
            switch self {
            case .instantiating: "0x55, 0x48, 0x89, 0xE5, 0x48, 0x8D, 0x3D"
            case .instantiatingWithArguments: "0x55, 0x48, 0x89, 0xE5, 0x48, 0x89, 0xF0, 0x48, 0x89, 0xF9, 0x48, 0x8D, 0x3D"
            case .returning: "0x55, 0x48, 0x89, 0xE5, 0x48, 0x8D, 0x05"
            case .unknown: "0x31, 0xC0, 0xC3"
            }
        }

        fileprivate var target: String? {
            switch self {
            case .instantiating(let symbol), .instantiatingWithArguments(let symbol), .returning(let symbol): symbol
            case .unknown: nil
            }
        }
    }

    /// The access function of a witness table, as bytes: the section it is in
    /// makes no difference to who reads it.
    package static func witnessTableFunction(_ symbol: String, _ function: WitnessTableFunction) -> String {
        // The distance counts from the end of the instruction, which is the
        // end of the distance itself.
        """
        "_\(symbol)":
        .byte \(function.opcodes)
        \(function.target.map { reference(to: $0, flags: -4) } ?? "")
        .byte 0x5D, 0xC3
        .p2align 2
        """
    }

    // MARK: - Names and fields

    package static func string(_ symbol: String, _ contents: String) -> String {
        """
        "_\(symbol)":
        .asciz "\(contents)"
        .p2align 2
        """
    }

    /// A mangled name with a reference to a context, direct or through a
    /// slot, between `prefix` and `suffix`. `compilerSymbol` is a symbol to put
    /// on it beside its own, see ``compilerSymbol(text:referents:)``.
    package static func symbolicName(_ symbol: String, prefix: String = "", context: String, isIndirect: Bool = false, suffix: String = "", compilerSymbol: String? = nil) -> String {
        """
        "_\(symbol)":
        \(compilerSymbol.map { "\"_\($0)\":" } ?? "")
        .ascii "\(prefix)"
        .byte \(isIndirect ? 2 : 1)
        \(reference(to: context))
        .asciz "\(suffix)"
        .p2align 2
        """
    }

    /// What the compiler calls a mangled name with references in it. `text`
    /// is the name with ``referencePlaceholder`` for each reference, and
    /// `referents` what these stand for, separated by spaces.
    package static func compilerSymbol(text: String = Swift4_2Assembly.referencePlaceholder, referents: String) -> String {
        "symbolic \(text) \(referents)"
    }

    /// The control byte of a direct reference, and an underscore for each byte
    /// behind it.
    package static let referencePlaceholder = "\u{1}____"

    package struct Field {
        package let name: String
        /// The symbol of its type's mangled name; an enum case may have none.
        package let typeName: String?
        package var isVariable = false

        package init(name: String, typeName: String?, isVariable: Bool = false) {
            self.name = name
            self.typeName = typeName
            self.isVariable = isVariable
        }
    }

    /// `kind` is 0 for a struct, 1 for a class, 2 for an enum.
    package static func fieldDescriptor(_ symbol: String, typeName: String, superclassName: String? = nil, kind: Int = 0, claimedFieldCount: Int? = nil, fields: [Field] = []) -> String {
        let fieldRecords = fields.map { field in
            [".long \(field.isVariable ? 2 : 0)", reference(to: field.typeName), reference(to: "legacy_field_name_\(field.name)")].joined(separator: "\n")
        }
        return """
        "_\(symbol)":
        \(reference(to: typeName))
        \(reference(to: superclassName))
        .short \(kind)
        .short 12
        .long \(claimedFieldCount ?? fields.count)
        \(fieldRecords.joined(separator: "\n"))
        """
    }

    /// The names fields refer to, each once.
    package static func fieldNames(_ names: String...) -> String {
        names.map { string("legacy_field_name_\($0)", $0) }.joined(separator: "\n")
    }

    /// A pointer slot; `target` is a symbol without its underscore, of this
    /// library or another.
    package static func slot(_ symbol: String, target: String) -> String {
        """
        .p2align 3
        "_\(symbol)":
        .quad "_\(target)"
        """
    }
}

extension LegacyMetadataFixture {
    /// A Swift 4.2 library: `types`, `protocols` and `conformances` are the
    /// entries of its lists, symbols or whole directives.
    package init(
        swift4_2Library name: String,
        types: [String],
        protocols: [String] = [],
        conformances: [String] = [],
        records: [String],
        names: [String] = [],
        fields: [String] = [],
        data: [String] = [],
        undefinedSymbols: [String] = [],
        linkerArguments: [String] = []
    ) {
        func list(_ entries: [String]) -> String {
            entries.map { $0.hasPrefix(".") ? $0 : Swift4_2Assembly.reference(to: $0) }.joined(separator: "\n")
        }
        var sections = [
            Section("__TEXT,__swift4_types", list(types)),
            Section("__TEXT,__swift4_records", records.joined(separator: "\n")),
        ]
        if !protocols.isEmpty {
            sections.append(Section("__TEXT,__swift4_protos", list(protocols)))
        }
        if !conformances.isEmpty {
            sections.append(Section("__TEXT,__swift4_proto", list(conformances)))
        }
        if !names.isEmpty {
            sections.append(Section("__TEXT,__swift4_typeref", names.joined(separator: "\n")))
        }
        if !fields.isEmpty {
            sections.append(Section("__TEXT,__swift4_fieldmd", fields.joined(separator: "\n")))
        }
        if !data.isEmpty {
            sections.append(Section("__DATA,__legacy_data", data.joined(separator: "\n")))
        }
        self.init(name: name, sections: sections, compilerABIVersion: 6)
        // Symbols of images the library is not linked against.
        self.linkerArguments = undefinedSymbols.map { "-Wl,-U,_\($0)" } + linkerArguments
    }
}

#endif
