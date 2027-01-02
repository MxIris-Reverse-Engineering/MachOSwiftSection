import MemberwiseInit
import SwiftSymbols
import MachOSwiftSection
import SwiftInspection
import SwiftObjCInterop
import SwiftDeclarationRendering

public protocol AccessorRepresentable: Sendable {
    var accessors: [Accessor] { get }

    /// The ObjC method the member implements, recovered from the class's ObjC
    /// method table (evolution proposals `objc-ancestor-override-recovery` and
    /// `objc-member-selector-recovery`). An override of an ObjC-inherited
    /// member has a NEW vtable entry rather than an override-table one, so
    /// only the ObjC side proves it.
    var objcMember: ObjCMember? { get }
}

extension AccessorRepresentable {
    public var isStored: Bool { accessors.contains { $0.kind == .none } }
    /// Counts only JOINED ObjC evidence. A tie made from the member's name
    /// alone is recorded on `objcMember` but acted on by the consumer that
    /// asked for it — `resolvedObjCMemberFacts(trustingSelectorNameEvidence:)`.
    public var isOverride: Bool {
        (objcMember?.isJoinedOverride ?? false) || hasVTableOverrideAccessor
    }
    /// Whether any accessor's vtable method descriptor marks it an override.
    public var hasVTableOverrideAccessor: Bool {
        accessors.contains { ($0.methodDescriptor?.isMethodOverride ?? false) || ($0.methodDescriptor?.isMethodDefaultOverride ?? false) }
    }
    /// Whether the member may be an override and nothing proves it, see
    /// ``Accessor/isPossibleOverride``.
    public var isPossibleOverride: Bool {
        !hasVTableOverrideAccessor && accessors.contains(where: \.isPossibleOverride)
    }
    public var hasSetter: Bool { accessors.contains { $0.kind == .setter } }
    public var hasModifyAccessor: Bool { accessors.contains { $0.kind == .modifyAccessor } }
    /// SE-0507. A `borrow` accessor excludes a declared `get` and a `mutate`
    /// requires a `borrow`, so the two decide the accessor block on their
    /// own; a getter or setter beside them is one the compiler synthesized.
    public var hasBorrowAccessor: Bool { accessors.contains { $0.kind == .borrowAccessor } }
    public var hasMutateAccessor: Bool { accessors.contains { $0.kind == .mutateAccessor } }
    /// SE-0400. The image keeps the init accessor only while something
    /// references it or exports it, so `false` says nothing about the
    /// source: an optimized, dead-stripped image drops every one its
    /// initializers inlined.
    public var hasInitAccessor: Bool { accessors.contains { $0.kind == .initAccessor } }
    public var hasVTableAccessor: Bool { accessors.contains { $0.methodDescriptor != nil } }
}

@MemberwiseInit(.public)
public struct Accessor: Sendable {
    public let kind: AccessorKind
    public let symbol: DemangledSymbol
    public let methodDescriptor: MethodDescriptorWrapper?
    public let offset: Int?
    public let vtableOffset: Int?
    /// What ``vtableOffset`` is counted from.
    public var vtableOffsetBase: VTableOffsetBase = .metadata
    /// Whether the accessor's implementation is that of an override and nothing
    /// proves its member to be the one: the linker folded several onto one
    /// address, or a strip removed a name. Neither `override` nor `final` is
    /// known of it then. Set at index time.
    public var isPossibleOverride: Bool = false
}
