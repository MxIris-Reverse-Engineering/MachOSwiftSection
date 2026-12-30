extension String {
    /// The name of a symbol in a file, as the demangler reads it.
    ///
    /// Every symbol has an underscore in front there. The prefixes since Swift
    /// 4.2 count it, `_$S` and `_$s`; those before do not, `_T` and `_T0`, and a
    /// file with metadata of the time has and is bound to `__T…`.
    var demanglableSymbolName: String {
        hasPrefix("__T") ? String(dropFirst()) : self
    }
}
