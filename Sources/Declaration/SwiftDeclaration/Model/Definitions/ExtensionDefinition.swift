import Foundation
import MachOSwiftSection
import MemberwiseInit
import OrderedCollections
import Demangling
import Semantic
import SwiftStdlibToolbox
@_spi(Internals) import SwiftSymbols
@_spi(Internals) import SwiftInspection
import SwiftObjCInterop

/// An extension block of an image — a conformance, a member extension or a
/// typealias-only block — as the declaration model holds it.
///
/// `@unchecked Sendable` for the reason `TypeDefinition` gives: written only
/// while the model is built and while `index(in:)` runs once behind
/// `DefinitionIndexing`'s lock; printing writes nothing to it.
public final class ExtensionDefinition: Definition, MutableDefinition, @unchecked Sendable {
    public let extensionName: ExtensionName

    public let genericSignature: NodeReference?

    /// The conformance's descriptor reference (evolution proposal 0002), or
    /// `nil` for member / typealias-only extensions. The full
    /// `ProtocolConformance` — resilient witnesses and the rest of its
    /// trailing objects — is rebuilt on demand via
    /// `materializedProtocolConformance(in:)` instead of living on every
    /// conformance extension for its lifetime.
    ///
    /// One documented exception: `missingSymbolWitnesses` below copies the
    /// witnesses this extension could not resolve to a symbol, so an extension
    /// that has any does retain that subset for its lifetime.
    public let protocolConformanceDescriptor: ProtocolConformanceDescriptor?

    /// The conformed protocol, resolved to a Mach-O-free name at index time.
    /// Non-nil only for conformance extensions; the target's typealias-only
    /// blocks and member extensions carry `nil`. This is what lets the
    /// Mach-O-free diff layer attribute changes to a specific conformance.
    public let conformingProtocolName: ProtocolName?

    public package(set) var associatedTypes: [AssociatedType]

    /// The associated-type witnesses of `associatedTypes`, resolved into pure
    /// value data at index time (their `AssociatedTypeRecord` accessors are
    /// Mach-O-bound, so the snapshot layer cannot resolve them later).
    public package(set) var resolvedAssociatedTypeWitnesses: [ResolvedAssociatedTypeWitness]

    public package(set) var types: [TypeDefinition] = []

    public package(set) var protocols: [ProtocolDefinition] = []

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

    public package(set) var isRetroactive: Bool = false

    /// The macro attached to the extended type whose expansion this
    /// extension is, or `nil` (evolution proposal
    /// `observable-macro-folding`): `@Observable` writes
    /// `extension Model: Observation.Observable {}`, so the conformance
    /// extension of an `.observable` class to that protocol carries
    /// `.observable`. Set by the indexer when it builds the conformance
    /// extensions, which it does after every type definition — and so every
    /// `TypeDefinition.attachedMacros` — exists.
    ///
    /// The folded interface prints the macro attribute in its place; a host
    /// showing extensions as objects of their own hides one that carries a
    /// macro while the interface folds macro expansions.
    public package(set) var generatingMacro: SwiftAttachedMacro? {
        get { memberStorage?.generatingMacro }
        set {
            guard memberStorage != nil || newValue != nil else { return }
            allocatedMemberStorage().generatingMacro = newValue
        }
    }

    /// Set by the indexer's container-unification pass (evolution proposal
    /// 0007) when this symbol-scan protocol-extension block was attached to
    /// its `ProtocolDefinition.defaultImplementationExtensions` — the
    /// top-level interface then renders it trailing the protocol declaration
    /// and skips it in the extensions block, so the same block no longer
    /// prints twice. The definition deliberately STAYS in the indexer's
    /// bucket: the ABI-diff layer snapshots containers from the buckets, and
    /// removing it there would silently drop the container from snapshots.
    public package(set) var isAttachedToProtocolDefinition: Bool = false

    /// Resilient witnesses `index(in:)` could not resolve to an implementation
    /// symbol.
    ///
    /// The one `[ResilientWitness]` that survives proposal 0002's descriptor
    /// slimming (see `protocolConformanceDescriptor`) — retained deliberately as
    /// an SPI-consumer surface for inspecting stripped conformances, with no
    /// in-package consumer today. Note `index(in:)` appends without resetting,
    /// so a re-entry after a mid-loop throw would record an entry twice; that is
    /// inert only because nothing reads the array. Anything that starts reading
    /// it must clear it at the top of `index(in:)` first.
    public package(set) var missingSymbolWitnesses: [ResilientWitness] {
        get { memberStorage?.missingSymbolWitnesses ?? [] }
        set { self[memberStorage: \.missingSymbolWitnesses] = newValue }
        _modify { yield &self[memberStorage: \.missingSymbolWitnesses] }
    }

    public package(set) var orderedMembers: [OrderedMember] {
        get { memberStorage?.orderedMembers ?? [] }
        set { self[memberStorage: \.orderedMembers] = newValue }
        _modify { yield &self[memberStorage: \.orderedMembers] }
    }

