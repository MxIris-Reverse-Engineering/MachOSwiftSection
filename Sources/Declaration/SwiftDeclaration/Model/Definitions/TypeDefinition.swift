import Demangling
import MachOSwiftSection
import SwiftInspection
import SwiftObjCInterop
@_spi(Internals) import SwiftSymbols

/// A nominal type of an image, as the declaration model holds it.
///
/// `@unchecked Sendable`: apart from its indexing state, a definition is
/// written only while the indexer builds the model and while `index(in:)`
/// runs, and `index(in:)` runs at most once, behind a lock that also
/// publishes what it wrote (`DefinitionIndexing`, evolution proposal
/// `concurrent-definition-printing`). Printing writes nothing to it, so one
/// definition may be printed from several tasks at once. The one write
/// outside that promise, `specialize(...)` appending to a generic
/// definition's `specializedChildren`, holds a lock of its own
/// (`SwiftSpecialization`).
public final class TypeDefinition: Definition, MutableDefinition, @unchecked Sendable {
    /// The type's context descriptor reference (evolution proposal 0002).
    /// This is the only Mach-O parse product the definition retains: the
    /// full `TypeContextWrapper` (trailing objects included) is rebuilt on
    /// demand via `materializedTypeContext(in:)` by the few operations that
    /// need it, instead of living on every definition for its lifetime.
    public let typeContextDescriptorWrapper: TypeContextDescriptorWrapper

    /// Injected at construction time. Ordinary indexing-derived definitions
    /// receive the unbound form computed from `type.typeName(in:)`;
    /// `specialize(with:in:)` derives a bound form via
    /// `boundGenericTypeName(...)` (`Box<A>` → `Box<Int>`) and feeds it to
    /// the designated init, so the property is always immutable post-init.
    public let typeName: TypeName

    /// `true` when this definition was produced via `specialize(with:in:)` —
    /// i.e. it carries a bound-generic `typeName` and either a
    /// runtime-resolved `metadata` or, specialized offline, a
    /// `staticSpecialization`. `false` for the canonical, unspecialized
    /// definitions produced from a MachO image's section data. Always known
    /// at construction time, so callers can branch on the type kind without
    /// inspecting the optional fields.
    public let isSpecialized: Bool

    /// Whether this type's nominal type descriptor is in the image's export
    /// trie, resolved once at construction (see ``ExportStatus``). Available
    /// the moment `SwiftDeclarationIndexer.prepare()` returns — the verdict
    /// needs only the descriptor's offset and the name node, never
    /// `index(in:)`'s products — so a host listing types can annotate every
    /// row before any of them is indexed. A specialized definition inherits
    /// the value of the generic definition it was derived from: same
    /// descriptor, same fact.
    ///
    /// Resolving it queries the image's symbol index, so constructing a
    /// definition through `init(type:in:)` for an image whose index has not
    /// been built yet builds it (`SwiftSymbolIndexStore.storage(in:)` is
    /// get-or-build). Through `SwiftDeclarationIndexer.prepare()` — the
    /// normal path — the index is already up by the time definitions are
    /// constructed, which is why the whole sweep costs well under 1% of
    /// preparation.
    public let exportStatus: ExportStatus

    /// How far the type can be seen, as far as the binary tells (evolution
    /// proposal `access-level-recovery`); available as soon as
    /// ``exportStatus`` is. `nil` when nothing tells, and for a local type or
    /// a declaration nested in a private one.
    public let accessLevel: RecoveredAccessLevel?

    /// The macros the source attached to this type, recognized from what
    /// their expansion left in the binary (evolution proposal
    /// `observable-macro-folding`): `.observable` for a class `@Observable`
    /// expanded. Resolved once at construction, from the type's field
    /// records alone, so it is there the moment
    /// `SwiftDeclarationIndexer.prepare()` returns — a host listing types
    /// can mark every row before any of them is indexed. A specialized
    /// definition carries the value of the generic definition it was
    /// derived from.
    ///
    /// What the expansion of a recognized macro holds comes with
    /// `index(in:)`: see `observableMacroExpansion`.
    public let attachedMacros: Set<SwiftAttachedMacro>

