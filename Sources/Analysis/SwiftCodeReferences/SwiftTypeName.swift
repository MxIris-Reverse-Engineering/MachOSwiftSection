import MachOCodeReferences

/// A mangled name that names Swift types. Which types it names takes
/// demangling to tell, so a scan records where the name is and leaves that
/// to whoever asks (`CrossReferenceAnalyzer.swiftTypeKeys(in:)`).
public enum SwiftTypeName: Hashable, Sendable {
    /// The name a call to `__swift_instantiateConcreteTypeFromMangledName`
    /// (or the runtime's `swift_getTypeByMangledNameInContext`) instantiates:
    /// where its bytes start and how many there are. It may hold symbolic
    /// references to context descriptors.
    case mangledName(location: CodeLocation, length: Int)
    /// The symbol of a metadata accessor no type context descriptor stands
    /// for — a generic instance (`$sSNy10Foundation4DateVGMa`) or an
    /// existential — without the leading underscore.
    case accessorSymbol(String)
}