    /// Non-nil when this extension of a `__C` class IS the class's
    /// `@objc @implementation` (evolution proposal
    /// `objc-implementation-class-recognition`): the image defines the class
    /// as a pure ObjC class object and the Swift side proves (or, with every
    /// symbol stripped, infers) that Swift implements it. Carries the ObjC
    /// side's facts — ivars with their Swift field-offset join, method and
    /// property lists, the evidence tier — for the printer, which renders the
    /// `@objc @implementation` header and the stored properties from them.
    /// Deliberately NOT part of the ABI-diff container key: a class moving
    /// from a clang implementation to Swift is not a Swift ABI change.
    public package(set) var objcImplementation: ObjCImplementationClassFacts? {
        get { memberStorage?.objcImplementation }
        set {
            guard memberStorage != nil || newValue != nil else { return }
            allocatedMemberStorage().objcImplementation = newValue
        }
    }

    /// What `index(in:)` fills — the member arrays, the unresolved
    /// witnesses, the ordered members — and the two facts only a few
    /// extensions carry, `generatingMacro` and `objcImplementation`, held
    /// apart from the definition and allocated on the first write of
    /// anything but an empty value (RuntimeViewer's index-memory-slimming
    /// proposal). Nearly every extension of an image keeps all of them empty
    /// for its lifetime — a conformance with no members of its own — so it
    /// carries one reference instead of a dozen. Reading a member of an
    /// extension without storage gives the empty value it was declared with.
    private var memberStorage: MemberStorage?

    private final class MemberStorage {
        var allocators: [FunctionDefinition] = []
        var constructors: [FunctionDefinition] = []
        var variables: [VariableDefinition] = []
        var functions: [FunctionDefinition] = []
        var subscripts: [SubscriptDefinition] = []
        var staticVariables: [VariableDefinition] = []
        var staticFunctions: [FunctionDefinition] = []
        var staticSubscripts: [SubscriptDefinition] = []
        var missingSymbolWitnesses: [ResilientWitness] = []
        var orderedMembers: [OrderedMember] = []
        var generatingMacro: SwiftAttachedMacro? = nil
        var objcImplementation: ObjCImplementationClassFacts? = nil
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
    /// storage. Writing an empty array leaves an extension without storage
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

    /// Whether `index(in:)` has completed a pass over this definition. Safe
    /// to read from any thread.
    public var isIndexed: Bool {
        DefinitionIndexing.isIndexed(self)
    }

    /// The flag behind `isIndexed`; `DefinitionIndexing` alone reads and
    /// writes it, under its lock.
    var hasCompletedIndexing = false

    public var hasMembers: Bool {
        !variables.isEmpty || !functions.isEmpty || !staticVariables.isEmpty || !staticFunctions.isEmpty || !allocators.isEmpty || !constructors.isEmpty || !staticSubscripts.isEmpty || !subscripts.isEmpty
    }

    /// The initializer still receives the full `ProtocolConformance` — the
    /// indexer materializes the whole conformance section anyway to derive
    /// attribution — but only its descriptor reference is retained, so the
    /// parsed wrapper is released once the indexer's grouping pass ends. Its
    /// `[ResilientWitness]` goes with it, except for the unresolvable subset
    /// `index(in:)` copies onto `missingSymbolWitnesses`.
    public init(extensionName: ExtensionName, genericSignature: NodeReference?, protocolConformance: ProtocolConformance?, conformingProtocolName: ProtocolName? = nil, associatedTypes: [AssociatedType] = [], resolvedAssociatedTypeWitnesses: [ResolvedAssociatedTypeWitness] = []) {
        self.extensionName = extensionName
        self.genericSignature = genericSignature
        self.protocolConformanceDescriptor = protocolConformance?.descriptor
        self.conformingProtocolName = conformingProtocolName
        self.associatedTypes = associatedTypes
        self.resolvedAssociatedTypeWitnesses = resolvedAssociatedTypeWitnesses
    }

    /// The reader argument was never read.
    @available(*, deprecated, message: "Drop the reader argument: nothing is read.")
    public convenience init(extensionName: ExtensionName, genericSignature: NodeReference?, protocolConformance: ProtocolConformance?, conformingProtocolName: ProtocolName? = nil, associatedTypes: [AssociatedType] = [], resolvedAssociatedTypeWitnesses: [ResolvedAssociatedTypeWitness] = [], in machO: some MachOSwiftSectionRepresentableWithCache) throws {
        self.init(extensionName: extensionName, genericSignature: genericSignature, protocolConformance: protocolConformance, conformingProtocolName: conformingProtocolName, associatedTypes: associatedTypes, resolvedAssociatedTypeWitnesses: resolvedAssociatedTypeWitnesses)
    }

    /// Mach-O-free initializer for pure-value construction (tests, tooling).
    /// Carries no conformance descriptor — only the frozen attribution fields.
    package init(extensionName: ExtensionName, genericSignature: NodeReference?, conformingProtocolName: ProtocolName? = nil, resolvedAssociatedTypeWitnesses: [ResolvedAssociatedTypeWitness] = []) {
        self.extensionName = extensionName
        self.genericSignature = genericSignature
        self.protocolConformanceDescriptor = nil
        self.conformingProtocolName = conformingProtocolName
        self.associatedTypes = []
        self.resolvedAssociatedTypeWitnesses = resolvedAssociatedTypeWitnesses
    }