    public package(set) weak var parent: TypeDefinition?

    /// Nested type definitions whose containing context is `self`.
    ///
    /// Semantics depend on `isSpecialized`:
    /// - **Generic / canonical definition** (`isSpecialized == false`):
    ///   populated by `SwiftDeclarationIndexer` from the MachO image's
    ///   nesting topology, holds the unbound nested types.
    /// - **Specialized definition** (`isSpecialized == true`): replaced
    ///   wholesale by `deriveNestedSpecializedTypeChildren` to hold the
    ///   *derived* specialized nested children (siblings produced from the
    ///   generic child's descriptor + the outer binding). Nested children
    ///   that the deriver cannot bind (introduce their own generic
    ///   parameters, throw on inner `specialize`, hit the depth limit, …)
    ///   are silently dropped — the field is best-effort by design.
    ///
    /// Generic and specialized definitions hold **different** `TypeDefinition`
    /// instances here; a derived nested child is never the same object as
    /// the canonical generic child living in the generic parent's
    /// `typeChildren`. The `parent` back-pointer of each entry reflects
    /// this: derived nested children point at their derived (specialized)
    /// parent, never at the generic parent.
    public package(set) var typeChildren: [TypeDefinition] = []

    public package(set) var protocolChildren: [ProtocolDefinition] = []

    public package(set) var extensions: [ExtensionDefinition] = []

    public package(set) var fields: [FieldDefinition] = []

    /// The properties declared with a property wrapper, recovered at index
    /// time from their compiler-synthesized storage (`_x`) and projection
    /// (`$x`) — which stay in `fields` / `variables` as the binary has them.
    /// See `WrappedPropertyDefinition`.
    public package(set) var wrappedProperties: [WrappedPropertyDefinition] = []

    /// What `@Observable` generated in this class, recovered at index time
    /// from the fields and members it left — which stay in `fields`,
    /// `variables` and `functions` as the binary has them. `nil` unless
    /// `attachedMacros` contains `.observable`, and until `index(in:)` has
    /// run. See `ObservableMacroExpansion`.
    public package(set) var observableMacroExpansion: ObservableMacroExpansion? {
        get { observableMacroExpansionStorage?.expansion }
        set { observableMacroExpansionStorage = newValue.map(ObservableMacroExpansionStorage.init(expansion:)) }
    }

    /// Boxed, so every definition carries one reference and only the few
    /// classes the macro expanded allocate the description: the instance
    /// size stays in the descriptor-sized band evolution proposal 0002
    /// guards (`DeclarationModelInstanceSizeTests`).
    private var observableMacroExpansionStorage: ObservableMacroExpansionStorage? = nil

    private final class ObservableMacroExpansionStorage: Sendable {
        let expansion: ObservableMacroExpansion

        init(expansion: ObservableMacroExpansion) {
            self.expansion = expansion
        }
    }

    /// The Objective-C protocols a class adopts, read at index time from its
    /// `class_ro_t` (evolution proposal `swift-declared-objc-protocols`): an
    /// `@objc` protocol has no witness table, so no conformance record names
    /// it. The compiler folds the extensions the class's own module declares
    /// into the class's data, so theirs are here too. Those a Swift protocol
    /// the class conforms to inherits are left out — the compiler lists them
    /// as well, and the Swift conformance already says so.
    public package(set) var objcProtocolNames: [ProtocolName] = []

    public package(set) var variables: [VariableDefinition] {
        get { memberStorage?.variables ?? [] }
        set { self[memberStorage: \.variables] = newValue }
        _modify { yield &self[memberStorage: \.variables] }
    }

    public package(set) var functions: [FunctionDefinition] {
        get { memberStorage?.functions ?? [] }
        set { self[memberStorage: \.functions] = newValue }
        _modify { yield &self[memberStorage: \.functions] }
    }

    public package(set) var subscripts: [SubscriptDefinition] {
        get { memberStorage?.subscripts ?? [] }
        set { self[memberStorage: \.subscripts] = newValue }
        _modify { yield &self[memberStorage: \.subscripts] }
    }

