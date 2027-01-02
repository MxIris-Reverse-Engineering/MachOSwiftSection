import MemberwiseInit
import Demangling
import SwiftDeclarationRendering
import SwiftInspection
import SwiftObjCInterop

public struct FieldFlags: OptionSet, Sendable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    public static let isVariable = FieldFlags(rawValue: 1 << 0)
    public static let isLazy = FieldFlags(rawValue: 1 << 1)
    public static let isWeak = FieldFlags(rawValue: 1 << 2)
    public static let isIndirectCase = FieldFlags(rawValue: 1 << 3)
    public static let isUnowned = FieldFlags(rawValue: 1 << 4)
    public static let isUnownedUnsafe = FieldFlags(rawValue: 1 << 5)
    public static let isArtificial = FieldFlags(rawValue: 1 << 6)
    /// The field record carries a non-empty mangled type name. For enum cases
    /// this is the ABI's payload-case signal (a `Void` payload participates in
    /// the payload-case count and keeps its parentheses), captured at index
    /// time so renderers need not re-read the record positionally.
    public static let hasMangledTypeName = FieldFlags(rawValue: 1 << 7)
    /// The stored property has a type, or the enum case a payload, and the file
    /// does not say which: a compiler from before Swift 5.0 wrote it (evolution
    /// proposal `legacy-swift-metadata`). `typeNode` is empty then.
    public static let hasUnrecordedType = FieldFlags(rawValue: 1 << 8)
}

@MemberwiseInit(.public)
public struct FieldDefinition: AccessorRepresentable, Sendable {
    public let name: String
    public let typeNode: NodeReference
    public let flags: FieldFlags

    /// Accessors resolved from the symbol table for this stored property
    /// (getter/setter/modify), carrying the vtable method descriptors and
    /// slots where the owning class's vtable attribution succeeded. Empty when
    /// no accessor symbol joined — enum cases, stripped symbol tables, or
    /// fields the indexer never saw accessor symbols for.
    public var accessors: [Accessor] = []

    /// The caller-facing type from the getter symbol. Differs from `typeNode`
    /// for lazy storage, whose field record carries the `Optional` storage
    /// type rather than the type callers see.
    public var accessorTypeNode: NodeReference? = nil

    /// Recovered `final` (evolution proposal 0006): inside a class whose
    /// vtable was readable, a stored `var` whose joined accessors carry no
    /// vtable method descriptor was declared `final`. Set at index time;
    /// stays `false` whenever the evidence is missing (no accessor join, no
    /// vtable, value type, actor).
    public var isFinal: Bool = false

    // Also provided by `AccessorRepresentable`'s extension; kept spelled out
    // here because it predates the conformance (evolution proposal 0006) and
    // callers read it as a field-level fact.
    public var hasVTableAccessor: Bool { accessors.contains { $0.methodDescriptor != nil } }

    /// `@objc`, when the property's accessors are entries of the class's ObjC
    /// method table: a `To` thunk symbol beside one of them, or the table's
    /// own join. Set at index time; empty for enum cases and value types.
    public var attributes: [SwiftAttribute] = []

    /// The ObjC method one of this property's accessors implements, set at
    /// index time from the class's ObjC method table. Always joined evidence:
    /// the name-only tier infers overrides, and a stored property is none.
    /// See `FunctionDefinition.objcMember`.
    public var objcMember: ObjCMember? = nil

    /// How far the declaration can be seen, as far as the binary tells
    /// (evolution proposal `access-level-recovery`), set at index time. `nil`
    /// for an enum case, an artificial field and a field of a type imported
    /// from C.
    public var accessLevel: RecoveredAccessLevel? = nil

    /// The setter's level where it is narrower than the property's, as in
    /// `public private(set)`. `nil` otherwise, a property without a setter
    /// included.
    public var setterAccessLevel: RecoveredAccessLevel? = nil
}

extension FieldDefinition {
    /// Swift forbids overriding with storage, so an ancestor implementing the
    /// property's selector is a method Swift does not know of (a private one),
    /// never something this property overrides. Shadows the
    /// `AccessorRepresentable` answer, which counts that ancestor.
    public var isOverride: Bool { hasVTableOverrideAccessor }

    /// A stored property overrides nothing, whatever shares its accessors'
    /// addresses.
    public var isPossibleOverride: Bool { false }

    /// Whether the property's accessors are reached through the ObjC runtime.
    public var isObjC: Bool { attributes.contains(.objc) }

    /// The selector to print inside `@objc(…)`, or `nil` when the compiler
    /// derives it from the property's name.
    public var explicitObjCSelector: String? {
        guard let objcMember, objcMember.hasExplicitSelector else { return nil }
        return objcMember.selector
    }

    /// Whether this is the artificial `_rawLayout` record a Swift 6.4 compiler
    /// emits for a `@_rawLayout(like:)` struct — the like type, recorded so
    /// offline tools can size the struct; not a stored property. Both
    /// conditions matter: an actor's `$defaultActor` storage is artificial
    /// too and is a real field, and nothing stops a stored property from
    /// being named `_rawLayout`.
    public var isRawLayoutStorage: Bool {
        FieldRecordRendering.isRawLayoutStorageRecord(name: name, isArtificial: flags.contains(.isArtificial))
    }
}
