import Foundation
import FoundationToolbox
import MachOKit
@_spi(Internals) import MachOAddressResolution
import MachOSwiftSection
import Demangling
import OrderedCollections
@_spi(Internals) import SwiftInspection
import SwiftThunkAnalysis
import MachODependencies
@_spi(Internals) import SwiftSymbols

/// Carries the logging floor onto the rewriter.
///
/// `@Loggable` on a **protocol** rather than on the rewriter itself: the
/// rewriter is generic over its `MachO` reader, and applied to a type the macro
/// expands to a static *stored* property, which a generic type cannot have. On a
/// protocol it expands to computed properties in an extension instead, so any
/// conformer — generic or not — gets `logger` and can use `#log`. Same shape as
/// `NestedSpecializationLogging` in `SwiftSpecialization`, which carries the
/// depth-limit diagnostic onto `TypeDefinition` for the same reason.
///
/// `fileprivate`, not `private`: the conformer lives in this file, so file scope
/// is exactly the reach needed — and it keeps a purely local logging helper out
/// of the module's namespace. `private` does NOT work: it caps the generated
/// extension members at `private`, and `#log` expands inside the conformer,
/// where that is not visible.
@Loggable(.fileprivate, subsystem: "com.machoswiftsection.swift-declaration-rendering", category: "OpaqueTypeRewriter")
fileprivate protocol OpaqueTypeRewriteLogging {}

/// Receives an opaque-type rewrite failure so the caller can route it.
///
/// A closure rather than a `SwiftIndexEvents.Dispatcher`: the events live in
/// `SwiftDeclaration`, which *depends on* this module, so naming the type here
/// would close a dependency cycle. The interface path passes a closure that
/// dispatches the event; the dump path (`SwiftDump` has no event machinery at
/// all) passes nothing and takes the os_log floor below.
package typealias OpaqueTypeDegradationReporter = @Sendable (any Error) -> Void

extension Node {
    /// The generic arguments an `opaqueType` node carries, keyed by the depth
    /// of the parameter each one binds.
    ///
    /// Internal rather than private for the same reason the rewriter below is:
    /// reaching this through `resolveOpaqueType(in:)` needs a binary that
    /// happens to carry an opaque type with a matching type list, and what it
    /// pins fails *silently* in rendered output — a mis-collected list either
    /// leaves a parameter unsubstituted (printing `A` / `A1`) or substitutes a
    /// type belonging to a different parameter, and neither raises.
    ///
    /// The node spells one argument list per declaration around the opaque
    /// result, outermost first, and the mangler writes a list for EVERY such
    /// declaration — an empty one for a level that declares no parameter
    /// (`ASTMangler::appendBoundGenericArgs`). A list's position is therefore
    /// not its depth: the runtime flattens the lists and regroups them by the
    /// descriptor's own depths (`resolveOpaqueType` →
    /// `_gatherGenericParameters`), and so does this, given the opaque type
    /// descriptor's `depthLayout`. Keyed by position instead, the argument of
    /// a generic function in a non-generic type was looked up in the type's
    /// empty list and never substituted (Xcodes' `MainToolbarModifier.Body`
    /// printed `SwiftUI.TupleToolbarContent<A>`). Without a layout the lists
    /// stay keyed by position, which is right whenever no level around the
    /// result is non-generic.
    ///
    /// The walk over the lists mirrors `TypeDecoder.decodeMangledType`'s over
    /// the same child, including its stop at the first level that is not a
    /// `typeList`.
    static func opaqueTypeGenericArgumentsByDepth(of opaqueTypeNode: Node, depthLayout: GenericParameterDepthLayout? = nil) -> OrderedDictionary<Int, [Node]> {
        var argumentsByDepth: OrderedDictionary<Int, [Node]> = [:]
        var flattenedArguments: [Node] = []
        guard let rootTypeListNode = opaqueTypeNode[safeChild: 2] else { return argumentsByDepth }
        for (depth, typeListNode) in rootTypeListNode.children.enumerated() {
            guard typeListNode.isKind(of: .typeList) else { break }
            // `.children`, NOT the node itself: `Node` iterates in PREORDER
            // *including the root*, so `for type in typeListNode` yields the
            // `typeList` node, then every element, then every descendant of
            // every element. Position 0 was therefore the `typeList` node —
            // kind `.typeList`, which the rewriter's `isKind(of: .type)` guard
            // rejects, so parameter 0 was never substituted — and every later
            // parameter read whatever preorder left at its index: the element
            // to its left, or a fragment of that element's subtree.
            argumentsByDepth[depth] = Array(typeListNode.children)
            flattenedArguments.append(contentsOf: typeListNode.children)
        }
        guard let depthLayout else { return argumentsByDepth }
        var argumentsByParameterDepth: OrderedDictionary<Int, [Node]> = [:]
        for (flatIndex, argument) in flattenedArguments.enumerated() {
            // More arguments than the descriptor has parameters: a list this
            // walk misread, so the positional reading is the one left.
            guard let position = depthLayout.position(ofParameterAt: flatIndex) else { return argumentsByDepth }
            argumentsByParameterDepth[position.depth, default: []].append(argument)
        }
        return argumentsByParameterDepth
    }

