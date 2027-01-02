import Demangling
import MachOSwiftSection
@_spi(Internals) import SwiftSymbols

extension TypeDefinition {
    /// `final` recovery (evolution proposal 0006) — the mirror image of the
    /// `class`/`static` recovery documented in ClassMemberKeywordRecovery.md:
    /// a class member with no vtable method descriptor has no dynamic
    /// dispatch entry, which is exactly what declaring it `final` compiles
    /// to. The exclusions keep the honest side of the ledger: a member
    /// whose accessor symbols never joined stays unmarked (absence of
    /// evidence is not `final`), and an `@objc` member without a descriptor
    /// dispatches through the ObjC runtime (`@objc dynamic`) — overridable,
    /// so never `final`. Nor is a member marked that may be an override and is
    /// not proven to be one (`isPossibleOverride`).
    ///
    /// Only a caller holding `ClassDispatchLookups.canRecoverFinalMembers`
    /// may run this: in a file from before Swift 5.0 a member without a
    /// descriptor may as well be an override. Its position in `index(in:)` is
    /// load-bearing twice over: after `applyThunkAttributes` and
    /// `applyObjCMembers` (which supply the `@objc` evidence, for the stored
    /// properties too) and before `orderedMembers` is built (which copies the
    /// member values).
    func recoverFinalMembers(
        fields: inout [FieldDefinition],
        symbolIndexStore: SwiftSymbolIndexStore,
        in machO: some MachOSwiftSectionRepresentableWithCache
    ) {
        let name = typeName.name
        let node = typeName.node
        // Fourth gate — `Tq` method-descriptor SYMBOLS as negative
        // evidence: they are per-member data symbols at unique addresses,
        // immune to the identical-code-folding that defeats the
        // descriptor→implementation-symbol join (SourceEditor folds 1128
        // empty implementations onto one address, where the join cannot
        // pair descriptors with members and every folded member would
        // read as `final`). A member name with a `Tq` symbol provably has
        // a vtable entry — never `final`, even when the join missed it.
        //
        // One set per kind: a method and a property may share a name
        // (`queue` and `queue(for:)`), and the slot of one says nothing of
        // the other. Reading each kind for its own entity also keeps a member
        // of a function-local type from being filed under that function.
        //
        // Node-matched, like `applyThunkAttributes`: this gate SUPPRESSES
        // `final`, and a same-named private sibling's `Tq` descriptor under
        // the stripped name would read as this type's vtable evidence (issue
        // #115's family).
        func descriptorSymbols(of kind: SwiftSymbolIndexStore.MemberKind) -> [DemangledSymbol] {
            symbolIndexStore.methodDescriptorMemberSymbols(of: kind, for: name, node: node, in: machO)
        }
        let functionNamesWithDescriptorSymbol = Set(descriptorSymbols(of: .function(inExtension: false, isStatic: false)).compactMap { $0.demangledNode.first(of: .function)?.identifier })
        let variableNamesWithDescriptorSymbol = Set(descriptorSymbols(of: .variable(inExtension: false, isStatic: false, isStorage: false)).compactMap { $0.demangledNode.first(of: .variable)?.identifier })
        // Overloaded subscripts share one name, so they key on the subscript
        // subtree — the same extraction `MemberDefinitionBuilder.subscripts`
        // groups accessors by.
        let subscriptNodeKeysWithDescriptorSymbol = Set(descriptorSymbols(of: .subscript(inExtension: false, isStatic: false)).compactMap { $0.demangledNode.first(of: .subscript).map { StructuralNodeReferenceKey($0) } })
        for index in functions.indices where functions[index].methodDescriptor == nil && !functions[index].isPossibleOverride && !functions[index].attributes.contains(.objc) && !functionNamesWithDescriptorSymbol.contains(functions[index].name) {
            functions[index].isFinal = true
        }
        for index in variables.indices where variables[index].hasDispatchableAccessorSymbol && !variables[index].hasVTableAccessor && !variables[index].isPossibleOverride && !variables[index].attributes.contains(.objc) && !variableNamesWithDescriptorSymbol.contains(variables[index].name) {
            variables[index].isFinal = true
        }
        for index in subscripts.indices where !subscripts[index].accessors.isEmpty && !subscripts[index].hasVTableAccessor && !subscripts[index].isPossibleOverride && !subscripts[index].attributes.contains(.objc) {
            let subscriptNodeKey = subscripts[index].node.first(of: .subscript).map { StructuralNodeReferenceKey($0) }
            if let subscriptNodeKey, subscriptNodeKeysWithDescriptorSymbol.contains(subscriptNodeKey) { continue }
            subscripts[index].isFinal = true
        }
        // Stored `let`s are not overridable to begin with, so `final` on
        // them is pure noise — only stored `var`s (field records carrying
        // the IsVar flag) participate.
        for index in fields.indices where fields[index].flags.contains(.isVariable) && fields[index].hasDispatchableAccessorSymbol && !fields[index].hasVTableAccessor && !fields[index].attributes.contains(.objc) && !variableNamesWithDescriptorSymbol.contains(fields[index].name) {
            fields[index].isFinal = true
        }
    }
}

extension AccessorRepresentable {
    /// Whether one of the member's accessors that a vtable could hold has a
    /// symbol — the evidence `final` recovery needs. A SE-0400 init accessor
    /// is never dispatched, so it testifies to nothing: on its own it would
    /// mark a class's stored property `final` — the function SwiftUICore
    /// keeps under a stored property's init accessor name is one (evolution
    /// proposal `init-accessor-recovery`).
    fileprivate var hasDispatchableAccessorSymbol: Bool {
        accessors.contains { $0.kind != .initAccessor }
    }
}
