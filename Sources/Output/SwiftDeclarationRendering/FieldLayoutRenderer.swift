import Foundation
import Semantic
import Demangling
import MachOKit
import MachOSwiftSection
import SwiftLayout
import SwiftSectionUtilities
@_spi(Internals) import SwiftInspection

/// Maximum recursion depth that the nested expanded-field-offset walk will
/// descend before bailing out. Moved from `SwiftDump.TypedDumper` (whose copy
/// is deleted); kept in `SwiftDeclarationRendering` so both the
/// raw-descriptor dump path and the model-driven interface path share one
/// implementation (single source of truth).
///
/// Real Swift type nesting rarely exceeds 3-4 layers in practice, so 16 is a
/// deliberately generous bound that catches runaway recursion (pathological
/// self-referencing types, mutually-recursive containers) without ever
/// clipping legitimate nesting. Hitting it is a diagnostic event, not a
/// normal outcome: the `@Loggable`-generated `logger` on
/// `RuntimeFieldLayoutBackend` (subsystem `com.machoswiftsection.swift-dump`,
/// category `TypedDumper.nestedFieldOffsetExpansion` — the pre-split strings,
/// kept so existing log filters still match) carries the `#log` warning
/// emitted when the guard trips.
///
/// `package`-visible so the regression test that pins this invariant can
/// read it without `@testable`.
package let nestedFieldOffsetExpansionDepthLimit = 16

/// The reader-independent state a `FieldLayoutRenderer` carries, passed to the
/// reader-specialized rendering witnesses (see `FieldLayoutRenderable`).
///
/// It exists so those static witnesses can take the renderer's state *without*
/// naming `FieldLayoutRenderer<Self>` — a `Self` nested in a generic type is not
/// allowed in a protocol requirement satisfied by a non-final class (and
/// `MachOFile` / `MachOImage` are non-final). The reader itself is passed
/// separately as `machO: Self` (a plain parameter position, which *is* allowed).
public struct FieldLayoutRenderState {
    public let type: TypeContextWrapper
    public let metadata: MetadataWrapper?
    public let configuration: DeclarationRenderConfiguration
    public let isGeneric: Bool
    public let staticAggregateFieldLayout: AggregateFieldLayout?
    /// The arguments of an offline specialization (evolution proposal
    /// `offline-generic-specialization`): the static path computes the
    /// comments for this instantiation instead of the unbound type.
    public let genericArgumentBinding: GenericArgumentBinding?

    /// The dumped type as an `Enum`, or `nil` for struct/class.
    public var enumValue: Enum? {
        if case .enum(let enumType) = type { return enumType }
        return nil
    }
}

/// Knows how to render a nominal type's metadata-derived field comments —
/// `// Field offset:`, `// Type Layout:`, the expanded nested-offset tree, and
/// the enum `Enum Layout` / spare-bit comments.
///
/// The conforming **type** selects the rendering strategy at compile time (no
/// runtime `as?`): `MachOImage` renders from in-process runtime metadata, while
/// `MachOFile` renders statically through the `SwiftLayout` engine. The generic
/// `FieldLayoutRenderer<MachO>` is a thin facade that forwards each entry point
/// to the matching `MachO.render…` witness; the actual logic lives in the
/// internal `RuntimeFieldLayoutBackend` / `StaticFieldLayoutBackend`.
///
/// Only `MachOFile` and `MachOImage` conform (in `SwiftDeclarationRendering`).
/// These witnesses are an implementation detail surfaced only so the type system
/// can pick the backend — callers use `FieldLayoutRenderer`, never them.
///
/// This protocol carries the rendering witnesses and nothing else. Rendering
/// field comments and being a Swift-section-bearing Mach-O reader are two
/// independent capabilities that the same concrete types happen to hold, so this
/// deliberately does **not** refine `MachOSwiftSectionRepresentableWithCache`;
/// a caller needing both asks for both through `MachOFieldLayoutRenderable`.
public protocol FieldLayoutRenderable {
    /// Builds the static (offline) field-layout provider for this reader, or
    /// `nil` for the in-process (`MachOImage`) path. Lets a session root pick a
    /// provider by reader type at compile time, without a runtime cast.
    static func makeStaticFieldLayoutProvider(machO: Self, resolution: StaticLayoutDependencyResolution) -> (any StaticFieldLayoutProvider)?