    /// Substitutes an opaque type's generic parameters with the concrete
    /// arguments carried by the `opaqueType` node's type list.
    ///
    /// Internal rather than private so the substitution contract can be unit
    /// tested directly: driving it through `resolveOpaqueType(in:)` needs a
    /// binary that happens to contain the right opaque-type shape.
    ///
    /// It substitutes type arguments only, never a declaration the tree
    /// names (`substitutingGenericParameters(_:)`, SwiftInspection): an
    /// expansion's nested opaque type names its declaration by mangling, and
    /// that declaration's own parameters share their `(depth, index)` with
    /// the ones bound here. SwiftUI's `popover(isPresented:…)` expands to an
    /// opaque type of `popoverCore(…)`, whose own `Content` is `qd__` — the
    /// parameter `(1, 0)`, which the outer opaque type binds to the client's
    /// content view. A `Node.Rewriter` substituted it too: bottom-up, it has
    /// rewritten a subtree before it meets the node that would rule it out.
    /// The declaration then named nothing any image exports, the by-name
    /// lookup failed, and the interface printed that wrong name.
    final class OpaqueTypeGenericParameterRewriter<MachO: MachOSwiftSectionRepresentableWithCache> {
        let machO: MachO

        let typeList: OrderedDictionary<Int, [Node]>

        init(machO: MachO, typeList: OrderedDictionary<Int, [Node]>) {
            self.machO = machO
            self.typeList = typeList
        }

        func rewrite(_ node: Node) -> Node {
            node.substitutingGenericParameters { parameterNode in
                guard let depth: Int = parameterNode[safeChild: 0]?.index?.cast(),
                      let index: Int = parameterNode[safeChild: 1]?.index?.cast(),
                      let type = typeList[depth, default: []][safe: index],
                      type.isKind(of: .type), let substitutedType = type.firstChild
                else { return nil }
                // The substituted type's content, NOT the parameter's first
                // child: a `dependentGenericParamType`'s children are its
                // depth and index literals, so returning the first one hands
                // back the DEPTH and renders as a bare number in
                // generic-argument position (`SwiftUI.StaticIf<A1, 1, C1>`).
                // The `isKind(of: .type)` guard above is what licenses
                // unwrapping `type`'s envelope here.
                return substitutedType.copy()
            }
        }
    }

    /// Which branch of each availability-conditional accessor thunk to
    /// substitute, by thunk.
    ///
    /// A thunk absent from the selection takes index 0 — the branch for a
    /// system that passes the check, which is what ``AccessorThunkResolving`` puts
    /// first. A caller rendering "what this reads as on the other OS" names
    /// the other index.
    typealias AccessorThunkBranchSelection = [AccessorThunkIdentity: Int]

    /// Records what every accessor thunk met during a rewrite resolved to.
    ///
    /// A class rather than a value so the nested rewriters — one per opaque
    /// expansion level — all write into the same ledger. Keyed by the
    /// thunk: the same thunk reached through two records is one thunk with
    /// one candidate list.
    final class AccessorThunkCandidateLedger {
        private(set) var candidatesByThunk: OrderedDictionary<AccessorThunkIdentity, [ConditionalUnderlyingType]> = [:]

        /// Whether the rewrite met a thunk at all, read or not.
        var hasMetThunk: Bool { !candidatesByThunk.isEmpty }

        /// `candidates` is asked for once per thunk: telling them takes a
        /// rewrite of its own.
        func record(for thunk: AccessorThunkIdentity, _ candidates: () -> [ConditionalUnderlyingType]) {
            guard candidatesByThunk[thunk] == nil else { return }
            candidatesByThunk[thunk] = candidates()
        }
    }

    /// What one rewrite hands to the rewrites it starts: the nested ones of
    /// an expansion, and the one a loaded image's thunk goes on with in its
    /// file.
    struct OpaqueTypeRewriteState {
        var reportDegradation: OpaqueTypeDegradationReporter?
        /// How many expansions deep the rewrite is; see
        /// `OpaqueTypeRewriter.expandingNestedOpaqueTypes(in:)`.
        var expansionDepth = 0
        /// Which branch to take at each accessor thunk.
        var branchSelection: AccessorThunkBranchSelection = [:]
        /// Where the thunks met during the rewrite leave their candidates,
        /// when a caller asked for them.
        var candidateLedger: AccessorThunkCandidateLedger?
        /// Where the member projections made during the rewrite are recorded,
        /// when a caller asked for them.
        var projectionLedger: DependentMemberProjectionLedger?
    }

    /// Replaces kind-9 accessor-function references with the type the thunk
    /// yields.
    ///
    /// Records whether it actually replaced anything, because "the tree
    /// contains such a reference" and "the reference resolved" are different
    /// facts and only the second licenses taking the new path.
    ///
    /// Internal rather than private so its substitution contract can be unit
    /// tested with a stand-in resolver: reaching it through
    /// `resolveOpaqueType(in:)` needs a binary that carries an
    /// availability-conditional opaque type, which the fixture does not.
    final class AccessorFunctionReferenceRewriter<MachO: MachOSwiftSectionRepresentableWithCache>: Node.Rewriter {
        private let reader: AccessorThunkReferenceReader<MachO>
        private let ownerLayout: AccessorThunkOwnerLayout
        private let state: OpaqueTypeRewriteState

