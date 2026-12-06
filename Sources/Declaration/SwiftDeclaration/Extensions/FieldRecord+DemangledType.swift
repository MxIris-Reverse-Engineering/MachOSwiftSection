@_spi(Internals) import Demangling
import MachOSwiftSection
@_spi(Internals) import SwiftSymbols
@_spi(Internals) import SwiftInspection
import Semantic
import SwiftDeclarationRendering
extension FieldRecord {
    /// The record's type, or — for an enum case without a payload, whose
    /// record carries an empty type name — a `.suffix` of nothing.
    ///
    /// An empty name is not a type mangling, and the demangler rejects it as
    /// upstream's does. The `.suffix` is what it answered before it did: the
    /// ABI snapshot spells a case's payload key from this node
    /// (`tag:0| with unmangled suffix ""`), and a persisted baseline carries
    /// that spelling.
    package func demangledTypeNode(in context: some ReadingContext) throws -> Node {
        let mangledTypeName = try mangledTypeName(in: context)
        guard !mangledTypeName.isEmpty else {
            return .createTransient(kind: .suffix, text: "")
        }
        return try SymbolicDemangler.demangleType(for: mangledTypeName, in: context)
    }

    package func demangledTypeName(in context: some ReadingContext) throws -> SemanticString {
        try demangledTypeNode(in: context).printSemantic(using: .interfaceTypeBuilderOnly)
    }
}
