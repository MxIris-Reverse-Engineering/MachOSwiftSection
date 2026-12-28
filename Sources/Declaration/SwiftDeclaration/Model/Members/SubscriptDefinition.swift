import MemberwiseInit
import Demangling
import SwiftInspection
import SwiftObjCInterop

@MemberwiseInit(.public)
public struct SubscriptDefinition: Sendable, AccessorRepresentable {
    public let node: NodeReference
    public let accessors: [Accessor]
    public let isStatic: Bool
    public var attributes: [SwiftAttribute] = []
    public var offset: Int? { accessors.first?.offset }
    public var hasVTableOffset: Bool { accessors.contains { $0.vtableOffset != nil } }

    /// A type-level subscript whose accessors have vtable method descriptors was declared `class`:
    /// `static` members are implicitly final and never get one (mangling cannot tell them apart).
    /// An ObjC-side override is `class` as well — `override static` is not Swift.
    public var isClassMember: Bool { isStatic && (hasVTableAccessor || (objcMember?.isJoinedOverride ?? false)) }

    /// The ObjC method one of this subscript's accessors implements, set at
    /// index time from the class's ObjC method table. See `FunctionDefinition.objcMember`.
    public var objcMember: ObjCMember? = nil

    /// Recovered `final` (evolution proposal 0006): set at index time when the
    /// owning class's vtable was readable and none of this member's accessors
    /// carry a vtable method descriptor — the dispatch shape `final` compiles
    /// to. Always `false` outside class bodies and for type-level members.
    public var isFinal: Bool = false

    /// Set on conformance-extension members whose witness resolved through
    /// the protocol requirement's DEFAULT implementation (evolution proposal
    /// 0007) — the code lives in a protocol extension, not on the conforming
    /// type. See `FunctionDefinition.isProtocolExtensionDefault`.
    public var isProtocolExtensionDefault: Bool = false

    /// How far the declaration can be seen, as far as the binary tells
    /// (evolution proposal `access-level-recovery`), set at index time. `nil`
    /// when the image holds no evidence, or for a declaration that takes no
    /// access level of its own: a protocol requirement, a protocol witness, a
    /// member of a private or local type.
    public var accessLevel: RecoveredAccessLevel? = nil

    /// The setter's level where it is narrower than the property's, as in
    /// `public private(set)`. `nil` otherwise, a property without a setter
    /// included.
    public var setterAccessLevel: RecoveredAccessLevel? = nil
}