    public package(set) var staticVariables: [VariableDefinition] {
        get { memberStorage?.staticVariables ?? [] }
        set { self[memberStorage: \.staticVariables] = newValue }
        _modify { yield &self[memberStorage: \.staticVariables] }
    }

    public package(set) var staticFunctions: [FunctionDefinition] {
        get { memberStorage?.staticFunctions ?? [] }
        set { self[memberStorage: \.staticFunctions] = newValue }
        _modify { yield &self[memberStorage: \.staticFunctions] }
    }

    public package(set) var staticSubscripts: [SubscriptDefinition] {
        get { memberStorage?.staticSubscripts ?? [] }
        set { self[memberStorage: \.staticSubscripts] = newValue }
        _modify { yield &self[memberStorage: \.staticSubscripts] }
    }

    public package(set) var allocators: [FunctionDefinition] {
        get { memberStorage?.allocators ?? [] }
        set { self[memberStorage: \.allocators] = newValue }
        _modify { yield &self[memberStorage: \.allocators] }
    }

    public package(set) var constructors: [FunctionDefinition] {
        get { memberStorage?.constructors ?? [] }
        set { self[memberStorage: \.constructors] = newValue }
        _modify { yield &self[memberStorage: \.constructors] }
    }

    /// The deallocator symbol (`fD`) that backs the dump's `deinit` line.
    ///
    /// - On classes, this is `__deallocating_deinit`: the ARC tear-down
    ///   thunk that calls the user's `deinit` body and frees the storage.
    /// - On `~Copyable` structs/enums, this is the user's `deinit` body
    ///   itself (value types have no separate destructor slot, so the
    ///   compiler reuses the deallocator slot for the user code; the
    ///   demangler prints it as plain `deinit`).
    /// - Regular (copyable) structs/enums have no deallocator, so this is
    ///   nil and `deinit` is suppressed in the dump.
    public package(set) var deallocatorSymbol: DemangledSymbol? {
        get { memberStorage?.deallocatorSymbol }
        set {
            guard memberStorage != nil || newValue != nil else { return }
            allocatedMemberStorage().deallocatorSymbol = newValue
        }
    }

    /// The destructor symbol (`fd`) on classes — the actual Swift `deinit`
    /// body the user wrote (or a shared empty implementation when there is
    /// none). It is reached at runtime via the deallocator above.
    ///
    /// Only emitted for classes; absent for actors and value types, so
    /// look-ups return nil for those. We do not use this symbol to decide
    /// whether to print the `deinit` keyword — the deallocator is a more
    /// uniform anchor — but its address is exposed alongside the
    /// deallocator address so reverse engineers can jump directly to the
    /// user code.
    public package(set) var destructorSymbol: DemangledSymbol? {
        get { memberStorage?.destructorSymbol }
        set {
            guard memberStorage != nil || newValue != nil else { return }
            allocatedMemberStorage().destructorSymbol = newValue
        }
    }

    /// What `index(in:)` fills for the type's members — the member arrays,
    /// the ordered members, the deallocator and destructor symbols — held
    /// apart from the definition and allocated on the first write of
    /// anything but an empty value (RuntimeViewer's index-memory-slimming
    /// proposal). Most definitions of an image are never indexed, and many
    /// that are have no members of these kinds, so they carry one reference
    /// instead of eleven values. Reading a member of a definition without
    /// storage gives the empty value it was declared with.
    private var memberStorage: MemberStorage?

    private final class MemberStorage {
        var variables: [VariableDefinition] = []
        var functions: [FunctionDefinition] = []
        var subscripts: [SubscriptDefinition] = []
        var staticVariables: [VariableDefinition] = []
        var staticFunctions: [FunctionDefinition] = []
        var staticSubscripts: [SubscriptDefinition] = []
        var allocators: [FunctionDefinition] = []
        var constructors: [FunctionDefinition] = []
        var orderedMembers: [OrderedMember] = []
        var deallocatorSymbol: DemangledSymbol? = nil
        var destructorSymbol: DemangledSymbol? = nil
    }

