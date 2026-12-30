/// Gives the symbols of a Swift 3.0 to 4.0 image the names Swift 5 has for
/// what they stand for.
///
/// Changes none yet.
struct OldManglingNormalizer {
    let mangling: Swift3Mangling

    /// Renames the symbols and exports of `symbolTable`, which have the
    /// addresses of the new records already.
    func renameSymbols(in symbolTable: inout SymbolTableRewriter) {}
}
