/// Why a particular field's (or nested type's) layout could not be computed
/// statically. Surfaced per-field via `FieldResolution.unknown` so that a
/// single unresolvable field degrades only itself and the fields after it,
/// never the whole aggregate.
public enum LayoutUnknownReason: Sendable, Hashable {
    /// A field type is resilient and its defining module is not available in
    /// the current single-image scope (resolved by the dependency closure in a
    /// later phase).
    case resilientFieldUnresolved
    /// A field type lives in a dependency image that could not be located.
    case missingDependencyImage(installName: String)
    /// A class has an Objective-C ancestor whose `class_ro_t` could not be
    /// located in the current image scope (e.g. the single-image engine, or a
    /// closure that does not reach the framework defining it), so its instance
    /// size — the start offset for this class's own fields — is unknown.
    case objCAncestorUnresolved(className: String)
    /// The demangled type node has a kind the engine does not yet handle
    /// (existential, function, reference storage, …). Carries the kind's name.
    case unsupportedTypeKind(nodeKindName: String)
    /// The demangled type resolved to a fully-qualified name that has no
    /// descriptor in the current image scope.
    case typeDescriptorNotFound(qualifiedTypeName: String)
    /// Two type descriptors of one image demangle to this name, and nothing
    /// tells which one a field means: same-named private types of two files
    /// whose discriminators the image no longer carries.
    case ambiguousTypeName(qualifiedTypeName: String)
    /// A generic parameter was encountered with no substitution available
    /// (generic substitution is a later phase).
    case genericParameterUnsubstituted
    /// A layout dependency cycle was detected while recursing.
    case cyclicLayout
    /// The field's mangled type name could not be demangled.
    case demangleFailure
    /// An earlier field in the same aggregate could not be resolved, so the
    /// running offset accumulator is no longer trustworthy for this field.
    case precedingFieldUnresolved
    /// The type is C-imported (foreign) and its Swift field records do not
    /// reproduce the compiler-embedded `__swift5_builtin` whole-type layout —
    /// C-only details (bitfields, padding) are invisible to reflection — so no
    /// per-field offset is derivable; only the builtin whole-type layout is
    /// authoritative.
    case foreignTypeFieldOffsetsUnavailable
    /// The type's fields or cases were not recorded, so neither its size nor
    /// what it stores is known: its image was built without reflection
    /// metadata, and no image in scope records the layout of the whole type.
    case fieldRecordsUnavailable(qualifiedTypeName: String)
    /// An offset or the size does not fit an `Int`, or a value takes more
    /// than an address space holds (`BasicLayout.maximumValueSize`): only a
    /// malformed binary names such a type.
    case sizeOverflow
}

extension LayoutResolutionError {
    /// The overflow as the per-field reason every layout path reports.
    init(_ overflow: LayoutSizeOverflow) {
        self = .unknown(.sizeOverflow)
    }
}

extension BasicLayout {
    /// ``compute(startOffset:startAlignmentMask:fieldLayouts:)``, an
    /// overflow reported as the unknown layout the resolver's callers
    /// degrade a field to.
    static func computeOrUnknown(
        startOffset: Int,
        startAlignmentMask: Int,
        fieldLayouts: [StaticTypeLayout]
    ) throws(LayoutResolutionError) -> AggregateLayout {
        do {
            return try compute(startOffset: startOffset, startAlignmentMask: startAlignmentMask, fieldLayouts: fieldLayouts)
        } catch {
            throw LayoutResolutionError(error)
        }
    }
}

/// Internal error thrown while resolving a layout; caught at the aggregate
/// boundary and converted into a per-field `FieldResolution.unknown`.
enum LayoutResolutionError: Error {
    case unknown(LayoutUnknownReason)
}
