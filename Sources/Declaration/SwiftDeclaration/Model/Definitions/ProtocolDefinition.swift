import Foundation
import MachOSwiftSection
import MemberwiseInit
import OrderedCollections
import Demangling
import Semantic
import SwiftStdlibToolbox
@_spi(Internals) import SwiftSymbols
@_spi(Internals) import SwiftInspection

/// A protocol of an image, as the declaration model holds it.
///
/// `@unchecked Sendable` for the reason `TypeDefinition` gives: written only
/// while the model is built and while `index(in:)` runs once behind
/// `DefinitionIndexing`'s lock; printing writes nothing to it.
public final class ProtocolDefinition: Definition, MutableDefinition, @unchecked Sendable {
    /// The protocol's descriptor reference (evolution proposal 0002). The
    /// full `MachOSwiftSection.Protocol` — requirement arrays included — is
    /// rebuilt on demand via `materializedProtocol(in:)` instead of living
    /// on every definition for its lifetime; the name is frozen separately
    /// in `protocolName`.
    public let protocolDescriptor: ProtocolDescriptor

    public let protocolName: ProtocolName

    public package(set) weak var parent: TypeDefinition?

    public package(set) var extensionContext: ExtensionContext? = nil

    public package(set) var defaultImplementationExtensions: [ExtensionDefinition] = []

    /// Whether `SwiftDeclarationPrinter.printProtocolDefinition` prints
    /// ``defaultImplementationExtensions`` right after the protocol's
    /// declaration: true only for a protocol declared at the top level.
    ///
    /// A protocol nested in a type, or declared in an extension of another
    /// module's type (which leaves it an ``extensionContext`` and no
    /// ``parent``), prints inside that declaration's braces, where Swift
    /// cannot put an extension. Its default-implementation extensions belong
    /// at the top level instead: the interface prints them in its block for
    /// nested protocols, and a host that prints such a protocol by itself
    /// appends them after it. A protocol declared in an extension of its own
    /// module's type is the nested kind: the compiler parents it on the type.
    ///
    /// The printer, the interface builder (`SwiftInterfaceBuilder`) and hosts
    /// all read this one rule rather than restating it, so they cannot
    /// disagree on where those extensions print.
    public var printsDefaultImplementationExtensionsAfterDeclaration: Bool {
        parent == nil && extensionContext == nil
    }

    public package(set) var associatedTypes: [String] = []

    /// The invertible protocols each associated type is declared to suppress
    /// (`associatedtype Element: ~Copyable`, SE-0503), by name. The binary
    /// does not record the declaration, so this holds only what the image's
    /// extensions of the protocol prove (`SuppressedAssociatedTypeInference`):
    /// an associated type without an entry may still be suppressible.
    public package(set) var suppressedInvertibleProtocolsByAssociatedTypeName: [String: InvertibleProtocolSet] = [:]

    public package(set) var allocators: [FunctionDefinition] = []

    public package(set) var constructors: [FunctionDefinition] = []

    public package(set) var variables: [VariableDefinition] = []

    public package(set) var functions: [FunctionDefinition] = []

    public package(set) var subscripts: [SubscriptDefinition] = []

    public package(set) var staticVariables: [VariableDefinition] = []

    public package(set) var staticFunctions: [FunctionDefinition] = []

    public package(set) var staticSubscripts: [SubscriptDefinition] = []

    public package(set) var strippedSymbolicRequirements: [StrippedSymbolicRequirement] = []

    /// The PWT offsets of every requirement (resolved or stripped) that
    /// carries a **resilient default witness** — read from the descriptor's
    /// relative pointer (pure arithmetic, no symbol table), so the fact is
    /// exact even when the default's own symbol is stripped. The compiler
    /// emits default witnesses only for resilient protocols (public,
    /// library-evolution module); a non-resilient protocol's requirements
    /// never appear here even with source-level defaults. Correlates with the
    /// `offset` stored on resolved members' definitions/accessors; consumed
    /// by SwiftDiffing's default-implementation-aware compatibility verdict.
    public package(set) var defaultedRequirementPWTOffsets: Set<Int> = []

