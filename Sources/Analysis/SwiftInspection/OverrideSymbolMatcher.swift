import MachOFoundation
import MachOSwiftSection
@_spi(Internals) import Demangling
@_spi(Internals) import SwiftSymbols

/// Matches a class's method descriptors to the symbols of the members they
/// dispatch to: the structural key both sides are joined on, and the member
/// an implementation symbol stands for. Which members an `override` is, is
/// ``OverrideAttribution``'s to say.
package enum OverrideSymbolMatcher {
    /// The structural key `MemberDefinitionBuilder` joins descriptor-side symbols to
    /// member-side symbols on: the member itself, out of whatever the symbol
    /// at a descriptor's implementation wraps it in.
    ///
    /// Three wrappers stand between a descriptor and its member, and keyed
    /// with them the two sides never match — no `override`, no vtable comment
    /// and, since evolution proposal 0006, a false `final`:
    ///
    /// - An async method's descriptor points at its `Tu` async function
    ///   pointer, and identical functions may have been merged into a `Tm`
    ///   one: both put a marker ahead of the member, or both do at once.
    /// - An override whose ABI differs from the overridden method's is entered
    ///   through a `TV` vtable thunk, whose tree holds the overriding member
    ///   and then the overridden one.
    ///
    /// Any other tree of more than the member, a resume function's say, keys
    /// as it is.
    package static func memberJoinKey(for node: NodeReference) -> StructuralNodeReferenceKey {
        StructuralNodeReferenceKey(memberNode(of: node) ?? node)
    }

    /// Whether the symbol is that of a member merged with an identical one,
    /// which may have a symbol of its own beside it.
    package static func isMergedFunction(_ node: NodeReference) -> Bool {
        node.kind == .global && node.children.contains { $0.kind == .mergedFunction }
    }

    /// Whether every one of a class member's symbols — a function's, or the
    /// accessors' of a property or subscript — has a vtable entry the class
    /// added, by its method descriptor's `Tq` symbol.
    ///
    /// An override has one where its ABI or its access differs from the
    /// overridden method's, and is then reached through that entry, as any
    /// other member. All of them, for a property: overriding a read-only one
    /// with a settable one adds an entry for the setter, which says nothing of
    /// the getter.
    package static func haveVTableEntriesOfTheirOwn(
        symbolNames: [String],
        in machO: some MachOSwiftSectionRepresentableWithCache
    ) -> Bool {
        let dispatchedNames = AccessLevelRecovery.dispatchedImplementationNames(of: symbolNames)
        return !dispatchedNames.isEmpty && dispatchedNames.allSatisfy { SwiftSymbolIndexStore.shared.containsSymbol(named: $0 + "Tq", in: machO) }
    }

    /// Finds the implementation symbol declared in `typeNode`'s class for one
    /// of the class's own vtable entries, skipping the members `claimedMembers`
    /// holds already. A vtable thunk never is one: it fills an entry of a
    /// superclass.
    ///
    /// The match is on the member's DIRECT declaration context. Matching on
    /// `first(of: .class)` — the first class node anywhere in the tree — accepts
    /// members of NESTED types as members of the enclosing class
    /// (`GraphHost.Data.graph.modify` reports `GraphHost`), which under identical
    /// code folding is how a vtable slot acquires a name belonging to something
    /// else entirely.
    ///
    /// It is purely a symbol-table matcher — no rendering.
    package static func demangledMemberSymbol(
        for symbols: Symbols,
        typeNode: Node,
        claimedMembers: borrowing Set<StructuralNodeReferenceKey> = [],
        in machO: some MachOSwiftSectionRepresentableWithCache
    ) -> DemangledSymbol? {
        guard let typeClassNode = typeNode.first(of: .class) else { return nil }
        for symbol in symbols {
            if let node = SwiftSymbolIndexStore.shared.demangledNodeReference(for: symbol, in: machO),
               node.declarationContextNode?.namesSameDeclaration(as: typeClassNode) == true,
               vtableThunkNode(of: node) == nil,
               !claimedMembers.contains(memberJoinKey(for: node)) {
                return DemangledSymbol(symbol: symbol, demangledNode: node)
            }
        }
        return nil
    }

    /// The one entity a symbol's tree names, past the markers of an async
    /// function pointer and of a merged function.
    private static func entityNode(of node: NodeReference) -> NodeReference? {
        guard node.kind == .global else { return nil }
        let entityNodes = node.children.drop { $0.kind == .asyncFunctionPointer || $0.kind == .mergedFunction }
        return entityNodes.count == 1 ? entityNodes.first : nil
    }

    /// The member a symbol is the implementation of, or enters through a
    /// vtable thunk; `nil` for a part of one, such as a resume function.
    static func memberNode(of node: NodeReference) -> NodeReference? {
        guard let entityNode = entityNode(of: node) else { return nil }
        return entityNode.kind == .vTableThunk ? entityNode.children.first : entityNode
    }

    /// The vtable thunk a symbol is, `vTableThunk(overriding, overridden)`.
    static func vtableThunkNode(of node: NodeReference) -> NodeReference? {
        entityNode(of: node).flatMap { $0.kind == .vTableThunk ? $0 : nil }
    }
}