        private(set) var didResolveAnyReference = false

        /// Whether a branch put in place was expanded already; see
        /// ``AccessorThunkBranch/holdsExpansion``.
        private(set) var didTakeExpansion = false

        init(
            reader: AccessorThunkReferenceReader<MachO>,
            ownerLayout: AccessorThunkOwnerLayout = .unknown,
            state: OpaqueTypeRewriteState = OpaqueTypeRewriteState()
        ) {
            self.reader = reader
            self.ownerLayout = ownerLayout
            self.state = state
        }

        override func visit(_ node: Node) -> Node {
            guard node.isKind(of: .accessorFunctionReference),
                  let index: Int = node.index?.cast()
            else { return node }
            guard let reading = reader.reading(ofReferenceAt: index, ownerLayout: ownerLayout) else { return node }
            state.candidateLedger?.record(for: reading.thunk) { reader.candidates(of: reading) }
            // Index 0 is the branch for a system that passes the check; a caller
            // rendering the other branches selects one by index.
            guard let branch = reader.branch(
                at: state.branchSelection[reading.thunk] ?? 0,
                of: reading,
                ofReferenceAt: index,
                ownerLayout: ownerLayout,
                rewriteState: state
            ) else { return node }
            didResolveAnyReference = true
            if branch.holdsExpansion { didTakeExpansion = true }
            let typeNode = branch.typeNode
            // Unwrapped so the result composes where a type belongs — a
            // `.type` envelope nested inside a generic argument list renders
            // as an extra level.
            if typeNode.kind == .type, let firstChild = typeNode.firstChild { return firstChild.copy() }
            return typeNode.copy()
        }
    }

    private final class OpaqueTypeRewriter<MachO: MachOSwiftSectionRepresentableWithCache>: Node.Rewriter, OpaqueTypeRewriteLogging {
        /// How many times an expansion's own opaque types are expanded in turn.
        ///
        /// Bounded because the relation can cycle — an opaque type's underlying
        /// type may reach that opaque type again — and there is no cheap way to
        /// prove it does not. Eight covers the modifier chains measured in
        /// SwiftUI, where nesting is one layer per `.onChange` / `.task` link.
        static var maximumNestedExpansionDepth: Int { 8 }

        let machO: MachO

        let state: OpaqueTypeRewriteState

        init(machO: MachO, state: OpaqueTypeRewriteState) {
            self.machO = machO
            self.state = state
        }

        /// The state of a rewrite one nesting level further in.
        private var nestedState: OpaqueTypeRewriteState {
            var nestedState = state
            nestedState.expansionDepth += 1
            return nestedState
        }

        /// Replaces every kind-9 accessor-function reference in an opaque
        /// type's underlying type with the type the thunk actually yields, or
        /// answers `nil` when there is nothing to replace or nothing to
        /// replace it with.
        ///
        /// Returning `nil` rather than the unchanged node is what keeps this
        /// additive: the caller falls through to the pre-existing path, so a
        /// thunk shape the reader does not read renders byte-for-byte what it
        /// rendered before.
        ///
        /// The reference can sit anywhere in the tree, not just at its root:
        /// `SwiftUI.FeedbackGenerator.Body` carries one inside a
        /// `ModifiedContent<ModifiedContent<…>, _AppearanceActionModifier>`,
        /// which is why this is a rewrite rather than a root check.
        ///
        /// When a thunk is availability-conditional it has more than one
        /// answer and the **first** — the branch for a system that passes the
        /// version check, whichever system this is — is
        /// substituted here. The others are not lost: they are what
        /// ``AccessorThunkResolving`` vends to a host that wants to show them.
        private func resolvingAccessorFunctionReferences(in node: Node, ownerLayout: AccessorThunkOwnerLayout) -> UnderlyingTypeContent? {
            guard node.contains(Node.Kind.accessorFunctionReference) else { return nil }

            // The tree is an opaque type's underlying type, which
            // `expansion(of:forNode:)` demangles through the process for a
            // loaded image.
            let position: AccessorThunkReferencePosition = machO.asMachOImage == nil ? .imageOffset : .processAddress
            let rewriter = AccessorFunctionReferenceRewriter(
                reader: AccessorThunkReferenceReader(machO: machO, position: position),
                ownerLayout: ownerLayout,
                state: state
            )
            let rewritten = rewriter.rewrite(node.copy())
            guard rewriter.didResolveAnyReference else { return nil }
            // Unwrap the `.type` envelope the way the pre-existing path does,
            // so both feed the parameter substitution the same shape.
            let content = if rewritten.kind == .type, let firstChild = rewritten.firstChild { firstChild.copy() } else { rewritten }
            return UnderlyingTypeContent(node: content, holdsExpansion: rewriter.didTakeExpansion)
        }

        /// An opaque type's underlying type, ready for its parameters to be
        /// bound.
        private struct UnderlyingTypeContent {
            let node: Node
            /// Whether part of it was expanded already; see
            /// ``AccessorThunkBranch/holdsExpansion``.
            var holdsExpansion = false
        }

