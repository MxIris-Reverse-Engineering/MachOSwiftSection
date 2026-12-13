/// How a Swift name is spelled where the analysis prints one:
/// ``CodeFunction/Name/displayName(swiftSymbols:)``,
/// ``UnnamedFunctionContext/summary(swiftSymbols:)`` and the annotated
/// disassembly's text (`FunctionDisassembly.annotatedText(swiftSymbols:style:context:)`,
/// in `AnnotatedDisassembly`).
public enum SwiftSymbolSpelling: Sendable, Hashable {
    /// `Calculator.Engine.reset()`: demangled with `DemangleOptions.simplified`
    /// plus module names — but not the standard library's, so `Int`, not
    /// `Swift.Int`. Argument types are left out; an async function's
    /// partial functions say which they are.
    case demangled
    /// `$s10Calculator6EngineC5resetyyF`, as the symbol table spells it.
    case mangled
}
