@_spi(Internals) import Demangling
import FoundationToolbox

/// Gives the symbols of a Swift 3.0 to 4.0 image the names Swift 5 has for
/// what they stand for.
///
/// Symbols are all there is to tell the members of a type by, and what readers
/// compare two versions of an image by, so a member has to have one name in
/// both. A name that has no spelling in Swift 5 stays as it is.
@Loggable(.private, subsystem: "com.machoswiftsection.legacy-swift-metadata", category: "OldManglingNormalizer")
struct OldManglingNormalizer {
    /// What the old names begin with in a file, `__T0` as well as `__T`.
    private static let symbolPrefix = "__T"
    /// The name of a class or protocol for the Objective-C runtime, which is
    /// the same in Swift 5.
    private static let runtimeNamePrefix = "__Tt"

    let mangling: Swift3Mangling

    /// Renames the symbols and exports of `symbolTable`, which have the
    /// addresses of the new records already.
    ///
    /// How many keep their names is logged, and is no skipped record: nearly
    /// all of these are helpers of the compiler's, which declare nothing.
    func renameSymbols(in symbolTable: inout SymbolTableRewriter) {
        let imagePath = symbolTable.imagePath
        symbolTable.rename(definitionsWithPrefix: Self.symbolPrefix) { names in
            // One change of threads for all of them, where one is needed.
            let currentNames = StackSafeExecutor.withLargeStack {
                names.reduce(into: [String: String]()) { currentNames, name in
                    currentNames[name] = currentName(ofSymbol: name)
                }
            }
            if currentNames.count < names.count {
                #log(.info, "\(names.count - currentNames.count, privacy: .public) of the \(names.count, privacy: .public) Swift symbols of \(imagePath, privacy: .public) keep their old names, which have no spelling in Swift 5")
            }
            return currentNames
        }
    }

    /// The name in Swift 5 of the symbol called `symbolName` in a file, or
    /// `nil` for one without a spelling that is read as the same thing again.
    func currentName(ofSymbol symbolName: String) -> String? {
        guard symbolName.hasPrefix(Self.symbolPrefix), !symbolName.hasPrefix(Self.runtimeNamePrefix), Swift3Mangling.isPlain(symbolName),
              let node = try? mangling.node(mangledAs: String(symbolName.dropFirst())),
              let currentName = try? mangleAsString(node), Swift3Mangling.isPlain(currentName),
              let currentNode = try? demangleAsNodeTransient(currentName), currentNode == node
        else { return nil }
        return currentName
    }
}