        /// The underlying type an opaque type expands to, or `nil` when the
        /// demangled tree has a shape this rewriter does not substitute.
        ///
        /// Three shapes are taken. A tree the thunk resolver rewrote comes
        /// back already unwrapped. A `.type` envelope sheds it, the way the
        /// pre-existing path always did. And a tree that still carries a
        /// kind-9 `accessorFunctionReference` — no resolver installed, or a
        /// thunk shape it does not read — is kept AS IS: it demangles bare,
        /// with no envelope, and answering `nil` here was what rendered
        /// `opaque type symbolic reference 0x…`, the descriptor's address with
        /// the surrounding `ModifiedContent<…>` chain and every generic
        /// argument thrown away. Kept, the reference prints as
        /// `accessor function at N` (the wording both printers already use for
        /// a kind-9 field record) inside an otherwise complete type.
        private func underlyingTypeContent(of underlyingTypeArgumentNode: Node, ownerLayout: AccessorThunkOwnerLayout) -> UnderlyingTypeContent? {
            if let resolved = resolvingAccessorFunctionReferences(in: underlyingTypeArgumentNode, ownerLayout: ownerLayout) {
                return resolved
            }
            if underlyingTypeArgumentNode.kind == .type, let firstChild = underlyingTypeArgumentNode.firstChild {
                return UnderlyingTypeContent(node: firstChild.copy())
            }
            if underlyingTypeArgumentNode.contains(Node.Kind.accessorFunctionReference) {
                return UnderlyingTypeContent(node: underlyingTypeArgumentNode.copy())
            }
            return nil
        }

        /// Expands opaque types that the substitution just brought in.
        ///
        /// `Node.Rewriter` walks bottom-up and never re-visits what `visit`
        /// returns, so an expansion whose underlying type mentions another
        /// `some` type stopped one layer short: the inner reference reached the
        /// reader as `opaque type symbolic reference 0x…`, a raw address where
        /// a type name belongs. Nested `some` is the norm rather than the
        /// exception — a SwiftUI `body` is one opaque type per modifier link.
        ///
        /// At the ceiling the innermost reference is left as it is, which is
        /// the same honest degradation an unresolvable descriptor already gets.
        ///
        /// `holdsExpansion` says that some were expanded before the
        /// substitution (``AccessorThunkBranch/holdsExpansion``): the rewrite
        /// that expands them afterwards also reduces the members the
        /// substitution made concrete, so it runs all the same.
        fileprivate func expandingNestedOpaqueTypes(in node: Node, holdsExpansion: Bool = false) -> Node {
            guard holdsExpansion || node.contains(Node.Kind.opaqueType) else { return node }
            guard state.expansionDepth < Self.maximumNestedExpansionDepth else {
                #log(.info, "opaque type expansion reached the nesting limit \(Self.maximumNestedExpansionDepth, privacy: .public) — leaving the innermost reference unexpanded")
                return node
            }
            return OpaqueTypeRewriter(machO: machO, state: nestedState).rewrite(node)
        }

        /// The opaque type an `opaqueType` node's first child refers to when
        /// the descriptor is in THIS image, by either spelling the demangler
        /// produces for it.
        ///
        /// **By pointer** (`opaqueTypeDescriptorSymbolicReference`): the
        /// node carries the descriptor's offset — or, whenever the reader reads
        /// through a `MachOImage` (`asMachOImage`, wrappers included), its
        /// absolute in-process pointer bit pattern, which
        /// `SymbolicDemangler` stashes in `Node.index` regardless of whether
        /// the descriptor lives in this image or a sibling loaded one
        /// (cross-image refs from `View.searchFieldStyle`-style helpers,
        /// weakly-linked descriptors), so the whole chain runs through
        /// `InProcessContext` via the pointer, matching the runtime's own
        /// `(ContextDescriptor *)demangleNode->getIndex()`. `MachOFile` keeps
        /// the file-offset semantic because it lives off-process.
        ///
        /// **By name** (`opaqueReturnTypeOf`): what the demangler builds when
        /// the reference is a *symbol* rather than a pointer — a standalone
        /// file's bind to an opaque descriptor another image exports. The
        /// symbol index keys every `…MQ` descriptor symbol of this image by
        /// the declaration it belongs to (the interface printer's `some`
        /// expansion uses the same lookup), so a name this image does carry
        /// resolves here; one it does not is ``foreignOpaqueType(referencedBy:)``'s.
        private func opaqueType(referencedBy reference: Node) throws -> ReadOpaqueType? {
            if reference.isKind(of: .opaqueTypeDescriptorSymbolicReference), let offset: Int = reference.index?.cast() {
                if machO.asMachOImage != nil, let absolutePointer = UnsafeRawPointer(bitPattern: offset) {
                    return try loadedOpaqueType(at: absolutePointer)
                }
                return try ReadOpaqueType(OpaqueType(descriptor: OpaqueTypeDescriptor.resolve(at: offset, in: machO.context), in: machO.context), in: machO.context)
            }
            if reference.isKind(of: .opaqueReturnTypeOf), let memberNode = reference.firstChild,
               let descriptorSymbol = SwiftSymbolIndexStore.shared.opaqueTypeDescriptorSymbol(for: memberNode, in: machO) {
                // By pointer here too: ``expansion(of:forNode:)`` reads what a
                // loaded descriptor holds through the process, where an offset
                // in the image would be taken for an address.
                if let machOImage = machO.asMachOImage {
                    return try loadedOpaqueType(at: machOImage.ptr.advanced(by: descriptorSymbol.offset))
                }
                return try ReadOpaqueType(OpaqueType(descriptor: OpaqueTypeDescriptor.resolve(at: descriptorSymbol.offset, in: machO.context), in: machO.context), in: machO.context)
            }
            return nil
        }