    public package(set) var orderedMembers: [OrderedMember] = []

    /// Whether `index(in:)` has completed a pass over this definition. Safe
    /// to read from any thread.
    public var isIndexed: Bool {
        DefinitionIndexing.isIndexed(self)
    }

    /// The flag behind `isIndexed`; `DefinitionIndexing` alone reads and
    /// writes it, under its lock.
    var hasCompletedIndexing = false

    /// Whether this protocol's descriptor is in the image's export trie,
    /// resolved once at construction (see ``ExportStatus``). Available the
    /// moment `SwiftDeclarationIndexer.prepare()` returns — the verdict needs
    /// only the descriptor's offset and the name node, never `index(in:)`'s
    /// products. Same symbol-index caveat as
    /// ``TypeDefinition/exportStatus``.
    public let exportStatus: ExportStatus

    /// How far the protocol can be seen, as far as the binary tells (evolution
    /// proposal `access-level-recovery`); available as soon as
    /// ``exportStatus`` is. `nil` when nothing tells, and for a local type or
    /// a declaration nested in a private one.
    public let accessLevel: RecoveredAccessLevel?

    public var hasMembers: Bool {
        !associatedTypes.isEmpty || !variables.isEmpty || !functions.isEmpty ||
            !subscripts.isEmpty || !staticVariables.isEmpty || !staticFunctions.isEmpty || !staticSubscripts.isEmpty || !allocators.isEmpty || !constructors.isEmpty || !strippedSymbolicRequirements.isEmpty
    }

    /// The initializer still receives the full wrapper — the indexer holds
    /// one from the section sweep anyway — but only its descriptor reference
    /// is retained.
    public init(`protocol`: MachOSwiftSection.`Protocol`, in machO: some MachOSwiftSectionRepresentableWithCache) throws {
        self.protocolDescriptor = `protocol`.descriptor
        let node = try SymbolicDemangler.demangleContext(for: .protocol(`protocol`.descriptor), in: machO.context)
        let protocolName = ProtocolName(node: InternedNodeReferenceCache.shared.reference(interning: node, in: machO))
        self.protocolName = protocolName
        let verdict = DescriptorExportVerdict.resolve(descriptor: `protocol`.descriptor, nameNode: protocolName.node, descriptorKind: .protocolDescriptor, in: machO)
        self.exportStatus = ExportStatus(verdict)
        self.accessLevel = AccessLevelRecovery(in: machO)?.accessLevel(of: `protocol`.descriptor, named: protocolName.node, verdict: verdict, in: machO)?.level
    }

    /// Test/tooling surface: constructs a definition around a RAW descriptor
    /// reference, no parsed wrapper required — error-contract tests use it to
    /// build a definition whose materialization deterministically fails
    /// (a real descriptor layout re-wrapped at an out-of-bounds offset).
    /// Mirrors `ExtensionDefinition`'s descriptor-only initializer.
    /// `exportStatus` defaults to the no-verdict case because a definition
    /// built this way has no trustworthy descriptor to rule on.
    package init(
        protocolDescriptor: ProtocolDescriptor,
        protocolName: ProtocolName,
        exportStatus: ExportStatus = .descriptorSymbolNameUnresolvable,
        accessLevel: RecoveredAccessLevel? = nil
    ) {
        self.protocolDescriptor = protocolDescriptor
        self.protocolName = protocolName
        self.exportStatus = exportStatus
        self.accessLevel = accessLevel
    }

    /// Rebuilds the full `MachOSwiftSection.Protocol` (requirement arrays
    /// included) from the retained descriptor. Materialization discipline
    /// (evolution proposal 0002): call at most once per operation and thread
    /// the result through as a local variable — the result is deliberately
    /// not cached.
    public func materializedProtocol(in context: some ReadingContext) throws -> MachOSwiftSection.`Protocol` {
        try MachOSwiftSection.`Protocol`(descriptor: protocolDescriptor, in: context)
    }
}