    /// Precompute (once per type, at renderer init) the static aggregate layout
    /// the offline path reads field offsets / type layouts from — of the
    /// instantiation `genericArgumentBinding` makes, when one is given. `nil`
    /// for the runtime path or when no static provider was injected.
    static func precomputedStaticAggregateFieldLayout(for type: TypeContextWrapper, genericArgumentBinding: GenericArgumentBinding?, machO: Self, configuration: DeclarationRenderConfiguration) -> AggregateFieldLayout?

    static func renderFieldOffsets(_ state: FieldLayoutRenderState, machO: Self) -> [Int]?

    static func renderStoredFieldComments(_ state: FieldLayoutRenderState, machO: Self, forFieldAtIndex index: Int, mangledTypeName: MangledName, fieldOffsets: [Int]?) async throws -> SemanticString

    static func renderEnumLayout(_ state: FieldLayoutRenderState, machO: Self) async -> EnumLayoutCalculator.LayoutResult?

    static func renderEnumPrefixComments(_ state: FieldLayoutRenderState, machO: Self, enumLayout: EnumLayoutCalculator.LayoutResult?) async -> SemanticString

    static func renderEnumCaseComments(_ state: FieldLayoutRenderState, machO: Self, forCaseAtIndex index: Int, mangledTypeName: MangledName, enumLayout: EnumLayoutCalculator.LayoutResult?) async throws -> SemanticString
}

/// The pair of capabilities every generic entry point above the ABI layer
/// actually needs: a reader that can read the `__swift5_*` sections
/// (`MachOSwiftSectionRepresentableWithCache`) **and** knows how to render its
/// field-layout comments (`FieldLayoutRenderable`).
///
/// Spelling the requirement as a composition — rather than as a refinement of
/// one protocol by the other — keeps the two capabilities independent while
/// letting a constraint stay one word long.
public typealias MachOFieldLayoutRenderable = MachOSwiftSectionRepresentableWithCache & FieldLayoutRenderable