    /// Test/tooling surface: constructs a definition around a RAW descriptor
    /// reference, no parsed wrapper required — error-contract tests use it to
    /// build a definition whose materialization deterministically fails
    /// (a real descriptor layout re-wrapped at an out-of-bounds offset).
    package init(extensionName: ExtensionName, genericSignature: NodeReference?, protocolConformanceDescriptor: ProtocolConformanceDescriptor?) {
        self.extensionName = extensionName
        self.genericSignature = genericSignature
        self.protocolConformanceDescriptor = protocolConformanceDescriptor
        self.conformingProtocolName = nil
        self.associatedTypes = []
        self.resolvedAssociatedTypeWitnesses = []
    }

    /// Rebuilds the full `ProtocolConformance` (trailing objects included)
    /// from the retained descriptor; `nil` for member / typealias-only
    /// extensions. Materialization discipline (evolution proposal 0002):
    /// call at most once per operation and thread the result through as a
    /// local variable — the result is deliberately not cached.
    public func materializedProtocolConformance(in context: some ReadingContext) throws -> ProtocolConformance? {
        try protocolConformanceDescriptor.map { try ProtocolConformance(descriptor: $0, in: context) }
    }

    /// Folds another definition's associated types (and their frozen witness
    /// projections) into this one — the indexer's typealias-only merge path.
    package func absorbAssociatedTypes(of other: ExtensionDefinition) {
        associatedTypes.append(contentsOf: other.associatedTypes)
        for projection in other.resolvedAssociatedTypeWitnesses where !resolvedAssociatedTypeWitnesses.contains(projection) {
            resolvedAssociatedTypeWitnesses.append(projection)
        }
    }

    /// Folds another definition's members and nested declarations into this
    /// one — the indexer's same-container-identity merge (evolution proposal
    /// 0007): two `ExtensionDefinition`s under the same extension name with
    /// the same (protocol, where-clause, retroactive) identity are one source
    /// container that different producers discovered separately (the
    /// nested-type discovery vs the member-symbol scan), so their contents
    /// belong in one printed block. The producers see disjoint content, so
    /// this appends without member-level dedup; `orderedMembers` is rebuilt
    /// to interleave the union by offset.
    package func absorbMembers(of other: ExtensionDefinition) {
        types.append(contentsOf: other.types)
        protocols.append(contentsOf: other.protocols)
        allocators.append(contentsOf: other.allocators)
        constructors.append(contentsOf: other.constructors)
        variables.append(contentsOf: other.variables)
        functions.append(contentsOf: other.functions)
        subscripts.append(contentsOf: other.subscripts)
        staticVariables.append(contentsOf: other.staticVariables)
        staticFunctions.append(contentsOf: other.staticFunctions)
        staticSubscripts.append(contentsOf: other.staticSubscripts)
        missingSymbolWitnesses.append(contentsOf: other.missingSymbolWitnesses)
        absorbAssociatedTypes(of: other)
        // Either producer may have been the one that ran the recognition
        // (the member-symbol scan does; the nested-type discovery does not),
        // so the fact survives the merge whichever definition is primary.
        if objcImplementation == nil {
            objcImplementation = other.objcImplementation
        }
        orderedMembers = OrderedMember.offsetOrdered(OrderedMember.allMembers(from: self))
    }

    /// Records the recognition and joins the variables built from accessor
    /// symbols with the stored properties the ObjC ivar list carries, by the
    /// Swift property name the field-offset symbol supplies — a `lazy var`
    /// with the storage its name prefixes, which the ObjC ivar name still
    /// spells once that symbol is stripped.
    package func attachObjCImplementation(_ facts: ObjCImplementationClassFacts) {
        objcImplementation = facts
        for index in variables.indices {
            variables[index].objcImplementationStorage = facts.storageInstanceVariable(forPropertyNamed: variables[index].name)
        }
    }

    /// The ivars of an `@objc @implementation` no member definition accounts
    /// for — their accessor symbols were stripped or they never had any — in
    /// ivar-list order. The printer renders these on their own, since nothing
    /// else would show them.
    public var unrepresentedObjCImplementationInstanceVariables: [ObjCImplementationClassFacts.InstanceVariable] {
        guard let objcImplementation else { return [] }
        let representedStorages = variables.compactMap(\.objcImplementationStorage)
        let representedNames = Set(representedStorages.compactMap(\.swiftPropertyName))
        // A `lazy var`'s storage joins through the ObjC ivar name alone once
        // its field-offset symbol is stripped, so it has no Swift name to match.
        let representedIdentities = Set(representedStorages.map(ObjectIdentifier.init))
        return objcImplementation.instanceVariables.filter { instanceVariable in
            if representedIdentities.contains(ObjectIdentifier(instanceVariable)) { return false }
            guard let swiftPropertyName = instanceVariable.swiftPropertyName else { return true }
            return !representedNames.contains(swiftPropertyName)
        }
    }
}
