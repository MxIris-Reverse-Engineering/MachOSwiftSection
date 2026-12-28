import Semantic

/// The printing options whose effect a marked interface records instead of
/// applying — the option names its `VisibilityRegion`s are conditioned on.
///
/// See `SwiftDeclarationPrintConfiguration.marksOptionalContent`. Projecting
/// a marked interface with a configuration's
/// `isVisibilityOptionEnabled(_:resolvesOpaqueTypes:)` gives what printing
/// with that configuration gives.
public enum SwiftVisibilityOption: String, CaseIterable, Sendable {
    case printStrippedSymbolicItem = "swift.printStrippedSymbolicItem"
    case printFieldOffset = "swift.printFieldOffset"
    case printExpandedFieldOffsets = "swift.printExpandedFieldOffsets"
    case printMemberAddress = "swift.printMemberAddress"
    case printVTableOffset = "swift.printVTableOffset"
    case printPWTOffset = "swift.printPWTOffset"
    case printTypeLayout = "swift.printTypeLayout"
    case printEnumLayout = "swift.printEnumLayout"
    case infersObjCOverridesFromSelectorNames = "swift.infersObjCOverridesFromSelectorNames"

    /// What the exported-only filter leaves out: a declaration it rules out
    /// is visible only while the option is OFF (evolution proposal
    /// `exported-only-marking-mode`).
    case printExportedDeclarationsOnly = "swift.printExportedDeclarationsOnly"

    /// What an opaque type resolver registered with the printer supplies:
    /// the constraint after `some`. Off, the interface reads as printed
    /// without such a resolver.
    case opaqueTypeResolution = "swift.opaqueTypeResolution"

    /// What an attached macro the type was declared with generated, as the
    /// binary has it (evolution proposal `observable-macro-folding`). The
    /// folded form — the macro attribute and the declarations the source
    /// wrote — is visible only while the option is OFF; the expansion only
    /// while it is ON.
    case expandsMacros = "swift.expandsMacros"

    /// The access levels recovered from the binary: the keyword in front of a
    /// declaration, and the comment above one that says what no keyword can
    /// (evolution proposal `access-level-recovery`).
    case printAccessLevel = "swift.printAccessLevel"
}