        private func loadedOpaqueType(at descriptorPointer: UnsafeRawPointer) throws -> ReadOpaqueType {
            let opaqueTypeDescriptor: OpaqueTypeDescriptor = try descriptorPointer.readWrapperElement()
            return try ReadOpaqueType(OpaqueType(descriptor: opaqueTypeDescriptor, in: .inProcess), in: .inProcess)
        }

        /// The opaque type a by-name reference names in ANOTHER image, and
        /// that image.
        ///
        /// A standalone file's associated-type witness may be built from a
        /// `some` result declared elsewhere: SwiftUI's `SidebarListBody
        /// .CollectionViewBody.Body` is `ModifiedContent<opaque(View.staticIf),
        /// …>`, and `View.staticIf` — module name `SwiftUI`, the same — lives in
        /// SwiftUICore. The mangled name references its descriptor through a
        /// GOT bind, a name, and `SymbolicDemangler` demangles that name into
        /// `opaqueReturnTypeOf(the declaration)`; inside a cache the same slot
        /// is a rebase to a concrete address the reader follows across images
        /// unaided, which is why the macOS caches never showed this shape.
        /// The descriptor symbol is remangled from the node (`…QOMQ`), located
        /// among the file's direct dependencies and the libraries they
        /// re-export (a macOS client links SwiftUI, whose `onChange`
        /// descriptors SwiftUICore exports), with the same search paths
        /// the accessor-thunk reader uses, and read in the image that exports
        /// it. Measured on iOS 26.5 simulator SwiftUI: 207 witnesses printed
        /// `<<opaque return type of …>>` in the dump for want of this — and the
        /// interface, whose `printOpaqueType` prints only the node's argument
        /// list, printed the conformer itself as the witness (`typealias Body
        /// = SidebarListBody.CollectionViewBody`), a real, wrong type.
        private func foreignOpaqueType(referencedBy reference: Node) throws -> (image: MachOFile, opaqueType: ReadOpaqueType)? {
            guard reference.isKind(of: .opaqueReturnTypeOf), let machOFile = machO.asMachOFile else { return nil }
            let descriptorSymbolNode = Node.create(kind: .global, children: [Node.create(kind: .opaqueTypeDescriptor, children: [reference.copy()])])
            let descriptorSymbolName = try mangleAsString(descriptorSymbolNode)
            let searchPaths = (AccessorThunkResolution.effectiveResolver as? DisassemblingAccessorThunkResolver)?.searchPaths
                ?? MachOThunkEnvironment.defaultSearchPaths(for: machOFile)
            guard let location = DependencyImageResolver.resolver(for: machOFile).location(ofExportedSymbol: descriptorSymbolName, searchPaths: searchPaths) else {
                #log(.info, "no search path located an image exporting \(descriptorSymbolName, privacy: .public)")
                return nil
            }
            let imageAddressSpace = ImageAddressSpace(of: location.image)
            guard let descriptorAddress = imageAddressSpace.address(forExportedSymbolOffset: location.exportedSymbolOffset),
                  let descriptorOffset = imageAddressSpace.offset(forAddress: descriptorAddress)
            else { return nil }
            let opaqueType = try OpaqueType(descriptor: OpaqueTypeDescriptor.resolve(at: descriptorOffset, in: location.image.context), in: location.image.context)
            return (image: location.image, opaqueType: ReadOpaqueType(opaqueType, in: location.image.context))
        }

