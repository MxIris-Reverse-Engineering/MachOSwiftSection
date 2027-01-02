import MachOFoundation
import MachOSwiftSection
@_spi(Internals) import Demangling
@_spi(Internals) import SwiftSymbols

/// Matches a class's method descriptors to the symbols of the members they
/// dispatch to: the structural key both sides are joined on, and the member
/// an implementation symbol stands for.
///
/// The declaration model and the dump both tell a class's `override`s by it,
/// so the two cannot disagree.
package enum OverrideSymbolMatcher {
    /// The structural key `MemberDefinitionBuilder` joins descriptor-side symbols to
    /// member-side symbols on: the member itself, out of whatever the symbol
    /// at a descriptor's implementation wraps it in.
    ///
    /// Two wrappers stand between a descriptor and its member, and keyed with
    /// them the two sides never match — no `override`, no vtable comment and,
    /// since evolution proposal 0006, a false `final`:
    ///
    /// - An async method's descriptor points at its `Tu` async function
    ///   pointer, whose tree carries an `.asyncFunctionPointer` marker ahead
    ///   of the member.
    /// - An override whose ABI differs from the overridden method's is entered
    ///   through a `TV` vtable thunk, whose tree holds the overriding member
    ///   and then the overridden one.
    ///
    /// Any other tree of more than the member — a merged function, a resume
    /// function — keys as it is.
    package static func memberJoinKey(for node: NodeReference) -> StructuralNodeReferenceKey {
        guard let entityNode = entityNode(of: node) else { return StructuralNodeReferenceKey(node) }
        return StructuralNodeReferenceKey(entityNode.kind == .vTableThunk ? entityNode.children.first ?? entityNode : entityNode)
    }

    /// The one entity a symbol's tree names, past the marker of an async
    /// function pointer and past that of a merged function around a vtable
    /// thunk. A merged member is left whole: it is another symbol beside the
    /// member's own.
    private static func entityNode(of node: NodeReference) -> NodeReference? {
        guard node.kind == .global, let firstNode = node.children.first else { return nil }
        switch (firstNode.kind, node.children.count) {
        case (.asyncFunctionPointer, 2):
            return node.children.second
        case (.mergedFunction, 2):
            return node.children.second.flatMap { $0.kind == .vTableThunk ? $0 : nil }
        case (_, 1):
            return firstNode
        default:
            return nil
        }
    }

    /// The member a symbol is the implementation of, a merged one's too;
    /// `nil` for a part of one, such as a resume function.
    fileprivate static func memberNode(of node: NodeReference) -> NodeReference? {
        if let entityNode = entityNode(of: node) {
            return entityNode.kind == .vTableThunk ? entityNode.children.first : entityNode
        }
        guard node.kind == .global, node.children.count == 2, node.children.first?.kind == .mergedFunction else { return nil }
        return node.children.second
    }

    /// The vtable thunk a symbol is, `vTableThunk(overriding, overridden)`.
    fileprivate static func vtableThunkNode(of node: NodeReference) -> NodeReference? {
        entityNode(of: node).flatMap { $0.kind == .vTableThunk ? $0 : nil }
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
            if let demangledSymbol = memberSymbol(symbol, declaredIn: typeClassNode, in: machO),
               vtableThunkNode(of: demangledSymbol.demangledNode) == nil,
               !claimedMembers.contains(memberJoinKey(for: demangledSymbol.demangledNode)) {
                return demangledSymbol
            }
        }
        return nil
    }

    fileprivate static func memberSymbol(
        _ symbol: Symbol,
        declaredIn typeClassNode: Node,
        in machO: some MachOSwiftSectionRepresentableWithCache
    ) -> DemangledSymbol? {
        guard let node = SwiftSymbolIndexStore.shared.demangledNodeReference(for: symbol, in: machO),
              let declarationContextNode = node.declarationContextNode,
              declarationContextNode.namesSameDeclaration(as: typeClassNode) else { return nil }
        return DemangledSymbol(symbol: symbol, demangledNode: node)
    }

    /// The members of `classWrapper` that override one of a superclass, for a
    /// caller that wants no more of them than that.
    package static func overridingMemberKeys(
        of classWrapper: Class,
        named typeNode: Node,
        in machO: some MachOSwiftSectionRepresentableWithCache
    ) -> Set<StructuralNodeReferenceKey> {
        guard !classWrapper.methodOverrideDescriptors.isEmpty || !classWrapper.methodDefaultOverrideDescriptors.isEmpty else { return [] }
        let ownMembers = classWrapper.methodDescriptors.compactMap { $0.attributedMemberNode(in: machO).map(memberJoinKey(for:)) }
        var attribution = OverridingMemberAttribution(ofClassNamed: typeNode, membersWithOwnVTableEntry: Set(ownMembers))
        var keys: Set<StructuralNodeReferenceKey> = []
        for descriptor in classWrapper.methodOverrideDescriptors {
            guard let overridingMember = attribution.overridingMember(for: descriptor, in: machO) else { continue }
            keys.insert(overridingMember.joinKey)
        }
        for descriptor in classWrapper.methodDefaultOverrideDescriptors {
            guard let overridingMember = attribution.overridingMember(for: descriptor, in: machO) else { continue }
            keys.insert(overridingMember.joinKey)
        }
        return keys
    }
}

