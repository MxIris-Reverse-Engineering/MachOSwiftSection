import MachOBase
import MachOKit
import MachOSwiftSection
import SwiftStdlibToolbox

/// A struct, enum or class alike. Nothing says what the type is declared in but
/// its name.
@ResolvableLocatableLayoutWrapper
struct Swift3NominalTypeDescriptor {
    struct Layout: LayoutProtocol {
        /// The type's whole mangling, without a prefix.
        let name: RelativeDirectPointer<String?>
        /// What the two words are in Swift 5: the number of fields and where
        /// their offsets are, or the numbers of cases with a payload and
        /// without.
        let firstLayoutWord: UInt32
        let secondLayoutWord: UInt32
        /// The names of the fields or cases, one zero-terminated string behind
        /// the other.
        let fieldNames: RelativeDirectRawPointer
        /// A function returning the types of the fields.
        let fieldTypeAccessor: RelativeDirectRawPointer
        /// A type that is not generic has the kind alone in the word.
        let genericPatternAndKind: RelativeDirectPointerIntPair<Swift3GenericMetadataPattern?, Swift3NominalTypeKind>
        let accessFunction: RelativeDirectRawPointer
        /// Where the generic arguments are in the metadata, in words. In a
        /// class's, everything it adds to its superclass's starts there.
        let genericArgumentOffset: UInt32
        /// How many words these are: the type arguments and the witness
        /// tables. Those of the types around it are not counted, here and in
        /// the next field.
        let genericArgumentCount: UInt32
        let genericParameterCount: UInt32
        let genericParameterFlags: Swift3GenericParameterFlags
    }
}

extension Swift3NominalTypeDescriptor {
    var kind: Swift3NominalTypeKind {
        layout.genericPatternAndKind.value
    }

    func nameAddress(in context: LegacyImageContext) throws -> UInt64? {
        try targetAddress(of: \.name, in: context)
    }

    /// `nil` for a type that is not generic.
    func genericPatternAddress(in context: LegacyImageContext) throws -> UInt64? {
        guard !layout.genericPatternAndKind.isNull else { return nil }
        return try targetAddress(of: \.genericPatternAndKind, in: context)
    }

    func accessFunctionAddress(in context: LegacyImageContext) throws -> UInt64? {
        try targetAddress(of: \.accessFunction, in: context)
    }
}

/// Four values for two bits: any number in a file is one of them.
enum Swift3NominalTypeKind: UInt8 {
    case `class`
    case structure
    case enumeration
    /// An enum too, and `Optional` alone.
    case optional
}

struct Swift3GenericParameterFlags: Sendable, Equatable {
    let rawValue: UInt32

    init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    @BitField(bits: 0)
    var hasEnclosingType: Bool

    @BitField(bits: 1)
    var hasGenericEnclosingType: Bool
}
