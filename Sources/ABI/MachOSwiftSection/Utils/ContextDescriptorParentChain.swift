/// How far up a context descriptor's parents a reader walks.
///
/// A chain the compiler emits is a few contexts deep — the module, the
/// enclosing types and extensions, the anonymous contexts of the functions
/// declaring local types — and the demangler stops at 50 of its own. Only a
/// malformed binary has a longer one: a parent pointer leading back into the
/// chain, which a walk with no bound followed for ever, appending as it went
/// (2026-11-29 codebase audit, finding 6). A walk that reaches this many
/// parents stops and treats the descriptor as unreadable.
package enum ContextDescriptorParentChain {
    package static let maximumLength = 256
}
