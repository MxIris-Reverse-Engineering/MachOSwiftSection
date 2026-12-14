import CrossReferenceAnalysis

/// A run of a function's instructions whose exceptions land at one landing
/// pad: one call-site record of the function's language-specific data area
/// (LSDA) that names a landing pad.
public struct ExceptionRange: Sendable, Hashable {
    /// The unslid addresses of the instructions the run covers.
    public let addresses: Range<UInt64>
    /// The unslid address an exception thrown within the run lands at.
    public let landingPad: UInt64
    /// What the landing pad does with the exception, in the order the
    /// personality routine tries them; never empty.
    public let handlers: [ExceptionHandler]

    public init(addresses: Range<UInt64>, landingPad: UInt64, handlers: [ExceptionHandler]) {
        self.addresses = addresses
        self.landingPad = landingPad
        self.handlers = handlers
    }
}

/// One thing a landing pad does with an exception.
///
/// A closed set: the LSDA format knows these four and no other.
public enum ExceptionHandler: Sendable, Hashable {
    /// Runs cleanup code — a destructor, an unlock — then resumes unwinding.
    case cleanup
    /// Catches every exception: a null type-table entry.
    case catchAll
    /// Catches the exceptions of one type.
    case catching(ExceptionType)
    /// Lets through only the types an exception specification lists.
    case exceptionSpecification
}

/// The type a handler catches, as the type table names it.
public struct ExceptionType: Sendable, Hashable {
    /// The unslid address the type-table entry gives: the type's runtime
    /// information — a C++ `std::type_info`, an Objective-C
    /// `_OBJC_EHTYPE_$_…` record — or, for an indirect entry, the pointer
    /// slot holding its address.
    public let address: UInt64
    /// What lies at ``address``, as the analyzer's symbolication tells it.
    public let symbolication: AddressSymbolication

    public init(address: UInt64, symbolication: AddressSymbolication) {
        self.address = address
        self.symbolication = symbolication
    }
}