    private func allocatedMemberStorage() -> MemberStorage {
        if let memberStorage {
            return memberStorage
        }
        let allocatedMemberStorage = MemberStorage()
        memberStorage = allocatedMemberStorage
        return allocatedMemberStorage
    }

    /// One member array of the storage, read as empty while there is no
    /// storage. Writing an empty array leaves a definition without storage
    /// as it is; a modification in place goes to the storage's own array,
    /// so appending to a member never copies it.
    private subscript<Element>(memberStorage keyPath: ReferenceWritableKeyPath<MemberStorage, [Element]>) -> [Element] {
        get {
            memberStorage?[keyPath: keyPath] ?? []
        }
        set {
            guard memberStorage != nil || !newValue.isEmpty else { return }
            allocatedMemberStorage()[keyPath: keyPath] = newValue
        }
        _modify {
            if let memberStorage {
                yield &memberStorage[keyPath: keyPath]
            } else {
                var members: [Element] = []
                defer {
                    if !members.isEmpty {
                        allocatedMemberStorage()[keyPath: keyPath] = members
                    }
                }
                yield &members
            }
        }
    }

    /// Whether anything has been written to the member storage yet.
    package var hasAllocatedMemberStorageForTesting: Bool {
        memberStorage != nil
    }

    public var hasDeallocator: Bool { deallocatorSymbol != nil }

    public package(set) var orderedMembers: [OrderedMember] {
        get { memberStorage?.orderedMembers ?? [] }
        set { self[memberStorage: \.orderedMembers] = newValue }
        _modify { yield &self[memberStorage: \.orderedMembers] }
    }

    public package(set) var conformingProtocolNames: Set<String> = []

    /// The Objective-C runtime name the class's source chose —
    /// `@objc(NSColorModel)` or `@_objcRuntimeName(Name)` — read off the class
    /// metadata by `index(in:)` (evolution proposal `objc-custom-class-name`).
    /// `nil` for every type that is not a class, and for a class the runtime
    /// knows by its `_TtC…` mangling.
    public package(set) var customObjCClassName: CustomObjCClassName? = nil

    /// Whether `index(in:)` has completed a pass over this definition. Safe
    /// to read from any thread.
    public var isIndexed: Bool {
        DefinitionIndexing.isIndexed(self)
    }

    /// The flag behind `isIndexed`; `DefinitionIndexing` alone reads and
    /// writes it, under its lock.
    var hasCompletedIndexing = false

    /// Specialized metadata bound to this definition.
    ///
    /// `nil` for the canonical, unspecialized definition produced from a
    /// MachO image's section data. Non-nil only when the definition was
    /// produced via `specialize(with:in:)` — in that case the dumper
    /// receives this metadata directly and uses it for field offsets,
    /// type/enum layout, and value witness queries instead of trying to
    /// call the descriptor's metadata accessor.
    public package(set) var metadata: MetadataWrapper? = nil

    /// The arguments an offline specialization bound this definition's
    /// generic parameters to, by depth (evolution proposal
    /// `offline-generic-specialization`).
    ///
    /// The offline counterpart of `metadata`: a specialization made from a
    /// file has no runtime metadata, so it carries the arguments the
    /// metadata would have been instantiated from, and the printer renders
    /// the bound header, the substituted field types and the layout comments
    /// from them. `nil` for the canonical definition and for a runtime
    /// specialization; at most one of the two is ever set.
    public package(set) var staticSpecialization: GenericArgumentBinding? = nil

    public var hasMembers: Bool {
        !fields.isEmpty || !variables.isEmpty || !functions.isEmpty ||
            !subscripts.isEmpty || !staticVariables.isEmpty || !staticFunctions.isEmpty || !staticSubscripts.isEmpty || !allocators.isEmpty || !constructors.isEmpty || hasDeallocator
    }

