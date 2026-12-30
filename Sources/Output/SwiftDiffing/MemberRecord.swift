import Demangling
import Foundation
import SwiftDeclaration

/// A diff-ready projection of one member.
///
/// Two keys drive the algorithm:
/// - `identityKey` matches members across the two sides (added / removed /
///   common). For symbol-backed members it is the remangled declaration node
///   (the ABI identity); for entities with no symbol (stored fields, enum
///   cases, deinit) it is a namespaced source name, so a rename is add+remove.
/// - `payloadKey` detects a change *among matched* members. It folds in every
///   ABI-significant attribute that the identity does not already encode — for
///   a variable/subscript that is the accessor set (so `let` → `var` reports
///   `.modified`), for a field it is the type, for an enum case it is the tag
///   (so reordering / mid-inserting a case reports `.modified`).
public struct MemberRecord: Sendable, Codable, Equatable {
    public let identityKey: ABIKey
    public let payloadKey: ABIKey
    public let kind: MemberKind
    /// Human-readable rendering, surfaced on `MemberChange`.
    public let signature: String
    /// Whether this protocol requirement carries a **resilient default
    /// witness** (the descriptor's `defaultImplementation` pointer) — verdict
    /// metadata only, never part of the keys. `nil` for anything that is not
    /// a protocol requirement (or when the slot correlation is unavailable),
    /// which degrades the verdict to the plain status rule. Exact for both
    /// stripped slots (descriptor flag) and resolved members (PWT-offset
    /// correlation against
    /// `ProtocolDefinition.defaultedRequirementPWTOffsets`).
    ///
    /// Note the semantic is deliberately the ABI fact, not "the source has a
    /// default": the compiler emits default witnesses only for **resilient**
    /// protocols (public, library-evolution module). A non-resilient
    /// protocol reads `false` even when a source-level default exists — and
    /// that is the correct verdict input, because its old conformances'
    /// witness tables are fixed at compile time and a new requirement breaks
    /// them regardless of any default.
    public private(set) var hasDefaultImplementation: Bool?

    /// Whether the member's symbol — for a property or subscript, any of its
    /// accessors — is exported in its own or a derived form (`Tj`, `Tq`,
    /// `Tu`): the verdict the interface's `// not exported` annotation
    /// prints. Visibility metadata only, never part of the keys. A
    /// comparison reads it to tell, in a version whose image carries no
    /// local Swift symbols, a member that cannot be seen there from one that
    /// is gone (evolution proposal `evolution-unobservable-presence`): a
    /// non-exported member has no name left in such an image.
    ///
    /// `nil` for a record no symbol backs (a stored field, an enum case, an
    /// associated type or witness, a stripped requirement slot), when the
    /// image carries no export information, and on a record built without a
    /// verdict.
    public private(set) var isExported: Bool?

    /// `true` for a class member the image has no symbol of but those of its
    /// method descriptors (`Tq`), as a library-evolution image stripped of
    /// its local symbols has them; `nil` for every other record. A version
    /// from before Swift 5.0 names nothing that way, so there the member's
    /// absence says nothing (``ABIUnrecordedFacts``).
    public private(set) var isNamedOnlyByMethodDescriptor: Bool?

    /// `true` for a stored property, an enum case or an associated type
    /// witness whose type the image does not record, or records with a part
    /// it cannot name — a private type it does not say the surroundings of
    /// (evolution proposal `legacy-swift-metadata`). `nil` for every other
    /// record. Such a type is not compared with another version's.
    public private(set) var hasUnrecordedType: Bool?

    public init(
        identityKey: ABIKey,
        payloadKey: ABIKey,
        kind: MemberKind,
        signature: String,
        hasDefaultImplementation: Bool? = nil,
        isExported: Bool? = nil,
        isNamedOnlyByMethodDescriptor: Bool? = nil,
        hasUnrecordedType: Bool? = nil
    ) {
        self.identityKey = identityKey
        self.payloadKey = payloadKey
        self.kind = kind
        self.signature = signature
        self.hasDefaultImplementation = hasDefaultImplementation
        self.isExported = isExported
        self.isNamedOnlyByMethodDescriptor = isNamedOnlyByMethodDescriptor
        self.hasUnrecordedType = hasUnrecordedType
    }