/// Shared renderer for the *metadata-derived* field comments of a nominal type.
/// Lifted out of `SwiftDump`'s `StructDumper` / `ClassDumper` / `EnumDumper` so
/// the model-driven `SwiftDeclarationPrinter` can emit the same comments without
/// depending on `SwiftDump` — both now route through this type.
///
/// This generic value is a thin facade: each entry point forwards to the
/// reader-specialized backend selected at compile time by the `MachO`
/// conformance to `FieldLayoutRenderable`.
package struct FieldLayoutRenderer<MachO: MachOFieldLayoutRenderable> {
    package let type: TypeContextWrapper
    package let metadata: MetadataWrapper?
    package let machO: MachO
    package let configuration: DeclarationRenderConfiguration

    /// Whether the *dumped* type is generic. Drives the substitution policy in
    /// the runtime path's `resolveFieldMetatype` — generic types substitute
    /// against `metadata`, non-generic types resolve the bare mangled name.
    package let isGeneric: Bool

    /// Precomputed once per type for the static (`MachOFile`) path: the field
    /// offsets plus each field type's own layout from `SwiftLayout`. `nil` for
    /// the runtime (`MachOImage`) path, for enums (no field-offset vector), or
    /// when no static provider was injected.
    package let staticAggregateFieldLayout: AggregateFieldLayout?

    /// An offline specialization's arguments; see
    /// `FieldLayoutRenderState.genericArgumentBinding`.
    package let genericArgumentBinding: GenericArgumentBinding?

    /// - Parameters:
    ///   - providedMetadata: a caller-supplied (typically specialized) metadata
    ///     to read field offsets / drive substitution from.
    ///   - autoResolveAccessorMetadata: when `true` and no metadata is supplied,
    ///     a *non-generic* type's runtime metadata is resolved through its
    ///     accessor function (only succeeds in-process / for MachOImage) — this
    ///     mirrors `TypeContextWrapper.dumper(using:metadata:in:)` and is what
    ///     the model-driven printer wants. When `false` (the raw-descriptor dump
    ///     path), a `nil` metadata stays `nil` so the bare dumper keeps its "no
    ///     metadata context ⇒ no offsets" contract.
    ///   - genericArgumentBinding: an offline specialization's arguments, which
    ///     the static path computes the comments for.
    package init(type: TypeContextWrapper, metadata providedMetadata: MetadataWrapper?, genericArgumentBinding: GenericArgumentBinding? = nil, machO: MachO, configuration: DeclarationRenderConfiguration, autoResolveAccessorMetadata: Bool = true) {
        self.type = type
        self.machO = machO
        self.configuration = configuration
        self.genericArgumentBinding = genericArgumentBinding

        let isGeneric: Bool
        switch type {
        case .struct(let structType):
            isGeneric = structType.descriptor.isGeneric
        case .enum(let enumType):
            isGeneric = enumType.descriptor.isGeneric
        case .class(let classType):
            isGeneric = classType.descriptor.isGeneric
        }
        self.isGeneric = isGeneric

        if let providedMetadata {
            self.metadata = providedMetadata
        } else if isGeneric || !autoResolveAccessorMetadata {
            self.metadata = nil
        } else {
            self.metadata = try? FieldLayoutRenderer.resolveAccessorMetadata(for: type, in: machO)
        }

        self.staticAggregateFieldLayout = MachO.precomputedStaticAggregateFieldLayout(for: type, genericArgumentBinding: genericArgumentBinding, machO: machO, configuration: configuration)
    }

    private static func resolveAccessorMetadata(for type: TypeContextWrapper, in machO: MachO) throws -> MetadataWrapper? {
        switch type {
        case .struct(let structType):
            return try structType.descriptor.metadataAccessorFunction(in: machO.context)?(request: .init()).value.resolve(in: machO.context)
        case .enum(let enumType):
            return try enumType.descriptor.metadataAccessorFunction(in: machO.context)?(request: .init()).value.resolve(in: machO.context)
        case .class(let classType):
            return try classType.descriptor.metadataAccessorFunction(in: machO.context)?(request: .init()).value.resolve(in: machO.context)
        }
    }

    /// The dumped type as an `Enum`, or `nil` for struct/class.
    package var enumValue: Enum? {
        if case .enum(let enumType) = type { return enumType }
        return nil
    }

    /// The reader-independent state handed to the rendering witnesses.
    private var renderState: FieldLayoutRenderState {
        FieldLayoutRenderState(type: type, metadata: metadata, configuration: configuration, isGeneric: isGeneric, staticAggregateFieldLayout: staticAggregateFieldLayout, genericArgumentBinding: genericArgumentBinding)
    }

    // MARK: - Compile-time-dispatched entry points (forward to the reader's backend)

    package var fieldOffsets: [Int]? {
        MachO.renderFieldOffsets(renderState, machO: machO)
    }

    package func storedFieldComments(forFieldAtIndex index: Int, mangledTypeName: MangledName, fieldOffsets: [Int]?) async throws -> SemanticString {
        try await MachO.renderStoredFieldComments(renderState, machO: machO, forFieldAtIndex: index, mangledTypeName: mangledTypeName, fieldOffsets: fieldOffsets)
    }

    package var enumLayout: EnumLayoutCalculator.LayoutResult? {
        get async { await MachO.renderEnumLayout(renderState, machO: machO) }
    }

    package func enumPrefixComments(enumLayout: EnumLayoutCalculator.LayoutResult?) async -> SemanticString {
        await MachO.renderEnumPrefixComments(renderState, machO: machO, enumLayout: enumLayout)
    }

    package func enumCaseComments(forCaseAtIndex index: Int, mangledTypeName: MangledName, enumLayout: EnumLayoutCalculator.LayoutResult?) async throws -> SemanticString {
        try await MachO.renderEnumCaseComments(renderState, machO: machO, forCaseAtIndex: index, mangledTypeName: mangledTypeName, enumLayout: enumLayout)
    }
}
