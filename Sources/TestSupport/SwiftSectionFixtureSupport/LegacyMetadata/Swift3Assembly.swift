#if os(macOS)

/// Writes the records of Swift 3.0 through 4.0 as assembly, for
/// ``LegacyMetadataFixture``.
///
/// As in ``Swift4_2Assembly``, every record starts with a symbol of its own,
/// given without the underscore that begins it, and ends 4-byte aligned. What
/// did not change until 4.2, such as strings, slots and field descriptors, is
/// written with that one.
package enum Swift3Assembly {
    private static func reference(to symbol: String?, flags: Int = 0) -> String {
        Swift4_2Assembly.reference(to: symbol, flags: flags)
    }

    // MARK: - Types

    package enum TypeKind: Int {
        case `class`
        case structure
        case enumeration
        case optional
    }

    package struct GenericParameters {
        /// The parameters the type declares itself.
        package var parameterCount: Int
        /// These and their witness tables.
        package var argumentCount: Int
        /// In words, from the metadata's address.
        package var argumentOffset: Int
        package var isInsideType: Bool
        package var isInsideGenericType: Bool
        /// The symbol of a ``genericPattern(_:addressPoint:metadata:)``.
        package var pattern: String?

        package init(
            parameterCount: Int = 0,
            argumentCount: Int? = nil,
            argumentOffset: Int = 0,
            isInsideType: Bool = false,
            isInsideGenericType: Bool = false,
            pattern: String? = nil
        ) {
            self.parameterCount = parameterCount
            self.argumentCount = argumentCount ?? parameterCount
            self.argumentOffset = argumentOffset
            self.isInsideType = isInsideType
            self.isInsideGenericType = isInsideGenericType
            self.pattern = pattern
        }
    }

    /// `symbol` may be the one the compiler gives a descriptor, so no other
    /// begins with it. `mangledName` is the type's whole mangling without a
    /// prefix, in the grammar of the library's compiler. The layout words are the numbers of
    /// fields and where their offsets are, or the numbers of cases with a
    /// payload and without.
    package static func type(
        _ symbol: String,
        kind: TypeKind,
        mangledName: String,
        layout: (first: Int, second: Int) = (0, 0),
        fieldNames: [String] = [],
        genericParameters: GenericParameters = .init(),
        accessFunction: String? = "legacy_fixture_function"
    ) -> String {
        let genericFlags = (genericParameters.isInsideType ? 1 : 0) | (genericParameters.isInsideGenericType ? 2 : 0)
        let patternAndKind = genericParameters.pattern.map { reference(to: $0, flags: kind.rawValue) } ?? ".long \(kind.rawValue)"
        return """
        "_\(symbol)":
        \(reference(to: "name_of_\(symbol)"))
        .long \(layout.first)
        .long \(layout.second)
        \(reference(to: fieldNames.isEmpty ? nil : "field_names_of_\(symbol)"))
        \(reference(to: "legacy_fixture_function"))
        \(patternAndKind)
        \(reference(to: accessFunction))
        .long \(genericParameters.argumentOffset)
        .long \(genericParameters.argumentCount)
        .long \(genericParameters.parameterCount)
        .long \(genericFlags)
        "_name_of_\(symbol)":
        .asciz "\(mangledName)"
        "_field_names_of_\(symbol)":
        \(fieldNames.map { ".asciz \"\($0)\"" }.joined(separator: "\n"))
        .byte 0
        .p2align 2
        """
    }

    // MARK: - Metadata

    /// The metadata of a struct (kind 1), an enum (2) or `Optional` (3), or of
    /// something else without a descriptor; for `__DATA`.
    package static func valueMetadata(_ symbol: String, kind: Int, descriptor: String?) -> String {
        """
        .p2align 3
        "_\(symbol)":
        .quad \(kind)
        \(distance(to: descriptor))
        """
    }

    /// A class object, which for a Swift class is its metadata; for `__DATA`.
    /// Without a `descriptor` it is an Objective-C class's.
    package static func classObject(
        _ symbol: String,
        descriptor: String?,
        superclass: String? = nil,
        runtimeName: String,
        sizeInWords: Int = 14
    ) -> String {
        """
        .p2align 3
        "_\(symbol)":
        .quad 0
        .quad \(superclass.map { "\"_\($0)\"" } ?? "0")
        .space 16
        .quad "_\(symbol)_data" + \(descriptor == nil ? 0 : 1)
        .space 16
        .long \(sizeInWords * 8)
        .long 16
        \(distance(to: descriptor))
        .quad 0
        "_\(symbol)_data":
        .space 24
        .quad "_\(symbol)_runtime_name"
        "_\(symbol)_runtime_name":
        .asciz "\(runtimeName)"
        .p2align 3
        """
    }

    /// What the metadata of a generic type is made from: a header, and in it
    /// the metadata `addressPoint` bytes behind that. `metadata` is a class
    /// object or a value's metadata; for `__DATA`.
    package static func genericPattern(_ symbol: String, addressPoint: Int, metadata: String) -> String {
        """
        .p2align 3
        "_\(symbol)":
        .quad 0
        .long 0
        .short 1
        .short \(addressPoint)
        .space \(128 + addressPoint)
        \(metadata)
        """
    }

    /// 64 bits, counted from where they are.
    private static func distance(to symbol: String?) -> String {
        symbol.map { ".quad \"_\($0)\" - ." } ?? ".quad 0"
    }

    // MARK: - References to types

    package struct TypeReference {
        fileprivate let kind: Int
        fileprivate let symbol: String
        fileprivate let isIndirect: Bool

        /// The kind the record has, for one no compiler writes too.
        package init(kind: Int, symbol: String, isIndirect: Bool = false) {
            self.kind = kind
            self.symbol = symbol
            self.isIndirect = isIndirect
        }

        package static func metadata(_ symbol: String) -> Self { Self(kind: 1, symbol: symbol) }
        package static func metadata(inSlot symbol: String) -> Self { Self(kind: 1, symbol: symbol, isIndirect: true) }
        /// That of a type imported from C.
        package static func nonuniqueMetadata(_ symbol: String) -> Self { Self(kind: 2, symbol: symbol) }
        package static func descriptor(_ symbol: String) -> Self { Self(kind: 4, symbol: symbol) }
        package static func descriptor(inSlot symbol: String) -> Self { Self(kind: 4, symbol: symbol, isIndirect: true) }
        package static func classObject(_ symbol: String) -> Self { Self(kind: 15, symbol: symbol) }
        package static func classObject(inSlot symbol: String) -> Self { Self(kind: 15, symbol: symbol, isIndirect: true) }

        fileprivate var assembly: String {
            Swift3Assembly.reference(to: symbol, flags: isIndirect ? 1 : 0)
        }
    }

    /// An entry of `__swift2_types`.
    package static func typeRecord(_ type: TypeReference) -> String {
        """
        \(type.assembly)
        .long \(type.kind)
        """
    }

    /// The slot of the protocol ``conformance(of:to:witnessTable:)`` is to
    /// unless it says otherwise, another image's `Hashable`. Every library has
    /// it, and a witness table to go with it.
    package static let hashableSlot = "Hashable_slot"
    package static let hashableWitnessTable = "Hashable_witness_table"

    /// An entry of `__swift2_proto`. `protocolReference` is a whole directive,
    /// see ``Swift4_2Assembly/reference(to:flags:)``.
    package static func conformance(
        of type: TypeReference,
        to protocolReference: String = Swift4_2Assembly.reference(to: Swift3Assembly.hashableSlot, flags: 1),
        witnessTable: String = Swift3Assembly.hashableWitnessTable
    ) -> String {
        """
        \(protocolReference)
        \(type.assembly)
        \(reference(to: witnessTable))
        .long \(type.kind)
        """
    }

    /// The class list with the class objects at the symbols. In a segment of
    /// its own: the linker reads the class list of `__DATA`, and these are no
    /// classes it would take.
    package static func classList(_ classObjects: String...) -> LegacyMetadataFixture.Section {
        LegacyMetadataFixture.Section(
            "__LEGACY,__objc_classlist",
            classObjects.map { Swift4_2Assembly.slot("\($0)_list_entry", target: $0) }.joined(separator: "\n")
        )
    }
}

