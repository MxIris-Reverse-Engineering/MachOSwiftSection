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

    private struct NewNames: Sendable {
        var namesByOldName: [String: String] = [:]
        /// How many of them say more of an extension than Swift 5 does.
        var wholeExtensionSignatureCount = 0
    }

    /// Renames the symbols and exports of `symbolTable`, which have the
    /// addresses of the new records already.
    ///
    /// How many keep their names is logged, and is no skipped record: nearly
    /// all of these are helpers of the compiler's, which declare nothing.
    func renameSymbols(in symbolTable: inout SymbolTableRewriter) {
        let imagePath = symbolTable.imagePath
        symbolTable.rename(definitionsWithPrefix: Self.symbolPrefix) { names in
            // One change of threads for all of them, where one is needed.
            let newNames = StackSafeExecutor.withLargeStack {
                names.reduce(into: NewNames()) { newNames, name in
                    guard let respelledSymbol = respelling(ofSymbol: name) else { return }
                    newNames.namesByOldName[name] = respelledSymbol.name
                    newNames.wholeExtensionSignatureCount += respelledSymbol.hasWholeExtensionSignature ? 1 : 0
                }
            }
            let currentNames = newNames.namesByOldName
            if newNames.wholeExtensionSignatureCount > 0 {
                #log(.info, "\(newNames.wholeExtensionSignatureCount, privacy: .public) of the \(names.count, privacy: .public) Swift symbols of \(imagePath, privacy: .public) keep all constraints of an extension in their names, where Swift 5 leaves out those of the extended type: it conforms to nothing in the image, so nothing says which these are")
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
        respelling(ofSymbol: symbolName)?.name
    }

    private func respelling(ofSymbol symbolName: String) -> (name: String, hasWholeExtensionSignature: Bool)? {
        guard symbolName.hasPrefix(Self.symbolPrefix), !symbolName.hasPrefix(Self.runtimeNamePrefix), Swift3Mangling.isPlain(symbolName),
              let declaration = try? mangling.currentDeclaration(mangledAs: String(symbolName.dropFirst())),
              let currentName = try? mangleAsString(declaration.node), Swift3Mangling.isPlain(currentName),
              let currentNode = try? demangleAsNodeTransient(currentName), currentNode == declaration.node
        else { return nil }
        return (currentName, declaration.hasWholeExtensionSignature)
    }
}