        /// What `node` — an `opaqueType` reference — expands to given the
        /// opaque type it refers to, read in THIS rewriter's image: the
        /// underlying type at the node's ordinal, its kind-9 thunks resolved,
        /// the node's generic arguments substituted, nested opaque types
        /// expanded in turn. `nil` when the underlying type has no shape this
        /// rewriter substitutes.
        fileprivate func expansion(of readOpaqueType: ReadOpaqueType, forNode node: Node) -> Node? {
            let opaqueType = readOpaqueType.opaqueType
            // The ordinal — the opaque type's own position among the
            // `some` results of the declaration that produced it — is
            // what indexes the underlying-type array. Measured on a
            // fixture whose single declaration returns
            // `Pair<some P, some P>`: the descriptor carries four
            // entries, `[underlying 0, underlying 1, conformance 0,
            // conformance 1]` — every replacement type first, then the
            // conformances, which is the order IRGen writes the
            // underlying substitution map in and the order the
            // runtime's `_getOpaqueTypeMetadata` reads it back in.
            // Hardcoding 0 therefore rendered a declaration's second
            // `some` as its first, silently. Every opaque reference in
            // SwiftUI's and SwiftUICore's associated-type records
            // carries ordinal 0, so this is correctness for a shape
            // those two do not have and a client binary may.
            let ordinal: Int = node[safeChild: 1]?.index?.cast() ?? 0
            let allTypeList = Node.opaqueTypeGenericArgumentsByDepth(of: node, depthLayout: readOpaqueType.depthLayout)
            guard let underlyingTypeArgumentMangledName = opaqueType.underlyingTypeArgumentMangledNames[safe: ordinal] else { return nil }
            let underlyingTypeArgumentNode: Node?
            if machO.asMachOImage != nil {
                underlyingTypeArgumentNode = try? SymbolicDemangler.demangleType(for: underlyingTypeArgumentMangledName, in: .inProcess)
            } else {
                underlyingTypeArgumentNode = try? SymbolicDemangler.demangleType(for: underlyingTypeArgumentMangledName, in: machO.context)
            }
            // The thunk's argument buffer is the opaque
            // descriptor's generic arguments, so its generic
            // context is what names an argument the thunk reads.
            let ownerLayout = readOpaqueType.ownerLayout
            guard let underlyingTypeArgumentNode,
                  let content = underlyingTypeContent(of: underlyingTypeArgumentNode, ownerLayout: ownerLayout)
            else { return nil }
            let substituted = OpaqueTypeGenericParameterRewriter(machO: machO, typeList: allTypeList).rewrite(content.node)
            return expandingNestedOpaqueTypes(in: substituted, holdsExpansion: content.holdsExpansion)
        }

        /// Whether `baseTypeNode` is a nominal type a projection can start
        /// from — the cheap test that keeps every `A.Element` of a generic
        /// witness from building an image universe for nothing.
        private static func isConcreteNominal(_ baseTypeNode: Node) -> Bool {
            let content = baseTypeNode.isKind(of: .type) ? baseTypeNode.firstChild : baseTypeNode
            guard let content else { return false }
            switch content.kind {
            case .structure, .enum, .class, .boundGenericStructure, .boundGenericEnum, .boundGenericClass:
                return true
            default:
                return false
            }
        }

        /// A member of an expanded opaque archetype — `dependentMemberType`
        /// whose base the expansion just made concrete — projected through
        /// the base's conformance record to the type the member stands for
        /// (the generics book's "Map type parameter into opaque generic
        /// environment", step 3, read from `__swift5_assocty`), with the
        /// witness's own opaque references, thunks and members resolved in
        /// turn in the image the record came from. `nil` when the base is
        /// not concrete, no record answers, or the nesting ceiling is hit,
        /// leaving the member as it is (`IndexingIterator<[Int]>.Element`):
        /// valid Swift, just not reduced.
        private func projectedMember(_ node: Node) -> Node? {
            guard let baseTypeNode = node.firstChild, Self.isConcreteNominal(baseTypeNode),
                  let associatedTypeReference = node[safeChild: 1]
            else { return nil }
            guard let projection = DependentMemberProjection.project(base: baseTypeNode, associatedTypeReference: associatedTypeReference, in: machO) else { return nil }
            guard state.expansionDepth < Self.maximumNestedExpansionDepth else {
                #log(.info, "member projection reached the nesting limit \(Self.maximumNestedExpansionDepth, privacy: .public) — leaving the innermost member unprojected")
                return nil
            }
            state.projectionLedger?.record(ProjectedDependentMember(
                originNode: node,
                witnessNode: projection.witnessNode,
                conformingQualifiedName: projection.conformingQualifiedName,
                protocolQualifiedName: projection.protocolQualifiedName
            ))
            // The witness is that image's tree: its references are resolved
            // there, one nesting level down.
            let rewritten = rewriteOneLevelDown(projection.witnessNode, in: projection.image)
            // Unwrapped so the result composes where a type belongs, the
            // way `expansion(of:forNode:)`'s does.
            if rewritten.kind == .type, let content = rewritten.firstChild { return content }
            return rewritten
        }

        /// `node` rewritten one nesting level down by a rewriter over `image`,
        /// whatever reader type `image` is — passing the projection's
        /// existential opens it (SE-0352).
        private func rewriteOneLevelDown<Image: MachOSwiftSectionRepresentableWithCache>(_ node: Node, in image: Image) -> Node {
            OpaqueTypeRewriter<Image>(machO: image, state: nestedState).rewrite(node)
        }

        override func visit(_ node: Node) -> Node {
            if node.isKind(of: .dependentMemberType), let projected = projectedMember(node) {
                return projected
            }
            do {
                if node.isKind(of: .opaqueType), let firstChild = node.firstChild {
                    if let opaqueType = try opaqueType(referencedBy: firstChild),
                       let expanded = expansion(of: opaqueType, forNode: node) {
                        return expanded
                    }
                    // A descriptor another image exports is read — and its
                    // underlying type demangled, its thunks resolved, its own
                    // nested opaque types expanded — in THAT image: every
                    // relative pointer and symbolic reference in it is that
                    // image's. The generic arguments substituted into the
                    // result are this node's, plain trees either way.
                    if let foreign = try foreignOpaqueType(referencedBy: firstChild) {
                        let foreignRewriter = OpaqueTypeRewriter<MachOFile>(machO: foreign.image, state: state)
                        if let expanded = foreignRewriter.expansion(of: foreign.opaqueType, forNode: node) {
                            return expanded
                        }
                    }
                }
            } catch {
                // Never stdout: it carries the generated Swift, so a diagnostic
                // written there corrupts any piped or redirected interface
                // (issue #102). Never a raising `FileHandle` write either — this
                // runs per node inside a rewrite loop, and that overload aborts
                // the host process on a closed or broken stream.
                //
                // The un-rewritten node is returned regardless, so an
                // unresolvable opaque type degrades to its own printing rather
                // than failing the declaration.
                if let reportDegradation = state.reportDegradation {
                    reportDegradation(error)
                } else {
                    #log(.error, "opaque type rewrite failed: \(String(describing: error), privacy: .public)")
                }
            }
            return node
        }
    }