extension LegacyMetadataFixture {
    /// The compilers with the layout of Swift 3.0, by what they mangle.
    package enum Swift3Release: CaseIterable, Sendable {
        /// 3.0 and 3.1: `_T`.
        case swift3
        /// 4.0: `_T0`.
        case swift4

        fileprivate var compilerABIVersion: UInt8 {
            switch self {
            case .swift3: 4
            case .swift4: 5
            }
        }

        fileprivate var hashableSymbol: String {
            switch self {
            case .swift3: "_TMps8Hashable"
            case .swift4: "_T0s8HashableMp"
            }
        }
    }

    /// A library of Swift 3.0 to 4.0: `types` and `conformances` are the
    /// entries of its lists.
    package init(
        swift3Library name: String,
        release: Swift3Release,
        types: [String] = [],
        conformances: [String] = [],
        records: [String],
        names: [String] = [],
        fields: [String] = [],
        data: [String] = [],
        undefinedSymbols: [String] = [],
        linkerArguments: [String] = []
    ) {
        var sections = [Section("__TEXT,__swift3_records", records.joined(separator: "\n"))]
        if !types.isEmpty {
            sections.append(Section("__TEXT,__swift2_types", types.joined(separator: "\n")))
        }
        if !conformances.isEmpty {
            sections.append(Section("__TEXT,__swift2_proto", conformances.joined(separator: "\n")))
        }
        if !names.isEmpty {
            sections.append(Section("__TEXT,__swift3_typeref", names.joined(separator: "\n")))
        }
        if !fields.isEmpty {
            sections.append(Section("__TEXT,__swift3_fieldmd", fields.joined(separator: "\n")))
        }
        let hashable = [
            Swift4_2Assembly.slot(Swift3Assembly.hashableSlot, target: release.hashableSymbol),
            """
            .p2align 3
            "_\(Swift3Assembly.hashableWitnessTable)":
            .quad "_legacy_fixture_function"
            """,
        ]
        sections.append(Section("__DATA,__legacy_data", (hashable + data).joined(separator: "\n")))
        self.init(name: name, sections: sections, compilerABIVersion: release.compilerABIVersion)
        // Symbols of images the library is not linked against.
        self.linkerArguments = ([release.hashableSymbol] + undefinedSymbols).map { "-Wl,-U,_\($0)" } + linkerArguments
    }
}

#endif