/// Which member of a class each of its override descriptors dispatches to.
///
/// A descriptor tells the address of the implementation, and identical code
/// folding may have put several of the class's members there, members that
/// override nothing among them. What picks one is, in this order, the method
/// the descriptor says is overridden, which the overriding member shares its
/// name with and a vtable thunk spells out; and where this image cannot name
/// that method, a thunk before a member, since a thunk is made for an
/// override and nothing else.
///
/// Ask for the descriptors one after the other: each answer is taken by it.
package struct OverridingMemberAttribution {
    package struct OverridingMember {
        /// See ``OverrideSymbolMatcher/memberJoinKey(for:)``.
        package let joinKey: StructuralNodeReferenceKey

        /// Whether the descriptor points at a vtable thunk, not at the member.
        package let isEnteredThroughThunk: Bool
    }

    private struct Candidate {
        let member: OverridingMember
        /// The implementation symbol's own tree.
        let node: NodeReference
        /// The member the symbol is the implementation of.
        let memberNode: NodeReference
        /// What a vtable thunk says it stands in for.
        let overriddenMemberNode: NodeReference?
    }

    private let typeClassNode: Node?

    /// The members a descriptor was matched to directly, and those with a
    /// vtable entry of their own: a class may add one for an override whose
    /// ABI differs, whose superclass's entry then goes through a thunk.
    private var directMembers: Set<StructuralNodeReferenceKey>

    private var thunks: Set<StructuralNodeReferenceKey> = []

    private var membersOfThunks: Set<StructuralNodeReferenceKey> = []

    /// By implementation address, where thousands of symbols may sit that a
    /// class's every empty method asks for again.
    private var candidatesByOffset: [Int: [Candidate]] = [:]

    package init(ofClassNamed typeNode: Node, membersWithOwnVTableEntry: Set<StructuralNodeReferenceKey>) {
        typeClassNode = typeNode.first(of: .class)
        directMembers = membersWithOwnVTableEntry
    }

    /// `nil` where no symbol at the implementation is a member of the class
    /// that can override the method.
    package mutating func overridingMember(
        for descriptor: MethodOverrideDescriptor,
        in machO: some MachOSwiftSectionRepresentableWithCache
    ) -> OverridingMember? {
        overridingMember(among: descriptor.implementationSymbols(in: machO), overriding: overriddenMemberNode(of: descriptor, in: machO), in: machO)
    }

    /// The descriptor names two methods of the superclass, and its
    /// implementation neither.
    package mutating func overridingMember(
        for descriptor: MethodDefaultOverrideDescriptor,
        in machO: some MachOSwiftSectionRepresentableWithCache
    ) -> OverridingMember? {
        overridingMember(among: descriptor.implementationSymbols(in: machO), overriding: nil, in: machO)
    }

    private mutating func overridingMember(
        among symbols: Symbols?,
        overriding overriddenMemberNode: NodeReference?,
        in machO: some MachOSwiftSectionRepresentableWithCache
    ) -> OverridingMember? {
        guard let symbols else { return nil }
        var bestCandidate: (candidate: Candidate, likelihood: Int)?
        for candidate in candidates(among: symbols, in: machO) {
            guard let likelihood = likelihood(of: candidate, overriding: overriddenMemberNode), likelihood > bestCandidate?.likelihood ?? 0 else { continue }
            bestCandidate = (candidate, likelihood)
        }
        guard let (candidate, _) = bestCandidate else { return nil }
        if candidate.member.isEnteredThroughThunk {
            thunks.insert(StructuralNodeReferenceKey(candidate.node))
            membersOfThunks.insert(candidate.member.joinKey)
        } else {
            directMembers.insert(candidate.member.joinKey)
        }
        return candidate.member
    }

    private mutating func candidates(among symbols: Symbols, in machO: some MachOSwiftSectionRepresentableWithCache) -> [Candidate] {
        if let candidates = candidatesByOffset[symbols.offset] { return candidates }
        guard let typeClassNode else { return [] }
        let candidates: [Candidate] = symbols.compactMap { symbol in
            guard let node = OverrideSymbolMatcher.memberSymbol(symbol, declaredIn: typeClassNode, in: machO)?.demangledNode,
                  let memberNode = OverrideSymbolMatcher.memberNode(of: node) else { return nil }
            let vtableThunkNode = OverrideSymbolMatcher.vtableThunkNode(of: node)
            let joinKey = OverrideSymbolMatcher.memberJoinKey(for: node)
            return Candidate(
                member: OverridingMember(joinKey: joinKey, isEnteredThroughThunk: vtableThunkNode != nil),
                node: node,
                memberNode: memberNode,
                overriddenMemberNode: vtableThunkNode?.children.second
            )
        }
        candidatesByOffset[symbols.offset] = candidates
        return candidates
    }

    /// How sure it is that the descriptor means `candidate`; `nil` for one
    /// taken already, and for one that cannot override the method.
    private func likelihood(of candidate: Candidate, overriding overriddenMemberNode: NodeReference?) -> Int? {
        if candidate.member.isEnteredThroughThunk {
            guard !thunks.contains(StructuralNodeReferenceKey(candidate.node)) else { return nil }
        } else {
            guard !directMembers.contains(candidate.member.joinKey) else { return nil }
        }
        guard let overriddenMemberNode else {
            if candidate.member.isEnteredThroughThunk { return 3 }
            return membersOfThunks.contains(candidate.member.joinKey) ? 1 : 2
        }
        if let thunkedMemberNode = candidate.overriddenMemberNode, thunkedMemberNode.structurallyEquals(overriddenMemberNode) { return 3 }
        switch candidate.memberNode.resemblance(toOverriddenMember: overriddenMemberNode) {
        case .sameLabels: return 2
        case .sameName: return 1
        case .none: return nil
        }
    }

    /// The method a descriptor says is overridden, by the `Tq` symbol of its
    /// own descriptor: the superclass's, in this image or bound from another.
    private func overriddenMemberNode(of descriptor: MethodOverrideDescriptor, in machO: some MachOSwiftSectionRepresentableWithCache) -> NodeReference? {
        guard let overriddenMethod = try? descriptor.methodDescriptor(in: machO.context) else { return nil }
        let memberNode: NodeReference? = switch overriddenMethod {
        case .symbol(let symbol):
            SymbolicDemangler.demangleSymbolReference(for: symbol, in: machO).flatMap { MethodDescriptorAttribution.memberNode(unwrappingMethodDescriptorNode: $0, in: machO) }
        case .element(let methodDescriptor):
            methodDescriptor.attributedMemberNode(in: machO)
        }
        return memberNode?.children.first
    }
}

