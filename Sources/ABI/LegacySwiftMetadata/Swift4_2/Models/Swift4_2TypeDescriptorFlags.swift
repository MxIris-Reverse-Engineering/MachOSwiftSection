import SwiftStdlibToolbox

/// The kind-specific half of a type descriptor's flags.
struct Swift4_2TypeDescriptorFlags: Sendable, Equatable {
    let rawValue: UInt16

    init(rawValue: UInt16) {
        self.rawValue = rawValue
    }

    /// Whether the type is a C typedef made a type of its own.
    @BitField(bits: 1)
    var isCTypedef: Bool

    /// Whether the compiler writes the type a field descriptor, unless told to
    /// write none at all. It has none for a C or `@objc` enum, a value of which
    /// need not be any of its cases, nor for a struct with an alignment of its
    /// own.
    @BitField(bits: 2)
    var isReflectable: Bool

    /// Whether the importer made the type up for a C declaration. The name is
    /// then the declaration's, and behind it is a second string saying which
    /// of the types made up for it this is.
    @BitField(bits: 3)
    var isSynthesizedRelatedEntity: Bool

    @BitField(bits: 11)
    var areImmediateMembersNegative: Bool

    /// 0 for a descriptor, 1 for a slot with the address of one, 3 for a slot
    /// with the address of an Objective-C class: the numbers of Swift 5's
    /// `TypeReferenceKind`. 2 is reserved.
    @BitField(bits: 12..<14)
    var superclassReferenceKind: UInt8

    @BitField(bits: 14)
    var hasResilientSuperclass: Bool

    @BitField(bits: 15)
    var hasVTable: Bool
}
