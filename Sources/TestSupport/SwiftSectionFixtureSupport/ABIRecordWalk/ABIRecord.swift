import Foundation

/// The groups the walk reads the fixture in, one snapshot each.
///
/// Every family starts from one list the ABI layer offers for a whole image
/// (`machO.swift.<list>`); a record reached from several families — a
/// generic context, a mangled name — is described where its owner is.
package enum ABIRecordFamily: String, CaseIterable, Sendable {
    case contextDescriptors
    case protocols
    case protocolConformances
    case associatedTypes
    case builtinTypes
    case fieldDescriptors
    case captureDescriptors
    case multiPayloadEnums
    case accessibleFunctions
    case symbolNamedRecords
    case runtimeMetadata

    /// The families both the file and the loaded image can be walked for.
    package static var readableFromEveryReader: [ABIRecordFamily] {
        allCases.filter { $0 != .runtimeMetadata }
    }
}

/// One record the ABI layer read from the fixture: what kind it is, where it
/// lies, every public member's value, and the records it holds.
package struct ABIRecord: Equatable, Sendable {
    /// The model type the record was read as (`StructDescriptor`).
    package var kind: String
    /// Where the record lies; the renderer spells it as a ``FixturePosition``.
    /// A record not read from the image — a type's runtime metadata — takes
    /// the position of what it describes (the type's descriptor), so that
    /// every top-level heading is unique; `nil` when there is none.
    package var position: Int?
    /// Names the record when `position` cannot: the runtime metadata of a
    /// fixture type is named after the type.
    package var label: String?
    package var fields: [ABIRecordField]
    package var children: [ABIRecord]

    package init(kind: String, position: Int?, label: String? = nil, fields: [ABIRecordField] = [], children: [ABIRecord] = []) {
        self.kind = kind
        self.position = position
        self.label = label
        self.fields = fields
        self.children = children
    }
}

package struct ABIRecordField: Equatable, Sendable {
    package var name: String
    package var value: ABIRecordValue

    package init(name: String, value: ABIRecordValue) {
        self.name = name
        self.value = value
    }
}

/// A member's value, in the forms a snapshot can hold stably.
package indirect enum ABIRecordValue: Equatable, Sendable {
    /// A position in the image, spelled through the symbolizer.
    case position(Int)
    /// A count, an index, a size: rendered in decimal.
    case signed(Int64)
    /// A count, an index, a size: rendered in decimal.
    case unsigned(UInt64)
    /// A flag word or another raw value whose bits mean something: rendered in hex.
    case bits(UInt64)
    case boolean(Bool)
    case text(String)
    case list([ABIRecordValue])
    /// A record the member returned, described in place.
    case record(ABIRecord)
    /// `nil`.
    case absent
    /// The read threw; the walk goes on, so a reader that starts throwing
    /// shows up as a snapshot difference instead of stopping the family.
    case failure(String)
}
