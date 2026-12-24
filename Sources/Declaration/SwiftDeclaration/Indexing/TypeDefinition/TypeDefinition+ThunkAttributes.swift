import Demangling
import MachOSwiftSection
@_spi(Internals) import SwiftSymbols

extension TypeDefinition {
    /// Cross-references `@objc` / `@nonobjc` thunk attribute members (pre-extracted
    /// and bucketed by parent type name inside `SwiftSymbolIndexStore`) with the
    /// already-built member definitions of this type, appending the matching
    /// attribute to each affected member. The matching itself lives in
    /// `ThunkAttributeMatcher`, shared with `ExtensionDefinition`.
    func applyThunkAttributes(
        symbolIndexStore: SwiftSymbolIndexStore,
        typeName: String,
        typeNode: NodeReference,
        in machO: some MachORepresentableWithCache
    ) {
        ThunkAttributeMatcher.applyThunkAttributes(
            symbolIndexStore: symbolIndexStore,
            typeName: typeName,
            typeNode: typeNode,
            in: machO,
            functions: &functions,
            variables: &variables,
            staticFunctions: &staticFunctions,
            staticVariables: &staticVariables,
            allocators: &allocators
        )
    }

    /// `@objc` on each stored property one of whose accessors has an `@objc`
    /// thunk. A class's only: no other type's property can be `@objc`.
    func applyObjCThunkAttributes(
        to fields: inout [FieldDefinition],
        symbolIndexStore: SwiftSymbolIndexStore,
        in machO: some MachORepresentableWithCache
    ) {
        guard typeName.kind == .class else { return }
        for (_, attribute, mangledSuffix) in ThunkAttributeMatcher.thunkKindsAndAttributes where attribute == .objc {
            ThunkAttributeMatcher.apply(attribute, toFieldsWithThunkSuffix: mangledSuffix, in: &fields, symbolIndexStore: symbolIndexStore, in: machO)
        }
    }

    func applyAttributeToFunction(name: String, attribute: SwiftAttribute, in definitions: inout [FunctionDefinition]) {
        ThunkAttributeMatcher.apply(attribute, toFunctionNamed: name, in: &definitions)
    }

    func applyAttributeToVariable(name: String, attribute: SwiftAttribute, in definitions: inout [VariableDefinition]) {
        ThunkAttributeMatcher.apply(attribute, toVariableNamed: name, in: &definitions)
    }
}
