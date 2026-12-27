import Demangling
import MachOSwiftSection
@_spi(Internals) import SwiftSymbols

extension TypeDefinition {
    /// Builds every symbol-backed member of this type — the six member
    /// categories plus the two `deinit` symbols — from the image's symbol
    /// index, joining each to its dispatch facts through `dispatchLookups`.
    ///
    /// A class's vtable member the image has no implementation symbol for is
    /// built from the symbol its method descriptor's `Tq` stands in for
    /// (`ClassDispatchLookups.supplementing(_:in:)`, evolution proposal
    /// `interface-descriptor-only-vtable-members`): a library-evolution image
    /// exports only the `Tj` / `Tq` forms of a public class method, so with
    /// the local symbols stripped — AppKit in the OS dyld shared cache, or any
    /// binary run through `strip -x` — those members had nothing else to be
    /// built from and went missing.
    ///
    /// After those, a member none of the symbols declares is built from the
    /// entry point an optimized image kept of it
    /// (`StandInMemberSymbolBuilder.TypeMembers`, evolution proposal
    /// `thunk-only-objc-members`): an initializer from its initializing entry
    /// point when the allocating one was inlined away, an `@objc` member from
    /// its Objective-C thunk when its Swift body was inlined into the thunk.
    ///
    /// Returns the accessor groups that were suppressed because they are a
    /// stored property's, one of `fields`: those carry dispatch facts the field
    /// still needs, and `foldStoredPropertyAccessors(_:into:)` folds them back
    /// on. Every other product is assigned onto the definition in place.
    ///
    /// Without `hasMemberSymbols` the definition is a specialization, whose
    /// name no symbol declares members of: only what the class's vtable gives
    /// is left to build from.
    func indexMembers(
        fields: [FieldDefinition],
        dispatchLookups: ClassDispatchLookups,
        hasMemberSymbols: Bool,
        symbolIndexStore: SwiftSymbolIndexStore,
        in machO: some MachOSwiftSectionRepresentableWithCache
    ) -> [String: [Accessor]] {
        let name = typeName.name
        let node = typeName.node
        let standIns = hasMemberSymbols ? StandInMemberSymbolBuilder.TypeMembers(typeName: name, typeNode: node, symbolIndexStore: symbolIndexStore, in: machO) : nil

        /// The type's own symbols of `kinds`, looked up by name AND node: a
        /// name-only lookup hands a same-named private sibling's members to
        /// this type (issue #115's family).
        func memberSymbols(of kinds: SwiftSymbolIndexStore.MemberKind...) -> [DemangledSymbol] {
            guard hasMemberSymbols else { return [] }
            return kinds.flatMap { symbolIndexStore.memberSymbols(of: $0, for: name, node: node, in: machO) }
        }

        /// The builder input of `category`: the real symbols, then the
        /// vtable slots' stand-ins, then the optimized-away entry points'.
        func builderInput(_ realSymbols: [DemangledSymbol], in category: MemberCategory) -> [DemangledSymbol] {
            let symbols = dispatchLookups.supplementing(realSymbols, in: category)
            return standIns?.supplementing(symbols, in: category) ?? symbols
        }

        allocators = MemberDefinitionBuilder.allocators(
            for: builderInput(memberSymbols(of: .allocator(inExtension: false)), in: .allocators).mapToAnnotatedSymbols(),
            dispatchLookups: dispatchLookups
        )

        // See the property doc comments for the role each symbol plays.
        // The deallocator drives whether `deinit` is printed at all; the
        // destructor (only present on classes) is exposed as an extra
        // address comment.
        deallocatorSymbol = memberSymbols(of: .deallocator).first?.detachedFromSharedTable()
        destructorSymbol = memberSymbols(of: .destructor).first?.detachedFromSharedTable()

        // An enum's fields are its cases, which have no accessors: a property
        // that shares a case's name (`case title`, `var title`) is its own.
        let storedProperties = typeName.kind == .enum ? [] : fields
        let variablesProduct = MemberDefinitionBuilder.variablesProduct(
            for: builderInput(memberSymbols(of: .variable(inExtension: false, isStatic: false, isStorage: false)), in: .variables).mapToAnnotatedSymbols(),
            storedIn: storedProperties,
            dispatchLookups: dispatchLookups,
            isGlobalOrStatic: false
        )
        variables = variablesProduct.variables

        staticVariables = MemberDefinitionBuilder.variables(
            for: builderInput(
                memberSymbols(
                    of: .variable(inExtension: false, isStatic: true, isStorage: false),
                    .variable(inExtension: false, isStatic: true, isStorage: true)
                ),
                in: .staticVariables
            ).mapToAnnotatedSymbols(),
            dispatchLookups: dispatchLookups,
            isGlobalOrStatic: true
        )

        functions = MemberDefinitionBuilder.functions(
            for: builderInput(memberSymbols(of: .function(inExtension: false, isStatic: false)), in: .functions).mapToAnnotatedSymbols(),
            dispatchLookups: dispatchLookups,
            isGlobalOrStatic: false
        )

        staticFunctions = MemberDefinitionBuilder.functions(
            for: builderInput(memberSymbols(of: .function(inExtension: false, isStatic: true)), in: .staticFunctions).mapToAnnotatedSymbols(),
            dispatchLookups: dispatchLookups,
            isGlobalOrStatic: true
        )

        subscripts = MemberDefinitionBuilder.subscripts(
            for: builderInput(memberSymbols(of: .subscript(inExtension: false, isStatic: false)), in: .subscripts).mapToAnnotatedSymbols(),
            dispatchLookups: dispatchLookups,
            isStatic: false
        )

        staticSubscripts = MemberDefinitionBuilder.subscripts(
            for: builderInput(memberSymbols(of: .subscript(inExtension: false, isStatic: true)), in: .staticSubscripts).mapToAnnotatedSymbols(),
            dispatchLookups: dispatchLookups,
            isStatic: true
        )

        return variablesProduct.storedPropertyAccessorsByFieldName
    }
}