    /// Records every member projection a rewrite made — a class so the
    /// nested rewriters, one per expansion level and one per projected
    /// witness, all write into the same ledger, in the order the hops were
    /// taken.
    final class DependentMemberProjectionLedger {
        private(set) var projections: [ProjectedDependentMember] = []

        func record(_ projection: ProjectedDependentMember) {
            projections.append(projection)
        }
    }

    /// Expands every opaque reference the image can answer for, projects
    /// members of what it expanded, and spells whatever is left the way
    /// `spelling` says.
    package func resolveOpaqueType(
        in machO: some MachOSwiftSectionRepresentableWithCache,
        spelling: OpaqueReferenceSpelling = .textualInterface,
        reportingDegradationTo reportDegradation: OpaqueTypeDegradationReporter? = nil
    ) throws -> Node {
        resolveOpaqueType(in: machO, spelling: spelling, rewriteState: OpaqueTypeRewriteState(reportDegradation: reportDegradation))
    }

    /// The same, leaving what the rewrite met in the ledgers of `rewriteState`.
    func resolveOpaqueType(
        in machO: some MachOSwiftSectionRepresentableWithCache,
        spelling: OpaqueReferenceSpelling,
        rewriteState: OpaqueTypeRewriteState
    ) -> Node {
        OpaqueTypeRewriter(machO: machO, state: rewriteState)
            .rewrite(self)
            .spellingUnexpandedOpaqueReferences(as: spelling, in: machO)
    }

    /// The tree with its opaque types expanded in `machOFile`, the file its
    /// references count offsets of. One that cannot be expanded stays as it
    /// is, not respelled.
    func expandingNestedOpaqueTypes(in machOFile: MachOFile, rewriteState: OpaqueTypeRewriteState) -> Node {
        OpaqueTypeRewriter(machO: machOFile, state: rewriteState).expandingNestedOpaqueTypes(in: self)
    }

    /// Replaces the kind-9 accessor-function references a *field record's*
    /// type carries with the types their thunks yield — through
    /// ``AccessorThunkResolution/effectiveResolver``, a loaded image's in the
    /// file it was loaded from — with `ownerLayout` describing the generic
    /// parameters of the type the field belongs to (the thunk's argument
    /// buffer is that type's generic arguments). Answers `self` unchanged
    /// when there is nothing to replace, or nothing to replace it with.
    ///
    /// The opaque-type path reaches the same rewriter through
    /// ``resolveOpaqueType(in:reportingDegradationTo:)``; this is the entry
    /// for a type that is not behind an opaque descriptor at all.
    package func resolvingAccessorFunctionReferences(
        in machO: some MachOSwiftSectionRepresentableWithCache,
        ownerLayout: AccessorThunkOwnerLayout
    ) -> Node {
        guard contains(Node.Kind.accessorFunctionReference) else { return self }
        // A field record's type is read through the image's own context.
        let rewriter = AccessorFunctionReferenceRewriter(reader: AccessorThunkReferenceReader(machO: machO, position: .imageOffset), ownerLayout: ownerLayout)
        let rewritten = rewriter.rewrite(copy())
        return rewriter.didResolveAnyReference ? rewritten : self
    }

    /// One branch of an availability-conditional accessor thunk, in place:
    /// the thunk's own answer, and the whole tree with that answer
    /// substituted.
    package struct ResolvedConditionalCandidate {
        package let availability: PlatformAvailabilityCondition?
        package let candidateTypeNode: Node
        package let substitutedNode: Node
    }

    /// One hop of projecting a member of an expanded opaque archetype
    /// (`IndexingIterator<[Int]>.Element`) through the conformance's
    /// type-witness record to the type it stands for (`[Int].Element`, then
    /// `Int` on the next hop) — the generics book's "Map type parameter into
    /// opaque generic environment", step 3, done offline from
    /// `__swift5_assocty`.
    package struct ProjectedDependentMember {
        /// The `dependentMemberType` as it stood before the hop, its base
        /// already concrete.
        package let originNode: Node
        /// What the witness record says the member is, with the base's
        /// generic arguments substituted and its own opaque references
        /// expanded.
        package let witnessNode: Node
        /// The conformance whose record answered, `Swift.IndexingIterator`
        /// for `Swift.IteratorProtocol`.
        package let conformingQualifiedName: String
        package let protocolQualifiedName: String

        package init(originNode: Node, witnessNode: Node, conformingQualifiedName: String, protocolQualifiedName: String) {
            self.originNode = originNode
            self.witnessNode = witnessNode
            self.conformingQualifiedName = conformingQualifiedName
            self.protocolQualifiedName = protocolQualifiedName
        }
    }

