import SwiftSectionFixtureSupport

/// Writes the records of Swift 4.2 as assembly, for ``LegacyMetadataFixture``.
///
/// Every record starts with a symbol of its own, given without the underscore
/// that begins it, and ends 4-byte aligned. The strings a record needs follow
/// it under symbols derived from its own.
enum Swift4_2Assembly {
    /// A relative reference, with the bits that say what kind it is.
    static func reference(to symbol: String?, flags: Int = 0) -> String {
        guard let symbol else { return ".long 0" }
        return ".long \"_\(symbol)\" - . + \(flags)"
    }

    // MARK: - Contexts

    static func module(_ symbol: String, name: String) -> String {
        """
        "_\(symbol)":
        .long 0
        .long 0
        \(reference(to: "\(symbol)_name"))
        \(string("\(symbol)_name", name))
        """
    }

    static func anonymousContext(_ symbol: String, parent: String) -> String {
        """
        "_\(symbol)":
        .long 0x42
        \(reference(to: parent))
        """
    }

    static func extensionContext(_ symbol: String, module: String, extendedTypeName: String, genericSignature: GenericSignature? = nil) -> String {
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
    static func type(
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

    static func structure(_ symbol: String, name: String, parent: String, fieldCount: Int = 0, genericSignature: GenericSignature? = nil) -> String {
        type(symbol, kind: 17, name: name, parent: parent, layout: [".long \(fieldCount)", ".long 2"], genericSignature: genericSignature)
    }

    static func enumeration(_ symbol: String, name: String, parent: String, payloadCaseCount: Int, emptyCaseCount: Int) -> String {
        type(symbol, kind: 18, name: name, parent: parent, layout: [".long \(payloadCaseCount)", ".long \(emptyCaseCount)"])
    }

    struct Superclass {
        /// 0 for a descriptor, 1 for a slot with its address, 3 for a slot with
        /// the address of an Objective-C class.
        let kind: Int
        let symbol: String
    }

    struct Method {
        let flags: Int
        let implementation: String?
    }

    static func `class`(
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

    struct GenericSignature {
        /// Every parameter in scope.
        var parameterCount: Int
        var requirements: [Requirement] = []
        var instantiationCache: String?
        var instantiationPattern: String?

        /// Without the two references a type has in front.
        var assembly: String {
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

    struct Requirement {
        let flags: Int
        let parameter: String
        let content: String

        var assembly: String {
            ".long \(flags)\n\(parameter)\n\(content)"
        }

        /// The parameter at `index` of all in scope.
        static func parameter(_ index: Int) -> String {
            ".long \(index << 1)"
        }

        /// The associated type at the end of the path at `symbol`.
        static func associatedType(path symbol: String) -> String {
            Swift4_2Assembly.reference(to: symbol, flags: 1)
        }

        static func conformance(of parameter: String, toProtocolAt symbol: String) -> Requirement {
            Requirement(flags: 0x40, parameter: parameter, content: Swift4_2Assembly.reference(to: symbol))
        }

        static func conformance(of parameter: String, toProtocolInSlot symbol: String, hasWitnessTable: Bool = true) -> Requirement {
            Requirement(flags: hasWitnessTable ? 0x40 : 0, parameter: parameter, content: Swift4_2Assembly.reference(to: symbol, flags: 1))
        }

        static func sameType(_ parameter: String, name symbol: String) -> Requirement {
            Requirement(flags: 1, parameter: parameter, content: Swift4_2Assembly.reference(to: symbol))
        }

        static func superclass(of parameter: String, name symbol: String) -> Requirement {
            Requirement(flags: 2, parameter: parameter, content: Swift4_2Assembly.reference(to: symbol))
        }

        static func anyObject(_ parameter: String) -> Requirement {
            Requirement(flags: 0x1F, parameter: parameter, content: ".long 0")
        }
    }

    /// One step from the parameter at `parameterIndex`: requirement
    /// `requirementIndex` of the protocol. The compiler doubles the index.
    static func associatedTypePath(_ symbol: String, parameterIndex: Int, protocolReference: String, requirementIndex: Int) -> String {
        """
        "_\(symbol)":
        .long \(parameterIndex << 1)
        \(protocolReference)
        .long \(requirementIndex)
        .long 0
        """
    }

    // MARK: - Protocols

    /// A record for `__DATA`: it has pointers. The requirements are kinds.
    static func `protocol`(_ symbol: String, mangledName: String, requirementKinds: [Int] = [], associatedTypeNames: String? = nil, isExported: Bool = false) -> String {
        let export = isExported ? ".globl \"_\(symbol)\"" : ""
        let requirements = requirementKinds.map { ".long \($0)\n.long 0\n.long 0" }.joined(separator: "\n")
        return """
        .p2align 3
        \(export)
        "_\(symbol)":
        .quad 0
        .quad "_\(symbol)_name"
        .space 48
        .long 72
        .long 7
        .long \(requirementKinds.count)
        \(reference(to: requirementKinds.isEmpty ? nil : "\(symbol)_requirements"))
        .long 0
        \(reference(to: associatedTypeNames == nil ? nil : "\(symbol)_associated_types"))
        "_\(symbol)_requirements":
        \(requirements)
        "_\(symbol)_name":
        .asciz "\(mangledName)"
        "_\(symbol)_associated_types":
        .asciz "\(associatedTypeNames ?? "")"
        .p2align 3
        """
    }

    // MARK: - Names and fields

    static func string(_ symbol: String, _ contents: String) -> String {
        """
        "_\(symbol)":
        .asciz "\(contents)"
        .p2align 2
        """
    }

    /// A mangled name starting with a reference to a context, direct or
    /// through a slot, and going on with `suffix`.
    static func symbolicName(_ symbol: String, context: String, isIndirect: Bool = false, suffix: String = "") -> String {
        """
        "_\(symbol)":
        .byte \(isIndirect ? 2 : 1)
        \(reference(to: context))
        .asciz "\(suffix)"
        .p2align 2
        """
    }

    struct Field {
        let name: String
        /// The symbol of its type's mangled name; an enum case may have none.
        let typeName: String?
        var isVariable = false
    }

    /// `kind` is 0 for a struct, 1 for a class, 2 for an enum.
    static func fieldDescriptor(_ symbol: String, typeName: String, superclassName: String? = nil, kind: Int = 0, claimedFieldCount: Int? = nil, fields: [Field] = []) -> String {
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
    static func fieldNames(_ names: String...) -> String {
        names.map { string("legacy_field_name_\($0)", $0) }.joined(separator: "\n")
    }

    /// A pointer slot; `target` is a symbol without its underscore, of this
    /// library or another.
    static func slot(_ symbol: String, target: String) -> String {
        """
        .p2align 3
        "_\(symbol)":
        .quad "_\(target)"
        """
    }
}

extension LegacyMetadataFixture {
    /// A Swift 4.2 library: `types` are the entries of its type list, symbols
    /// or whole directives.
    init(
        swift4_2Library name: String,
        types: [String],
        records: [String],
        names: [String] = [],
        fields: [String] = [],
        data: [String] = [],
        undefinedSymbols: [String] = [],
        linkerArguments: [String] = []
    ) {
        var sections = [
            Section("__TEXT,__swift4_types", types.map { $0.hasPrefix(".") ? $0 : Swift4_2Assembly.reference(to: $0) }.joined(separator: "\n")),
            Section("__TEXT,__swift4_records", records.joined(separator: "\n")),
        ]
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