    /// A copy with the default-implementation fact attached — used by the
    /// protocol member projection, where every member is a requirement.
    func withHasDefaultImplementation(_ hasDefaultImplementation: Bool?) -> MemberRecord {
        var record = self
        record.hasDefaultImplementation = hasDefaultImplementation
        return record
    }

    /// A copy with the export verdict attached — used by the freeze, which
    /// asks the module's verdict for every symbol-backed member.
    func withIsExported(_ isExported: Bool?) -> MemberRecord {
        var record = self
        record.isExported = isExported
        return record
    }

    /// A copy marked as named by its method descriptors alone, or as not —
    /// `false` is the same as nothing to say.
    func withIsNamedOnlyByMethodDescriptor(_ isNamedOnlyByMethodDescriptor: Bool) -> MemberRecord {
        guard isNamedOnlyByMethodDescriptor else { return self }
        var record = self
        record.isNamedOnlyByMethodDescriptor = true
        return record
    }

    /// A copy marked as having a type the image does not record, or as not —
    /// `false` is the same as nothing to say.
    func withHasUnrecordedType(_ hasUnrecordedType: Bool) -> MemberRecord {
        guard hasUnrecordedType else { return self }
        var record = self
        record.hasUnrecordedType = true
        return record
    }

    /// Whether only a symbol shows this member: a function, property,
    /// subscript, initializer or `deinit`. The other kinds — stored fields,
    /// enum cases, associated types and their witnesses, stripped
    /// requirement slots — are read from the image's metadata, which a strip
    /// leaves intact.
    var isSymbolBacked: Bool {
        switch kind {
        case .function, .allocator, .constructor, .variable, .subscript, .deinit:
            return true
        case .enumCase, .field, .associatedType, .associatedTypeWitness, .protocolRequirement:
            return false
        }
    }
}

// MARK: - Projection from the declaration model

extension MemberRecord {
    /// A function's mangled declaration node encodes static-ness and the
    /// function flavor (allocator / init), so for functions the node is both
    /// identity and payload — a matched function symbol is, by construction,
    /// unchanged.
    public static func make(_ function: FunctionDefinition) -> MemberRecord {
        let key = ABIKey.make(for: function.node)
        let kind: MemberKind
        switch function.kind {
        case .function: kind = .function
        case .allocator: kind = .allocator
        case .constructor: kind = .constructor
        }
        return MemberRecord(
            identityKey: key,
            payloadKey: key,
            kind: kind,
            signature: function.node.print(using: .default)
        )
    }

    /// `MemberDefinitionBuilder` picks the *getter* node as `.node`, so the identity
    /// tracks the property's type but NOT its mutability — a `let` → `var`
    /// change adds a separate setter symbol while leaving the getter identical.
    /// We therefore fold the accessor set into the payload so a mutability
    /// change reports `.modified`.
    public static func make(_ variable: VariableDefinition) -> MemberRecord {
        let identity = ABIKey.make(for: variable.node)
        return MemberRecord(
            identityKey: identity,
            payloadKey: composedPayload(identity, accessorTag(variable.accessors)),
            kind: .variable,
            signature: variable.node.print(using: .default)
        )
    }

    /// Same accessor caveat as `make(_ variable:)`.
    public static func make(_ subscriptDefinition: SubscriptDefinition) -> MemberRecord {
        let identity = ABIKey.make(for: subscriptDefinition.node)
        return MemberRecord(
            identityKey: identity,
            payloadKey: composedPayload(identity, accessorTag(subscriptDefinition.accessors)),
            kind: .subscript,
            signature: subscriptDefinition.node.print(using: .default)
        )
    }

