import MachOSwiftSection
import SwiftDeclarationRendering
import SwiftSymbols

public enum OrderedMember: Sendable {
    case allocator(FunctionDefinition)
    case variable(VariableDefinition)
    case function(FunctionDefinition)
    case `subscript`(SubscriptDefinition)

    /// The minimum vtable slot offset among all descriptors of this member.
    public var minVTableOffset: Int? {
        switch self {
        case .allocator(let f), .function(let f):
            return f.vtableOffset
        case .variable(let v):
            return v.accessors.compactMap(\.vtableOffset).min()
        case .subscript(let s):
            return s.accessors.compactMap(\.vtableOffset).min()
        }
    }

    /// Where the member's first vtable slot lies among the class's.
    ///
    /// The numbers alone say so when they all count from the metadata's
    /// address point. Read from a file, a class under a resilient superclass
    /// counts its own slots from its first member and those it overrides from
    /// the overridden class's: two scales, and a superclass's part of the
    /// metadata is the one in front.
    private var firstVTableSlotPosition: (isAmongOwnMembers: Int, offset: Int)? {
        func position(_ offset: Int?, _ base: VTableOffsetBase) -> (isAmongOwnMembers: Int, offset: Int)? {
            offset.map { (isAmongOwnMembers: base == .immediateMembers ? 1 : 0, offset: $0) }
        }
        switch self {
        case .allocator(let function), .function(let function):
            return position(function.vtableOffset, function.vtableOffsetBase)
        case .variable(let variable):
            return variable.accessors.compactMap { position($0.vtableOffset, $0.vtableOffsetBase) }.min { $0 < $1 }
        case .subscript(let subscriptDefinition):
            return subscriptDefinition.accessors.compactMap { position($0.vtableOffset, $0.vtableOffsetBase) }.min { $0 < $1 }
        }
    }

    /// The minimum symbol file offset (MachO offset) among all symbols of this member.
    ///
    /// A variable's SE-0400 init accessor takes no part: whether the image
    /// kept it depends on the build, not on where the source declared the
    /// property, so it would move the property between builds (evolution
    /// proposal `init-accessor-recovery`).
    public var minSymbolOffset: Int {
        switch self {
        case .allocator(let f), .function(let f):
            return f.symbol.offset
        case .variable(let v):
            return v.accessors.lazy.filter { $0.kind != .initAccessor }.map(\.symbol.offset).min() ?? .max
        case .subscript(let s):
            return s.accessors.map(\.symbol.offset).min() ?? .max
        }
    }

    /// The PWT (Protocol Witness Table) offset of this member, used for protocol requirement ordering.
    public var pwtOffset: Int? {
        switch self {
        case .allocator(let f), .function(let f):
            return f.offset
        case .variable(let v):
            return v.offset
        case .subscript(let s):
            return s.offset
        }
    }

    /// Sort: vtable members first (by vtable offset), then remaining (by symbol offset).
    package static func classOrdered(_ members: [OrderedMember]) -> [OrderedMember] {
        let withoutVTable = members.filter { $0.minVTableOffset == nil }
            .sorted { $0.minSymbolOffset < $1.minSymbolOffset }
        return vtableOrdered(members) + withoutVTable
    }

    /// The members that own a vtable slot, in slot order — the order the
    /// class metadata lays its vtable out in, which for the class's own slots
    /// is the source's declaration order. Members without a slot are left out.
    package static func vtableOrdered(_ members: [OrderedMember]) -> [OrderedMember] {
        members.compactMap { member in member.firstVTableSlotPosition.map { (member: member, position: $0) } }
            .sorted { $0.position < $1.position }
            .map(\.member)
    }

    /// Sort by MachO symbol file offset.
    package static func offsetOrdered(_ members: [OrderedMember]) -> [OrderedMember] {
        members.sorted { $0.minSymbolOffset < $1.minSymbolOffset }
    }

    /// Sort by PWT offset (protocol witness table byte offset).
    package static func pwtOrdered(_ members: [OrderedMember]) -> [OrderedMember] {
        members.sorted { ($0.pwtOffset ?? .max) < ($1.pwtOffset ?? .max) }
    }

    /// Collect all members from a Definition into a flat list, in the canonical
    /// category order defined by `MemberCategory`.
    package static func allMembers(from definition: some Definition) -> [OrderedMember] {
        MemberCategory.allCases.flatMap { definition.members(in: $0) }
    }
}
