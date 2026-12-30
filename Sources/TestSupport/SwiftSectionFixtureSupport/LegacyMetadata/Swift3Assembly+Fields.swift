#if os(macOS)

import Demangling
import LegacySwiftMetadata
import MachOKit
import MachOSwiftSection
import Semantic
import SwiftDeclarationRendering
import SwiftDump

extension Swift3Assembly {
    /// Symbols without the underscore that begins them, each on four bytes of
    /// its own: what a rewriter goes by of an accessor or of a field's offset
    /// is its name.
    package static func symbols(_ names: String...) -> String {
        names.map { "\"_\($0)\":\n.long 0" }.joined(separator: "\n")
    }

    /// A field or case of a ``fieldDescriptor(_:typeName:kind:release:claimedFieldCount:fields:)``.
    /// All it says of one besides is whether a case is `indirect`.
    package struct Field {
        package var name: String
        /// The symbol of its type's mangled name, `nil` for a case without a
        /// payload.
        package var typeName: String?
        package var isIndirect: Bool

        package init(_ name: String, typeName: String?, isIndirect: Bool = false) {
            self.name = name
            self.typeName = typeName
            self.isIndirect = isIndirect
        }
    }

    /// An entry of `__swift3_fieldmd`. `kind` is 0 for a struct, 1 for a class,
    /// 2 for an enum, 6 for an `@objc` protocol. The names are written with
    /// ``Swift4_2Assembly/fieldNames(_:)``.
    ///
    /// Only Swift 4.0 has a place for the superclass, which is null here.
    /// Before, a class has a ``superclass(_:of:named:)``.
    package static func fieldDescriptor(
        _ symbol: String,
        typeName: String,
        kind: Int = 0,
        release: LegacyMetadataFixture.Swift3Release = .swift4,
        claimedFieldCount: Int? = nil,
        fields: [Field] = []
    ) -> String {
        let fieldRecords = fields.map { field in
            [
                ".long \(field.isIndirect ? 1 : 0)",
                Swift4_2Assembly.reference(to: field.typeName),
                Swift4_2Assembly.reference(to: "legacy_field_name_\(field.name)"),
            ].joined(separator: "\n")
        }
        let superclassName = switch release {
        case .swift3: ""
        case .swift4: ".long 0"
        }
        return """
        "_\(symbol)":
        \(Swift4_2Assembly.reference(to: typeName))
        \(superclassName)
        .short \(kind)
        .short 12
        .long \(claimedFieldCount ?? fields.count)
        \(fieldRecords.joined(separator: "\n"))
        """
    }

    /// An entry of `__swift3_builtin`: 16 bytes, aligned to 8.
    package static func builtinType(_ symbol: String, typeName: String) -> String {
        """
        "_\(symbol)":
        \(Swift4_2Assembly.reference(to: typeName))
        .long 16
        .long 8
        .long 16
        .long 0
        """
    }

    /// An entry of `__swift3_capture` with the types of the captured values and
    /// one metadata source for each of `sourceTypeNames`. The string all of
    /// those have as their expression is at `<symbol>_source`.
    package static func capture(_ symbol: String, typeNames: [String], sourceTypeNames: [String] = [], claimedTypeCount: Int? = nil) -> String {
        let captureTypes = typeNames.map { Swift4_2Assembly.reference(to: $0) }
        let metadataSources = sourceTypeNames.map { [Swift4_2Assembly.reference(to: $0), Swift4_2Assembly.reference(to: "\(symbol)_source")].joined(separator: "\n") }
        return """
        "_\(symbol)":
        .long \(claimedTypeCount ?? typeNames.count)
        .long \(sourceTypeNames.count)
        .long 0
        \((captureTypes + metadataSources).joined(separator: "\n"))
        """
    }
}

extension LegacyMetadataFixture {
    /// The compiled library, rewritten in the layout of Swift 5.
    package func upgradedMachOFile() throws -> MachOFile {
        try machOFile().upgradingSwiftMetadata()
    }
}

/// What `dump` prints, for a test target that has nothing else to do with it.
package enum DumpedDeclarations {
    package static func types(of machOFile: MachOFile) async throws -> [String] {
        let configuration = DumperConfiguration.demangleOptions(.default)
        var dumps: [String] = []
        for type in try machOFile.swift.types {
            let dump: SemanticString = switch type {
            case .struct(let structType): try await structType.dump(using: configuration, in: machOFile)
            case .enum(let enumType): try await enumType.dump(using: configuration, in: machOFile)
            case .class(let classType): try await classType.dump(using: configuration, in: machOFile)
            }
            dumps.append(dump.string)
        }
        return dumps
    }

    package static func protocols(of machOFile: MachOFile) async throws -> [String] {
        var dumps: [String] = []
        for protocolType in try machOFile.swift.protocols {
            let dump = try await protocolType.dump(using: .demangleOptions(.default), in: machOFile)
            dumps.append(dump.string)
        }
        return dumps
    }
}

#endif
