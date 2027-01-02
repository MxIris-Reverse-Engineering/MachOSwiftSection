#if os(macOS)

extension Swift3Assembly {
    // MARK: - Protocols

    package static let classProtocolFlags = 0x5
    package static let anyProtocolFlags = 0x7
    /// Of a protocol whose requirements are called as Objective-C methods.
    package static let objectiveCDispatchProtocolFlags = 0x1

    /// A record for `__DATA`: it has pointers. `mangledName` is that of the
    /// type of a value conforming to the protocol, prefix included. The
    /// inherited protocols are symbols, of this library or another; `nil` is a
    /// null pointer. With `flags` of zero and a plain name, it is an
    /// Objective-C protocol.
    package static func `protocol`(
        _ symbol: String,
        mangledName: String,
        flags: Int = Swift3Assembly.anyProtocolFlags,
        inheritedProtocols: [String?] = [],
        claimedInheritedProtocolCount: Int? = nil,
        isExported: Bool = false
    ) -> String {
        """
        \(isExported ? ".globl \"_\(symbol)\"" : "")
        .p2align 3
        "_\(symbol)":
        .quad 0
        .quad "_name_of_\(symbol)"
        .quad \(inheritedProtocols.isEmpty ? "0" : "\"_inherited_by_\(symbol)\"")
        .space 40
        .long 72
        .long \(flags)
        .long 0
        .long 0
        "_inherited_by_\(symbol)":
        .quad \(claimedInheritedProtocolCount ?? inheritedProtocols.count)
        \(pointers(to: inheritedProtocols))
        "_name_of_\(symbol)":
        .asciz "\(mangledName)"
        .p2align 3
        """
    }

    // MARK: - Witness tables

    /// A record for `__DATA`. Unlike in Swift 4.2, nothing in it says which
    /// conformance it is for. `nil` is a pointer the runtime fills in.
    package static func witnessTable(_ symbol: String, _ targets: [String?], isExported: Bool = false) -> String {
        """
        \(isExported ? ".globl \"_\(symbol)\"" : "")
        .p2align 3
        "_\(symbol)":
        \(pointers(to: targets))
        """
    }

    /// In a list of pointers, the address of a function no symbol names.
    package static let namelessFunction = "nameless_function"

    private static func pointers(to targets: [String?]) -> String {
        targets.map { target in
            switch target {
            case nil: ".quad 0"
            case namelessFunction?: ".quad _legacy_fixture_function + 1"
            case let target?: ".quad \"_\(target)\""
            }
        }.joined(separator: "\n")
    }

    // MARK: - Imported classes

    /// The metadata of a Core Foundation class, which has the class's mangled
    /// name in front of it; for `__DATA`.
    package static func foreignClassMetadata(_ symbol: String, mangledName: String) -> String {
        """
        .p2align 3
        .quad "_name_of_\(symbol)"
        .space 24
        "_\(symbol)":
        .quad 16
        .space 32
        "_name_of_\(symbol)":
        .asciz "\(mangledName)"
        .p2align 3
        """
    }

    // MARK: - Associated types

    /// The record of one conformance in `__swift3_assocty`. All names are
    /// symbols of strings; the protocol's is that of the type of a value
    /// conforming to it, without a prefix.
    package static func associatedTypes(
        _ symbol: String,
        of typeName: String?,
        to protocolName: String?,
        claimedCount: Int? = nil,
        claimedRecordSize: Int = 8,
        _ associatedTypes: [(name: String?, typeName: String?)]
    ) -> String {
        """
        "_\(symbol)":
        \(Swift4_2Assembly.reference(to: typeName))
        \(Swift4_2Assembly.reference(to: protocolName))
        .long \(claimedCount ?? associatedTypes.count)
        .long \(claimedRecordSize)
        \(associatedTypes.map { "\(Swift4_2Assembly.reference(to: $0.name))\n\(Swift4_2Assembly.reference(to: $0.typeName))" }.joined(separator: "\n"))
        """
    }

    /// The names every ``superclass(_:of:named:)`` refers to, for the names of
    /// the library.
    package static let superclassRecordNames = [
        Swift4_2Assembly.string("superclass_protocol_type", "Ps9AnyObject_"),
        Swift4_2Assembly.string("superclass_name", "super"),
    ].joined(separator: "\n")

    /// What Swift 3.0.1 to 3.1 have in `__swift3_assocty` for a class with a
    /// superclass. Both names are symbols of strings, the superclass's with its
    /// generic arguments.
    package static func superclass(_ symbol: String, of typeName: String?, named superclassName: String?) -> String {
        associatedTypes(symbol, of: typeName, to: "superclass_protocol_type", [(name: "superclass_name", typeName: superclassName)])
    }
}

extension LegacyMetadataFixture {
    /// The library with functions that have these symbols, given without the
    /// underscore that begins each.
    package func addingFunctions(_ symbols: String...) -> Self {
        var fixture = self
        for (index, symbol) in symbols.enumerated() {
            fixture.declarations += """

            void legacy_fixture_named_function_\(index)(void) __asm__("_\(symbol)");
            void legacy_fixture_named_function_\(index)(void) {}
            """
        }
        return fixture
    }
}

#endif
