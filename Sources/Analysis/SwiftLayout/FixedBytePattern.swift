/// The bits of a value a pattern fixes: which bytes, what they hold, and which
/// bits of each count.
public struct FixedBytePattern: Sendable, Hashable {
    /// One byte of the pattern. The byte at ``offset`` matches when it equals
    /// ``value`` on every bit of ``bitMask``.
    public struct FixedByte: Sendable, Hashable {
        /// Where the byte sits within the value.
        public let offset: Int
        /// What it holds, zero on every bit outside ``bitMask``.
        public let value: UInt8
        /// Which of its bits the pattern fixes.
        public let bitMask: UInt8

        public init(offset: Int, value: UInt8, bitMask: UInt8 = 0xFF) {
            self.offset = offset
            self.value = value & bitMask
            self.bitMask = bitMask
        }
    }

    /// The fixed bytes, by ascending offset. The pattern says nothing about a
    /// byte that is not listed.
    public let bytes: [FixedByte]

    public init(bytes: [FixedByte]) {
        self.bytes = bytes.sorted { $0.offset < $1.offset }
    }
}

/// Why the bytes of an extra inhabitant are not known.
public enum ExtraInhabitantError: Error, Sendable, Hashable {
    /// The layout of the type, or of one it is made of, is not known. A
    /// ``LayoutUnknownReason/typeDescriptorNotFound(qualifiedTypeName:)`` may
    /// be answered by a calculator that reaches more images.
    case layoutUnknown(LayoutUnknownReason)
    /// The type has only `count` extra inhabitants.
    case indexOutOfRange(count: Int)
    /// The image is not arm64 or arm64e, the architectures the values are
    /// verified on.
    case unsupportedArchitecture
    /// A multi-payload enum, whose extra inhabitants are spread over spare bits.
    case multiPayloadEnum(qualifiedTypeName: String)
    /// A type imported from C: the image records how many extra inhabitants it
    /// has, not which.
    case importedType(qualifiedTypeName: String)
    /// An enum without a field descriptor, which may be an `@objc` one. Its size
    /// is not certain either.
    case missingFieldDescriptor(qualifiedTypeName: String)
    /// A struct, the type itself or one it stores, whose storage the image keeps
    /// no record of: a generic one listing no field that may be a `@_rawLayout`
    /// type, or one compiled without reflection metadata. The size of the type is
    /// not certain either.
    case unrecordedStorage(qualifiedTypeName: String)
    /// The type stores a field recorded as `OpaquePointer`, and the answer depends
    /// on whether it is one: the compiler records a C++ foreign reference the same
    /// way, which has more extra inhabitants. `fields` names them, sorted.
    case ambiguousOpaquePointer(fields: [String])
    /// A type of a kind no rule covers.
    case unsupportedTypeKind(nodeKindName: String)
    /// The rules and the layout engine disagree on how many there are.
    case countMismatch(derivedCount: Int, layoutCount: Int)
    /// A record of the image could not be read.
    case unreadableRecord(description: String)
}

extension ExtraInhabitantError {
    /// Whatever a layout path threw, as the reason a caller sees.
    init(_ error: any Error) {
        switch error {
        case let error as ExtraInhabitantError:
            self = error
        case let LayoutResolutionError.unknown(reason):
            self = .layoutUnknown(reason)
        default:
            self = .unreadableRecord(description: String(describing: error))
        }
    }
}
