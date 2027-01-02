import MachOFoundation
import MachOSwiftSection
import SwiftStdlibToolbox
@_spi(Internals) import Demangling
@_spi(Internals) import MachOCaches
@_spi(Internals) import SwiftSymbols

/// Which members of a class override one of a superclass, by the class's
/// override descriptors. The declaration model and the dump both ask here, so
/// the two cannot disagree.
///
/// A descriptor gives the address of the implementation. Identical code folding
/// may have put several of the class's members there, members that override
/// nothing among them, and stripping may have removed the name of the one that
/// does while an exported one stayed. A `final` member taken for an override
/// says the opposite of the source and looks like any other, so a member
/// counts as one only where that is proven:
///
/// - **A vtable thunk** (`TV`) names the member that overrides and the one it
///   overrides, and exists for nothing else.
/// - **The signature**: the descriptor says which method is overridden, and a
///   class cannot declare another member of the same name, labels and types.
/// - **Elimination**: the image still has its local symbols, so the overriding
///   member's is among those at the address, and only one of them can be it.
///
/// A member that may be the one and is not proven to be is told apart
/// (``possiblyOverridingMembers``): of it neither `override` nor `final` is
/// known.
package struct OverrideAttribution {
    /// The member an override descriptor dispatches to.
    package struct Match {
        /// See ``OverrideSymbolMatcher/memberJoinKey(for:)``.
        package let joinKey: StructuralNodeReferenceKey

        /// The tree of the symbol at the implementation: the member's own, or
        /// its vtable thunk's or async function pointer's.
        package let implementationNode: NodeReference

        /// Whether the descriptor points at a vtable thunk, not at the member.
        package let isEnteredThroughThunk: Bool
    }

    /// For each of the class's override descriptors, in order, the member it
    /// dispatches to, `nil` where that is not proven.
    package private(set) var matches: [Match?] = []

    /// Every member proven to override, with the position of a descriptor at
    /// its implementation. Several thunks at one address prove as many
    /// members and not which descriptor means which, so this may hold more
    /// than ``matches``.
    package private(set) var descriptorIndicesByOverridingMember: [StructuralNodeReferenceKey: Int] = [:]

    /// The members that share a descriptor's implementation and may be what it
    /// means, or may not.
    package private(set) var possiblyOverridingMembers: Set<StructuralNodeReferenceKey> = []

    /// A class's default override descriptors take no part: a resilient class
    /// has them for the subclasses of clients built against an older version
    /// of it, and they say nothing of what it overrides itself.
    package init(of classWrapper: Class, named typeNode: Node, in machO: some MachOSwiftSectionRepresentableWithCache) {
        guard !classWrapper.methodOverrideDescriptors.isEmpty, let typeClassNode = typeNode.first(of: .class) else {
            matches = classWrapper.methodOverrideDescriptors.map { _ in nil }
            return
        }
        let keepsLocalSymbols = SwiftSymbolIndexStore.shared.hasLocalSwiftSymbols(in: machO) ?? false
        let isClassPrivate = typeClassNode.first(of: .privateDeclName, .localDeclName) != nil
        for descriptor in classWrapper.methodOverrideDescriptors {
            let candidates = descriptor.implementationSymbols(in: machO).map {
                ClassMemberSymbolIndex.shared.candidates(at: $0, ofClassNamed: typeClassNode, in: machO)
            } ?? []
            if let overriddenMemberNode = Self.overriddenMemberNode(of: descriptor, in: machO) {
                add(candidates, overriding: overriddenMemberNode, isClassPrivate: isClassPrivate, keepsLocalSymbols: keepsLocalSymbols)
            } else {
                add(candidates, keepsLocalSymbols: keepsLocalSymbols)
            }
        }
        possiblyOverridingMembers.subtract(descriptorIndicesByOverridingMember.keys)
    }

    /// For a descriptor that says which method is overridden.
    private mutating func add(
        _ candidates: [ClassMemberSymbolIndex.Candidate],
        overriding overriddenMemberNode: NodeReference,
        isClassPrivate: Bool,
        keepsLocalSymbols: Bool
    ) {
        let overriddenMember = MemberSignature(of: overriddenMemberNode)
        let thunks = candidates.filter(\.isVTableThunk)
        if let thunk = thunks.first(where: { $0.overriddenMemberNode?.structurallyEquals(overriddenMemberNode) ?? false })
            ?? thunks.onlyElement(where: { MemberSignature(of: $0.memberNode).canOverride(overriddenMember, isClassPrivate: isClassPrivate) }) {
            return add(thunk)
        }
        let members = candidates.filter { !$0.isVTableThunk && MemberSignature(of: $0.memberNode).canOverride(overriddenMember, isClassPrivate: isClassPrivate) }.uniqueMembers
        if let member = members.onlyElement(where: { MemberSignature(of: $0.memberNode).isCertainlyTheOverride(of: overriddenMember) }) {
            return add(member)
        }
        addByElimination(members, keepsLocalSymbols: keepsLocalSymbols)
    }

    /// For a descriptor whose overridden method has no name here: one of a
    /// superclass in another image of the cache, or whose symbol was stripped.
    private mutating func add(_ candidates: [ClassMemberSymbolIndex.Candidate], keepsLocalSymbols: Bool) {
        let thunks = candidates.filter(\.isVTableThunk)
        let members = candidates.filter { !$0.isVTableThunk }.uniqueMembers
        guard !thunks.isEmpty else { return addByElimination(members, keepsLocalSymbols: keepsLocalSymbols) }
        // Each fills an entry of a superclass, whichever this descriptor is.
        for thunk in thunks {
            recordOverridingMember(thunk.joinKey)
        }
        if thunks.count == 1, members.isEmpty {
            add(thunks[0])
        } else {
            possiblyOverridingMembers.formUnion(members.map(\.joinKey))
            matches.append(nil)
        }
    }

    private mutating func addByElimination(_ members: [ClassMemberSymbolIndex.Candidate], keepsLocalSymbols: Bool) {
        if keepsLocalSymbols, members.count == 1 {
            add(members[0])
        } else {
            possiblyOverridingMembers.formUnion(members.map(\.joinKey))
            matches.append(nil)
        }
    }

    private mutating func add(_ candidate: ClassMemberSymbolIndex.Candidate) {
        recordOverridingMember(candidate.joinKey)
        matches.append(Match(joinKey: candidate.joinKey, implementationNode: candidate.node, isEnteredThroughThunk: candidate.isVTableThunk))
    }

    /// For the descriptor whose match comes next.
    private mutating func recordOverridingMember(_ joinKey: StructuralNodeReferenceKey) {
        guard descriptorIndicesByOverridingMember[joinKey] == nil else { return }
        descriptorIndicesByOverridingMember[joinKey] = matches.count
    }

    /// The method a descriptor says is overridden, by the `Tq` symbol of its
    /// own descriptor: the superclass's, in this image or bound from another.
    private static func overriddenMemberNode(of descriptor: MethodOverrideDescriptor, in machO: some MachOSwiftSectionRepresentableWithCache) -> NodeReference? {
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

extension Array {
    fileprivate func onlyElement(where isIncluded: (Element) -> Bool) -> Element? {
        let elements = filter(isIncluded)
        return elements.count == 1 ? elements[0] : nil
    }
}

extension [ClassMemberSymbolIndex.Candidate] {
    /// One for each member: its own symbol and its async function pointer or
    /// merged copy are the same one.
    fileprivate var uniqueMembers: [ClassMemberSymbolIndex.Candidate] {
        var seenMembers: Set<StructuralNodeReferenceKey> = []
        return filter { seenMembers.insert($0.joinKey).inserted }
    }
}

/// What of a class member's name an override must share with what it overrides,
/// and what of its types tells it from an overload.
private struct MemberSignature {
    private let isStatic: Bool
    /// `nil` for what is no accessor.
    private let accessorKind: Node.Kind?
    /// The function, initializer, variable or subscript.
    private let declarationNode: NodeReference

    /// `memberNode` is the member a symbol names, without its `global`.
    init(of memberNode: NodeReference) {
        isStatic = memberNode.kind == .static
        let innerNode = isStatic ? memberNode.children.first ?? memberNode : memberNode
        if let firstChild = innerNode.children.first, firstChild.kind == .variable || firstChild.kind == .subscript {
            accessorKind = innerNode.kind
            declarationNode = firstChild
        } else {
            accessorKind = nil
            declarationNode = innerNode
        }
    }

    /// Whether the member has the name an override of `overriddenMember` must
    /// have: the kind of declaration and of accessor, the base name, the
    /// labels and the number of parameters. An initializer and a subscript
    /// have no base name and go by the rest. The types may differ, which is
    /// what a vtable thunk is for.
    func canOverride(_ overriddenMember: MemberSignature, isClassPrivate: Bool) -> Bool {
        isStatic == overriddenMember.isStatic
            && accessorKind == overriddenMember.accessorKind
            && declarationNode.kind == overriddenMember.declarationNode.kind
            && isGenericDeclaration == overriddenMember.isGenericDeclaration
            && hasOverridingName(of: overriddenMember, isClassPrivate: isClassPrivate)
            && labels == overriddenMember.labels
            && parameterCount == overriddenMember.parameterCount
    }

    /// A private member is known by the file it is in too, which overrides it
    /// in the same file only. One that is less visible than what it overrides
    /// is no override, unless the class is not visible itself.
    private func hasOverridingName(of overriddenMember: MemberSignature, isClassPrivate: Bool) -> Bool {
        guard declaredName.text == overriddenMember.declaredName.text else { return false }
        switch (declaredName.privateDiscriminator, overriddenMember.declaredName.privateDiscriminator) {
        case (let discriminator?, let overriddenDiscriminator?): return discriminator == overriddenDiscriminator
        case (_?, nil): return isClassPrivate
        case (nil, _): return true
        }
    }

    /// Whether the class can have no other member that ``canOverride(_:isClassPrivate:)``
    /// `overriddenMember`: a property's name is its own, and overloads differ
    /// in their parameters, their result, or in being `async`.
    ///
    /// A type naming a generic parameter proves nothing: the superclass's
    /// first parameter and the class's own are both spelled `A`.
    func isCertainlyTheOverride(of overriddenMember: MemberSignature) -> Bool {
        if declarationNode.kind == .variable { return true }
        guard !isGenericDeclaration, !overriddenMember.isGenericDeclaration,
              let functionType, let overriddenFunctionType = overriddenMember.functionType
        else { return false }
        func isEqualConcrete(_ kind: Node.Kind) -> Bool {
            let memberChild = functionType.children.first(of: kind)
            let overriddenChild = overriddenFunctionType.children.first(of: kind)
            guard memberChild?.namesGenericParameter != true,
                  overriddenChild?.namesGenericParameter != true
            else { return false }
            return memberChild.map(StructuralNodeReferenceKey.init) == overriddenChild.map(StructuralNodeReferenceKey.init)
        }
        guard isEqualConcrete(.argumentTuple), isEqualConcrete(.asyncAnnotation) else { return false }
        // An initializer's result is its own class, which on a generic
        // superclass names the superclass's generic parameters without
        // making the initializer's parameter types ambiguous.
        return declarationNode.kind == .allocator || declarationNode.kind == .constructor || isEqualConcrete(.returnType)
    }

    /// The base name; no text for an initializer and a subscript.
    private var declaredName: (text: String?, privateDiscriminator: String?) {
        for childNode in declarationNode.children.dropFirst() {
            switch childNode.kind {
            case .identifier, .prefixOperator, .infixOperator, .postfixOperator:
                return (childNode.text, nil)
            case .privateDeclName:
                return (childNode.children.at(1)?.text, childNode.children.first?.text)
            default:
                continue
            }
        }
        return (nil, nil)
    }

    private var labels: StructuralNodeReferenceKey? {
        declarationNode.children.first(of: .labelList).map(StructuralNodeReferenceKey.init)
    }

    /// The labels alone do not tell it: those of `f(_:)` and of `f(_:_:)` are
    /// the same empty list.
    private var parameterCount: Int? {
        guard let parametersNode = functionType?.children.first(of: .argumentTuple)?.children.first?.children.first else { return nil }
        return parametersNode.kind == .tuple ? parametersNode.children.count : 1
    }

    /// Whether the declaration carries a generic signature of its own, even
    /// when none of its parameters mention a generic type parameter.
    private var isGenericDeclaration: Bool {
        declarationNode.children.first(of: .type)?.children.first?.kind == .dependentGenericType
    }

    /// Of a function, initializer or subscript, out of a generic one's
    /// signature.
    private var functionType: NodeReference? {
        guard declarationNode.kind != .variable, var typeNode = declarationNode.children.first(of: .type)?.children.first else { return nil }
        if typeNode.kind == .dependentGenericType, let innerTypeNode = typeNode.children.at(1)?.children.first {
            typeNode = innerTypeNode
        }
        return typeNode
    }
}

extension NodeReference {
    fileprivate var namesGenericParameter: Bool {
        contains(.dependentGenericParamType)
    }
}

/// The implementation symbols that are a class's members, by the address they
/// sit at and the class.
///
/// Thousands of symbols may sit at one address — SwiftUICore's empty function
/// has 2,878 names — and every class with an empty override asks for its own
/// among them, so the symbols of a crowded address are sorted by class once
/// for the image.
final class ClassMemberSymbolIndex: Sendable {
    static let shared = ClassMemberSymbolIndex()

    /// First asked while indexing a type, maybe after the indexer claimed its
    /// groups, and its trees are in the symbol store.
    private let cache = SharedCache<Storage>(evictionGroup: .classMemberSymbols, follows: [.swiftSymbolStore])

    private init() {}

    struct Candidate {
        /// The symbol's tree.
        let node: NodeReference
        /// The member it is the implementation of, or a vtable thunk of.
        let memberNode: NodeReference
        let joinKey: StructuralNodeReferenceKey
        /// What a vtable thunk says it stands in for.
        let overriddenMemberNode: NodeReference?
        fileprivate let contextNode: NodeReference

        var isVTableThunk: Bool { overriddenMemberNode != nil }

        fileprivate init?(symbol: Symbol, in machO: some MachOSwiftSectionRepresentableWithCache) {
            guard let node = SwiftSymbolIndexStore.shared.demangledNodeReference(for: symbol, in: machO),
                  let memberNode = OverrideSymbolMatcher.memberNode(of: node),
                  let contextNode = node.declarationContextNode
            else { return nil }
            self.node = node
            self.memberNode = memberNode
            self.contextNode = contextNode
            joinKey = OverrideSymbolMatcher.memberJoinKey(for: node)
            overriddenMemberNode = OverrideSymbolMatcher.vtableThunkNode(of: node)?.children.at(1)
        }
    }

    /// `@unchecked Sendable`: the one stored dictionary is behind its `@Mutex`.
    final class Storage: @unchecked Sendable {
        /// By the class's own name, which is not all of it: the classes that
        /// share one are told apart when asked for.
        @Mutex
        private var candidatesByClassNameByOffset: [Int: [String: [Candidate]]] = [:]

        fileprivate func candidatesByClassName(at offset: Int) -> [String: [Candidate]]? {
            _candidatesByClassNameByOffset.withLockUnchecked { $0[offset] }
        }

        fileprivate func store(_ candidatesByClassName: [String: [Candidate]], at offset: Int) {
            _candidatesByClassNameByOffset.withLockUnchecked { $0[offset] = candidatesByClassName }
        }
    }

    /// How many symbols make it worth sorting them.
    private static let crowdedSymbolCount = 16

    /// The members of the class `typeClassNode` names among `symbols`, which
    /// share an address, in order.
    func candidates(at symbols: Symbols, ofClassNamed typeClassNode: Node, in machO: some MachOSwiftSectionRepresentableWithCache) -> [Candidate] {
        let candidates: [Candidate]
        if symbols.count < Self.crowdedSymbolCount {
            candidates = symbols.compactMap { Candidate(symbol: $0, in: machO) }
        } else {
            guard let className = typeClassNode.declaredClassName else { return [] }
            candidates = candidatesByClassName(at: symbols, in: machO)[className] ?? []
        }
        return candidates.filter { $0.contextNode.namesSameDeclaration(as: typeClassNode) }
    }

    /// Sorted outside the lock, since demangling may wait for another thread;
    /// two that do it at once sort the same.
    private func candidatesByClassName(at symbols: Symbols, in machO: some MachOSwiftSectionRepresentableWithCache) -> [String: [Candidate]] {
        let storage = cache.storage(in: machO) { _ in Storage() }
        if let candidatesByClassName = storage?.candidatesByClassName(at: symbols.offset) { return candidatesByClassName }
        var candidatesByClassName: [String: [Candidate]] = [:]
        for symbol in symbols {
            guard let candidate = Candidate(symbol: symbol, in: machO), let className = candidate.contextNode.first(of: .class)?.declaredClassName else { continue }
            candidatesByClassName[className, default: []].append(candidate)
        }
        storage?.store(candidatesByClassName, at: symbols.offset)
        return candidatesByClassName
    }
}

extension DemanglingNode {
    /// A class node's own name, without its context and the discriminator of a
    /// private one.
    fileprivate var declaredClassName: String? {
        guard let nameNode = children.at(1) else { return nil }
        return nameNode.text ?? nameNode.children.at(1)?.text
    }
}