    /// A stored field has no declaration symbol. Its identity is its source
    /// name (kept in a distinct `"field:"` namespace so it cannot collide with
    /// a same-spelled method's mangled key); its payload is its (unwrapped)
    /// type, so a retype at the same name is a `.modified`.
    ///
    /// Field *order* is deliberately not folded in here: for a resilient
    /// (non-frozen) struct, reordering stored properties is binary-compatible,
    /// so order-sensitivity would be a false positive. Enum cases — where order
    /// IS unconditionally ABI-significant — use ``makeCase(_:tag:)`` instead.
    /// TODO(P2): resilience-aware frozen-struct field-order sensitivity.
    /// Reference-storage (`weak` / `unowned`) needs no separate flag handling:
    /// the model derives it from `typeNode.contains(.weak)`, so it already
    /// travels in the `typeNode` the payload folds in. (The `indirect` flag is an
    /// enum-case concern, keyed — minus the flag — in ``makeCase(_:tag:)``.)
    ///
    /// A field whose type the image does not record has a node that is no type,
    /// and says what the interface prints in its place.
    public static func make(_ field: FieldDefinition) -> MemberRecord {
        let typeText = field.flags.contains(.hasUnrecordedType) ? "/* type not recorded */" : field.typeNode.print(using: .default)
        return MemberRecord(
            identityKey: .printed("field:" + field.name),
            payloadKey: ABIKey.makeUnwrappingType(for: field.typeNode),
            kind: .field,
            signature: field.name + ": " + typeText
        )
    }

    /// An enum case, keyed by name with the discriminant `tag` (declaration
    /// order) folded into the payload. Reordering or mid-inserting a case
    /// renumbers tags, which is unconditionally an ABI break, so the affected
    /// cases report `.modified`; appending a case leaves existing tags intact
    /// and only the new case reports `.added`.
    ///
    /// The `indirect` flag is folded in too: toggling it flips the payload
    /// between inline storage and a boxed heap reference — an ABI break the
    /// tag + type alone cannot see (same name, same tag, same payload type).
    public static func makeCase(_ field: FieldDefinition, tag: Int) -> MemberRecord {
        let payloadText = field.typeNode.print(using: .default)
        let isIndirect = field.flags.contains(.isIndirectCase)
        return MemberRecord(
            identityKey: .printed("case:" + field.name),
            payloadKey: .printed("tag:\(tag)|" + (isIndirect ? "indirect|" : "") + payloadText),
            kind: .enumCase,
            signature: (isIndirect ? "indirect case " : "case ") + field.name
        )
    }

    /// The presence of a deallocator (`deinit`) is itself an ABI signal — a
    /// class gaining `__deallocating_deinit`, or a value type becoming
    /// `~Copyable`, adds the slot. Keyed on presence only.
    public static func makeDeinit() -> MemberRecord {
        MemberRecord(identityKey: .printed("deinit"), payloadKey: .printed("deinit"), kind: .deinit, signature: "deinit")
    }

    /// A protocol's associated-type requirement (`ProtocolDefinition
    /// .associatedTypes` is `[String]`). Adding / removing one changes the
    /// protocol's witness-table shape, so it is an ABI signal. Keyed by name in
    /// its own namespace, so a rename is add+remove.
    public static func makeAssociatedType(_ name: String) -> MemberRecord {
        MemberRecord(
            identityKey: .printed("associatedType:" + name),
            payloadKey: .printed("associatedType:" + name),
            kind: .associatedType,
            signature: "associatedtype " + name
        )
    }

    /// A conformance's associated-type **witness** (which type got bound to the
    /// requirement), from the index-time-frozen projection. Distinct namespace
    /// from `associatedType:` — that is the requirement's existence on the
    /// protocol, this is the binding on the conforming type. The witness type
    /// is folded into the payload, so re-binding the same name reports
    /// `.modified`.
    public static func makeAssociatedTypeWitness(name: String, substitutedTypeText: String) -> MemberRecord {
        MemberRecord(
            identityKey: .printed("assocwitness:" + name),
            payloadKey: .printed("assocwitness:" + name + "|" + substitutedTypeText),
            kind: .associatedTypeWitness,
            signature: "typealias " + name + " = " + substitutedTypeText
        )
    }

