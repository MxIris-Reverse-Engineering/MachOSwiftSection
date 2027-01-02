import SwiftStdlibToolbox

/// What a record refers to a type by.
enum Swift3TypeReferenceKind: UInt8 {
    /// Any type at all; the reference is null.
    case universal = 0
    case metadata = 1
    /// The metadata of a type imported from C, which other images have too.
    case nonuniqueMetadata = 2
    /// A pointer slot with the address of a class object.
    case classObjectSlot = 3
    case descriptor = 4
    /// A class object, which may be an Objective-C class's.
    case classObject = 15
}

struct Swift3TypeReferenceFlags: Sendable, Equatable {
    let rawValue: UInt32

    init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    /// `nil` for a kind no compiler of the time writes.
    @BitField(bits: 0..<4)
    var kind: Swift3TypeReferenceKind?
}