    /// What ``resolveOpaqueType(in:spelling:reportingDegradationTo:)``
    /// produces, plus every branch of every availability-conditional accessor
    /// thunk the resolution met and every member projection it made.
    package struct OpaqueTypeResolution {
        /// The tree with the first branch taken at every thunk, the one for a
        /// system that passes its version check —
        /// byte-identical to `resolveOpaqueType(in:)`'s answer.
        package let node: Node
        /// Empty when no thunk was met, or none could be read.
        package let conditionalCandidates: [ResolvedConditionalCandidate]
        /// Every projection hop, in the order they were made; empty when no
        /// member of an expanded archetype was met or none could be projected.
        package let projectedMembers: [ProjectedDependentMember]
        /// Whether a thunk decides any of the tree, read or not.
        package let hasMetAccessorThunk: Bool

        package init(node: Node, conditionalCandidates: [ResolvedConditionalCandidate], projectedMembers: [ProjectedDependentMember] = [], hasMetAccessorThunk: Bool = false) {
            self.node = node
            self.conditionalCandidates = conditionalCandidates
            self.projectedMembers = projectedMembers
            self.hasMetAccessorThunk = hasMetAccessorThunk
        }
    }

    /// Resolves opaque types like ``resolveOpaqueType(in:spelling:reportingDegradationTo:)``
    /// and also reports every branch an availability-conditional accessor
    /// thunk offered.
    ///
    /// The other branches are rendered by running the same rewrite again with
    /// that branch selected at that one thunk — one rerun per non-default
    /// branch, so a witness with one two-way thunk (every case measured in
    /// SwiftUI) costs one extra pass, and there is never a cross product.
    package func resolveOpaqueTypeCollectingConditionalCandidates(
        in machO: some MachOSwiftSectionRepresentableWithCache,
        spelling: OpaqueReferenceSpelling = .textualInterface,
        reportingDegradationTo reportDegradation: OpaqueTypeDegradationReporter? = nil
    ) -> OpaqueTypeResolution {
        let candidateLedger = AccessorThunkCandidateLedger()
        let projectionLedger = DependentMemberProjectionLedger()
        let node = resolveOpaqueType(in: machO, spelling: spelling, rewriteState: OpaqueTypeRewriteState(reportDegradation: reportDegradation, candidateLedger: candidateLedger, projectionLedger: projectionLedger))

        var conditionalCandidates: [ResolvedConditionalCandidate] = []
        for (thunk, thunkCandidates) in candidateLedger.candidatesByThunk {
            for (branchIndex, candidate) in thunkCandidates.enumerated() {
                let substitutedNode = branchIndex == 0
                    ? node
                    : resolveOpaqueType(in: machO, spelling: spelling, rewriteState: OpaqueTypeRewriteState(reportDegradation: reportDegradation, branchSelection: [thunk: branchIndex]))
                conditionalCandidates.append(ResolvedConditionalCandidate(
                    availability: candidate.availability,
                    candidateTypeNode: candidate.typeNode,
                    substitutedNode: substitutedNode
                ))
            }
        }
        return OpaqueTypeResolution(node: node, conditionalCandidates: conditionalCandidates, projectedMembers: projectionLedger.projections, hasMetAccessorThunk: candidateLedger.hasMetThunk)
    }
}

/// An opaque type descriptor read in some context, with the layout
/// of its generic arguments as an accessor thunk inside it reads
/// them. The layout's depths come from the descriptor's parent chain,
/// which must be walked in the context the descriptor was read in —
/// an in-process absolute address and an image offset are not
/// interchangeable — so it is computed where the descriptor is read.
fileprivate struct ReadOpaqueType {
    let opaqueType: OpaqueType
    let ownerLayout: AccessorThunkOwnerLayout
    /// How the descriptor's parameters split into depths: what regroups the
    /// argument lists of a reference to it (`opaqueTypeGenericArgumentsByDepth`).
    /// `nil` for a descriptor with no generic context, or one whose depths
    /// cannot be told (`GenericParameterDepthLayout.make(forOpaqueType:genericContext:in:)`),
    /// which leaves the lists keyed by position.
    let depthLayout: GenericParameterDepthLayout?

    init(_ opaqueType: OpaqueType, in context: some ReadingContext) {
        self.opaqueType = opaqueType
        if let genericContext = opaqueType.genericContext {
            let depthLayout = GenericParameterDepthLayout.make(forOpaqueType: opaqueType.descriptor, genericContext: genericContext, in: context)
            self.ownerLayout = depthLayout.map { AccessorThunkOwnerLayout(genericContext: genericContext, depthLayout: $0) }
                ?? AccessorThunkOwnerLayout(genericContext: genericContext)
            self.depthLayout = depthLayout
        } else {
            self.ownerLayout = AccessorThunkOwnerLayout(genericContext: nil as GenericContext?)
            self.depthLayout = nil
        }
    }
}