    /// A protocol requirement whose symbol was stripped — the witness-table
    /// slot is the only remaining identity, so the record keys on the PWT
    /// offset (in its own `pwtslot:` namespace) and folds the requirement
    /// flags into the payload: a slot changing kind / instance-ness /
    /// async-ness / default-implementation presence at the same offset reports
    /// `.modified`, while inserting a requirement mid-table shifts every later
    /// slot's offset and honestly cascades as removed+added (the witness-table
    /// layout did change wholesale).
    ///
    /// Caveat: stripped-ness is a *symbolication* state, not an ABI fact — the
    /// same requirement appears as a resolved member on a symbol-rich build
    /// and as a `pwtslot:` record on a stripped one, so comparing binaries in
    /// different strip states reports a spurious member swap. See
    /// `Documentations/Internal/ProtocolRequirementProjection.md`.
    public static func makeProtocolRequirement(
        pwtOffset: Int,
        kindToken: String,
        isInstance: Bool,
        isAsync: Bool,
        hasDefaultImplementation: Bool
    ) -> MemberRecord {
        func bit(_ value: Bool) -> String { value ? "1" : "0" }
        return MemberRecord(
            identityKey: unnamedRequirementKey(pwtOffset: pwtOffset),
            payloadKey: .printed("pwtslot:\(pwtOffset)|\(kindToken)|instance:\(bit(isInstance))|async:\(bit(isAsync))|default:\(bit(hasDefaultImplementation))"),
            kind: .protocolRequirement,
            signature: "stripped requirement at PWT offset \(pwtOffset) — Kind: \(kindToken), isAsync: \(isAsync), isInstance: \(isInstance), hasDefaultImplementation: \(hasDefaultImplementation)",
            hasDefaultImplementation: hasDefaultImplementation
        )
    }

    /// The identity of a requirement without a name: its place in the witness
    /// table.
    static func unnamedRequirementKey(pwtOffset: Int) -> ABIKey {
        .printed("pwtslot:\(pwtOffset)")
    }

    // MARK: - Change detection

    /// Whether two records of one member tell a change: their payloads
    /// differ, and not only in a type one of them does not record.
    /// `unrecordedFacts` are those either version does not record: what the
    /// types spell of them (``ABIUnrecordedFacts/spelledInTypes``) is no change.
    /// An enum case and an associated type witness have their types as printed,
    /// which has none of it.
    package static func isChange(from oldRecord: MemberRecord, to newRecord: MemberRecord, ignoring unrecordedFacts: ABIUnrecordedFacts) -> Bool {
        guard oldRecord.payloadKey != newRecord.payloadKey else { return false }
        if differsOnly(in: unrecordedFacts, oldRecord, newRecord) { return false }
        guard oldRecord.hasUnrecordedType == true || newRecord.hasUnrecordedType == true else { return true }
        return oldRecord.payloadParts.beforeType != newRecord.payloadParts.beforeType
    }

    /// Whether the types of two records of one member differ, both recorded.
    static func isTypeChange(from oldRecord: MemberRecord, to newRecord: MemberRecord, ignoring unrecordedFacts: ABIUnrecordedFacts) -> Bool {
        guard oldRecord.payloadKey != newRecord.payloadKey, oldRecord.payloadParts.type != newRecord.payloadParts.type else { return false }
        return !differsOnly(in: unrecordedFacts, oldRecord, newRecord)
    }

    /// Whether the payloads, which are different, are the same without what
    /// their types spell of `unrecordedFacts`.
    private static func differsOnly(in unrecordedFacts: ABIUnrecordedFacts, _ record: MemberRecord, _ otherRecord: MemberRecord) -> Bool {
        guard !unrecordedFacts.isDisjoint(with: .spelledInTypes) else { return false }
        return record.payloadKey(without: unrecordedFacts) == otherRecord.payloadKey(without: unrecordedFacts)
    }

