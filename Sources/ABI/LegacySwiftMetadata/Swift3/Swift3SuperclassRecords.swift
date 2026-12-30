import MachOBase
import MachOSwiftSection

/// The superclasses of classes, as Swift 3.0.1 to 3.1 recorded them: a field
/// descriptor had no place for one before Swift 4.0.
///
/// Each is in `__swift3_assocty` and looks like a conformance to `AnyObject`,
/// a protocol then, with the superclass for an associated type called `super`.
/// For a generic class, and for one whose superclass is generic, nothing else
/// in the file has it.
struct Swift3SuperclassRecords {
    /// `AnyObject` as the type of a value. No other conformance to it has a
    /// record: it asks for no associated type.
    private static let protocolTypeName = "Ps9AnyObject_"

    /// Where the superclass's name is referred to, generic arguments included,
    /// by the class's name as the image spells it.
    private(set) var references: [String: Swift3NameReference] = [:]
    /// Whether a class with a field descriptor and no superclass here has none.
    /// The compiler wrote the two together, and one for every Objective-C class
    /// it came across too, so a file without any is taken to be of Swift 3.0.0,
    /// which wrote none.
    private(set) var isComplete = false

    /// Knows none, for an image of a compiler that did not write any.
    init() {}

    /// Reads the section. Where the records end is told by whoever reads the
    /// associated types in it.
    init(image: LegacyImage, skippedRecords: SkippedRecordList) throws {
        let section = Swift3AssociatedTypeRecords.section
        let placement = try Swift3AssociatedTypeRecords.Placement(in: image)
        var isEveryRecordReadable = placement.damagedAddress == nil
        for record in placement.records where Self.isSuperclassRecord(at: record.address, in: image) {
            let entry = skippedRecords.reading(section: section, address: record.address) {
                let fields = RecordFields<AssociatedTypeDescriptor.Layout>(at: record.address)
                let superclassFields = RecordFields<AssociatedTypeRecord.Layout>(at: fields.end)
                guard superclassFields.end <= record.end,
                      let className = try image.relativeTarget(at: fields.address(of: \.conformingTypeName)),
                      try image.relativeTarget(at: superclassFields.address(of: \.substitutedTypeName)) != nil
                else {
                    throw UnreadableRecordError(reason: "it does not say which class has which superclass")
                }
                return try (
                    className: image.string(at: className),
                    reference: Swift3NameReference(address: superclassFields.address(of: \.substitutedTypeName), section: section, recordAddress: record.address)
                )
            }
            guard let entry else {
                isEveryRecordReadable = false
                continue
            }
            if references[entry.className] == nil {
                references[entry.className] = entry.reference
            }
        }
        isComplete = isEveryRecordReadable && !references.isEmpty
    }

    /// Whether the record of `__swift3_assocty` at `address` is a superclass's
    /// and no conformance's.
    static func isSuperclassRecord(at address: UInt64, in image: LegacyImage) -> Bool {
        let fields = RecordFields<AssociatedTypeDescriptor.Layout>(at: address)
        let expectedBytes = Array(protocolTypeName.utf8) + [0]
        guard let protocolName = try? image.relativeTarget(at: fields.address(of: \.protocolTypeName)),
              let nameBytes = try? image.bytes(at: protocolName, count: expectedBytes.count)
        else { return false }
        return nameBytes == expectedBytes
    }
}

/// A relative reference from a record to a mangled name.
struct Swift3NameReference {
    let address: UInt64
    let section: String
    let recordAddress: UInt64
}