    /// Designated initializer. `package`-scoped so the canonical "derive
    /// typeName from `type.typeName(in:)`" path used by indexing cannot be
    /// bypassed from outside the package; the `specialize(with:in:)` family
    /// (the `SwiftSpecialization` extension) is the only in-package caller
    /// that injects a different `typeName`/`isSpecialized` pair.
    ///
    /// The initializer still receives the full wrapper — every construction
    /// path holds one anyway (indexing needs it for `typeName(in:)`) — but
    /// only its descriptor reference is retained, so the caller's parsed
    /// wrapper is released as soon as construction returns.
    package init(type: TypeContextWrapper, typeName: TypeName, isSpecialized: Bool, exportStatus: ExportStatus, accessLevel: RecoveredAccessLevel?, attachedMacros: Set<SwiftAttachedMacro>) {
        self.typeContextDescriptorWrapper = type.typeContextDescriptorWrapper
        self.typeName = typeName
        self.isSpecialized = isSpecialized
        self.exportStatus = exportStatus
        self.accessLevel = accessLevel
        self.attachedMacros = attachedMacros
    }

    /// Test/tooling surface: constructs a definition around a RAW descriptor
    /// reference, no parsed wrapper required — error-contract tests use it to
    /// build a definition whose indexing/materialization deterministically
    /// fails (a real descriptor layout re-wrapped at an out-of-bounds
    /// offset).
    /// `exportStatus` defaults to the no-verdict case because a definition
    /// built this way has no trustworthy descriptor to rule on, and
    /// `attachedMacros` to none for the same reason.
    package init(
        typeContextDescriptorWrapper: TypeContextDescriptorWrapper,
        typeName: TypeName,
        isSpecialized: Bool,
        exportStatus: ExportStatus = .descriptorSymbolNameUnresolvable,
        accessLevel: RecoveredAccessLevel? = nil,
        attachedMacros: Set<SwiftAttachedMacro> = []
    ) {
        self.typeContextDescriptorWrapper = typeContextDescriptorWrapper
        self.typeName = typeName
        self.isSpecialized = isSpecialized
        self.exportStatus = exportStatus
        self.accessLevel = accessLevel
        self.attachedMacros = attachedMacros
    }

    public convenience init(type: TypeContextWrapper, in machO: some MachOSwiftSectionRepresentableWithCache) async throws {
        let typeName = try type.typeName(in: machO.context)
        let descriptor = type.typeContextDescriptorWrapper.typeContextDescriptor
        let verdict = DescriptorExportVerdict.resolve(descriptor: descriptor, nameNode: typeName.node, descriptorKind: .nominalTypeDescriptor, in: machO)
        self.init(
            type: type,
            typeName: typeName,
            isSpecialized: false,
            exportStatus: ExportStatus(verdict),
            accessLevel: AccessLevelRecovery(in: machO)?.accessLevel(of: descriptor, named: typeName.node, verdict: verdict, in: machO)?.level,
            attachedMacros: SwiftAttachedMacro.macros(attachedTo: type.typeContextDescriptorWrapper, in: machO.context)
        )
    }
    /// Rebuilds the full `TypeContextWrapper` — trailing objects included —
    /// from the retained descriptor, exactly the parse the model-build sweep
    /// performed once already.
    ///
    /// Materialization discipline (evolution proposal 0002): call at most
    /// once per operation (index it / print it / specialize it) and thread
    /// the result through as a local variable. The result is deliberately
    /// not cached — retaining it on the definition would re-accumulate, in
    /// browse order, the memory the descriptor slimming reclaimed.
    public func materializedTypeContext(in context: some ReadingContext) throws -> TypeContextWrapper {
        try TypeContextWrapper.forTypeContextDescriptorWrapper(typeContextDescriptorWrapper, in: context)
    }

    /// What a type-level attribute prints in parentheses, or `nil` when it
    /// takes no argument: the runtime name of `@objc(NSColorModel)` and
    /// `@_objcRuntimeName(Name)` (evolution proposal `objc-custom-class-name`).
    /// Shared by the printer's two header paths, the full declaration and the
    /// diff / evolution header.
    package func attributeArgument(for attribute: SwiftAttribute) -> String? {
        switch attribute {
        case .objcType, .objcRuntimeName:
            return customObjCClassName?.name
        default:
            return nil
        }
    }
}