extension NodeReference {
    fileprivate enum MemberResemblance {
        case none
        case sameName
        case sameLabels
    }

    /// Whether the two members have the name an override must share with what
    /// it overrides. The types may differ, which is what a vtable thunk is for.
    fileprivate func resemblance(toOverriddenMember overriddenMemberNode: NodeReference) -> MemberResemblance {
        guard (kind == .static) == (overriddenMemberNode.kind == .static) else { return .none }
        let (accessorKind, declarationNode) = declarationOfMember
        let (overriddenAccessorKind, overriddenDeclarationNode) = overriddenMemberNode.declarationOfMember
        guard declarationNode.kind == overriddenDeclarationNode.kind,
              declarationNode.declaredNameOfMember == overriddenDeclarationNode.declaredNameOfMember,
              (accessorKind == nil) == (overriddenAccessorKind == nil)
        else { return .none }
        let labels = declarationNode.children.first(of: .labelList).map(StructuralNodeReferenceKey.init)
        let overriddenLabels = overriddenDeclarationNode.children.first(of: .labelList).map(StructuralNodeReferenceKey.init)
        return accessorKind == overriddenAccessorKind && labels == overriddenLabels ? .sameLabels : .sameName
    }

    /// The function, initializer, variable or subscript inside a `static` and
    /// an accessor.
    private var declarationOfMember: (accessorKind: Node.Kind?, declarationNode: NodeReference) {
        let memberNode = kind == .static ? children.first ?? self : self
        guard let firstChild = memberNode.children.first, firstChild.kind == .variable || firstChild.kind == .subscript else { return (nil, memberNode) }
        return (memberNode.kind, firstChild)
    }

    /// The base name, without the discriminator of a private one; `nil` for
    /// an initializer and a subscript, which have none.
    private var declaredNameOfMember: String? {
        for childNode in children.dropFirst() {
            switch childNode.kind {
            case .identifier, .prefixOperator, .infixOperator, .postfixOperator:
                return childNode.text
            case .privateDeclName:
                return childNode.children.at(1)?.text
            default:
                continue
            }
        }
        return nil
    }
}