    private func payloadKey(without unrecordedFacts: ABIUnrecordedFacts) -> ABIKey {
        guard kind == .variable || kind == .subscript, case .printed(let payloadText) = payloadKey,
              let separatorRange = payloadText.range(of: Self.accessorSeparator, options: .backwards)
        else { return payloadKey.without(unrecordedFacts) }
        let identity = ABIKey(sortKey: String(payloadText[..<separatorRange.lowerBound]))
        return Self.composedPayload(identity.without(unrecordedFacts), String(payloadText[separatorRange.upperBound...]))
    }

    /// The payload split where a type starts: an enum case's tag from its
    /// payload type, and with it from `indirect`, which only a recorded type
    /// says anything about. The payload of every other kind is all type.
    private var payloadParts: (beforeType: Substring, type: Substring) {
        let payloadText = payloadKey.sortKey[...]
        guard kind == .enumCase, let separatorIndex = payloadText.firstIndex(of: "|") else { return ("", payloadText) }
        return (payloadText[..<separatorIndex], payloadText[separatorIndex...])
    }

    // MARK: - Compatibility refinement

    /// The record-level compatibility refinement shared by the two-sided
    /// differ and the evolution builder (one rule, so N == 2 verdicts cannot
    /// disagree). `nil` means "no refinement — use the status rule".
    ///
    /// - A protocol requirement **added without a resilient default witness**
    ///   is breaking (existing conformances lack the witness; Swift library
    ///   evolution permits requirement additions only with a default — and a
    ///   non-resilient protocol's compiled conformances break on any
    ///   addition, which the always-`false` descriptor bit reports
    ///   correctly). Added with a default — or with no fact available —
    ///   stays additive.
    /// - A stripped slot whose only payload change is **gaining** its default
    ///   implementation (`default:` 0 → 1, everything else equal) is
    ///   additive; losing it keeps the breaking status rule (conformances
    ///   relying on the default would trap).
    static func compatibilityOverride(old: MemberRecord?, new: MemberRecord?) -> Compatibility? {
        switch (old, new) {
        case (nil, let newRecord?):
            return newRecord.hasDefaultImplementation == false ? .breaking : nil
        case (let oldRecord?, let newRecord?):
            guard oldRecord.kind == .protocolRequirement, newRecord.kind == .protocolRequirement,
                  oldRecord.hasDefaultImplementation == false, newRecord.hasDefaultImplementation == true,
                  payloadIgnoringDefaultImplementation(oldRecord) == payloadIgnoringDefaultImplementation(newRecord)
            else { return nil }
            return .additive
        default:
            return nil
        }
    }

    /// A stripped slot's payload with the trailing `|default:<bit>` component
    /// removed, so "only the default bit changed" is decidable. The suffix is
    /// composed by `makeProtocolRequirement`, which keeps it last.
    private static func payloadIgnoringDefaultImplementation(_ record: MemberRecord) -> String {
        let payloadText = record.payloadKey.sortKey
        for suffix in ["|default:0", "|default:1"] where payloadText.hasSuffix(suffix) {
            return String(payloadText.dropLast(suffix.count))
        }
        return payloadText
    }

    /// A stable, order-independent fingerprint of a member's accessor kinds.
    private static func accessorTag(_ accessors: [Accessor]) -> String {
        accessors.map { accessorKindToken($0.kind) }.sorted().joined(separator: ",")
    }

    /// Stable token per accessor kind — an explicit switch rather than
    /// `String(describing:)` reflection, so the payload key stays injective by
    /// code rather than by the compiler's enum description format.
    static func accessorKindToken(_ kind: AccessorKind) -> String {
        switch kind {
        case .getter: return "get"
        case .setter: return "set"
        case .modifyAccessor: return "modify"
        case .readAccessor: return "read"
        case .borrowAccessor: return "borrow"
        case .mutateAccessor: return "mutate"
        case .initAccessor: return "init"
        case .none: return "none"
        }
    }

    /// What separates the accessors from the identity in a payload.
    private static let accessorSeparator = "|acc:"

    /// Combine an identity key with an extra attribute string into a payload
    /// key that differs whenever either component differs.
    private static func composedPayload(_ identity: ABIKey, _ attribute: String) -> ABIKey {
        .printed(identity.sortKey + accessorSeparator + attribute)
    }
}
