#if os(macOS)

extension Swift3Assembly {
    /// Something with an address at `symbol`, which is given without the
    /// underscore that begins it: a function nobody calls.
    package static func function(_ symbol: String, isExported: Bool = false) -> String {
        """
        \(isExported ? ".globl \"_\(symbol)\"" : "")
        "_\(symbol)":
        .byte 0xC3
        .p2align 2
        """
    }
}

#endif
