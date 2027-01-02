import MemberwiseInit
import Demangling
import MachOSwiftSection
import MachOFoundation
import SwiftSymbols
import SwiftSectionUtilities
import SwiftInspection
import SwiftObjCInterop
import SwiftDeclarationRendering

@MemberwiseInit(.public)
public struct FunctionDefinition: Sendable {
    public let node: NodeReference
    public let name: String
    public let kind: FunctionKind
    public let symbol: DemangledSymbol
    public let isGlobalOrStatic: Bool
    public let methodDescriptor: MethodDescriptorWrapper?
    public let offset: Int?
    public let vtableOffset: Int?
    /// What ``vtableOffset`` is counted from.
    public var vtableOffsetBase: VTableOffsetBase = .metadata
    /// Whether the member's implementation is that of an override and nothing
    /// proves the member to be the one: the linker folded several onto one
    /// address, or a strip removed a name. Neither `override` nor `final` is
    /// known of it then. Set at index time.
    public var isPossibleOverride: Bool = false
    public var attributes: [SwiftAttribute] = []

    // `||`, not a `??` chain: `??` is right-associative, so
    // `a?.x ?? a?.y ?? false` parses as `a?.x ?? (a?.y ?? false)` — with a
    // non-nil descriptor the left side is always `.some(bool)` and the
    // default-override predicate is never consulted (the historical form
    // returned `false` for every `.methodDefaultOverride` wrapper).
    ///
    /// Counts only JOINED ObjC evidence. A tie made from the member's name
    /// alone is recorded on `objcMember` but acted on by the consumer that
    /// asked for it — `resolvedObjCMemberFacts(trustingSelectorNameEvidence:)`.
    public var isOverride: Bool { (objcMember?.isJoinedOverride ?? false) || (methodDescriptor?.isMethodOverride ?? false) || (methodDescriptor?.isMethodDefaultOverride ?? false) }

    /// A type-level function with a vtable method descriptor was declared `class`:
    /// `static` members are implicitly final and never get one (mangling cannot tell them apart).
    /// An ObjC-side override is `class` as well — `override static` is not Swift.
    public var isClassMember: Bool { kind == .function && isGlobalOrStatic && (methodDescriptor != nil || (objcMember?.isJoinedOverride ?? false)) }

    /// The ObjC method this member implements (evolution proposals
    /// `objc-ancestor-override-recovery` and `objc-member-selector-recovery`),
    /// set at index time from the class's ObjC method table: the selector, the
    /// ancestor it overrides — if any; an override of an ObjC-inherited member
    /// has no override-table entry, the compiler emits a NEW vtable entry for
    /// it, and an `@objc @implementation` class has no vtable at all — and
    /// whether the selector was spelled in `@objc(name)`. Feeds `isOverride`,
    /// `isClassMember` and the `@objc` attribute; the dump prints the selector
    /// and the ancestor.
    public var objcMember: ObjCMember? = nil

    /// Recovered `final` (evolution proposal 0006): set at index time when the
    /// owning class's vtable was readable and this member carries no vtable
    /// method descriptor — the dispatch shape `final` compiles to. Always
    /// `false` outside class bodies (extensions, protocols, value types), for
    /// type-level members (`static` is implicitly final), and for allocators
    /// (`final` is not a valid initializer modifier).
    public var isFinal: Bool = false

    /// Set on conformance-extension members whose witness resolved through
    /// the protocol requirement's DEFAULT implementation (evolution proposal
    /// 0007): the code lives in a protocol extension, not on the conforming
    /// type — several such witnesses typically share one identical-code-folded
    /// address, which is why they used to read as suspicious same-address
    /// "members" of the type (issue #106 §5).
    public var isProtocolExtensionDefault: Bool = false

    /// How far the declaration can be seen, as far as the binary tells
    /// (evolution proposal `access-level-recovery`), set at index time. `nil`
    /// for a declaration that takes no access level: a protocol requirement,
    /// a member of a type imported from C.
    public var accessLevel: RecoveredAccessLevel? = nil
}
