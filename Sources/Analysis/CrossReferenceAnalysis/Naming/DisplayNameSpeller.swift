import Foundation
import Demangling

/// Spells a function's or a symbol's name the way the annotated text and an
/// unnamed function's context print it, remembering the names it demangled.
///
/// The one display rule both share: a Swift name demangled with module names
/// — unless the mangled spelling was asked for, or it does not demangle — an
/// Objective-C method as `±[Class selector]`, and any other name as the
/// symbol table spells it.
///
/// Used from one thread at a time.
package final class DisplayNameSpeller {
    /// `DemangleOptions.simplified` with module names: a call into
    /// another framework names the framework, and two frameworks' types of
    /// one name read apart. The standard library's names go without
    /// `Swift.`: `.simplified` keeps `.displayStdlibModule` from the default
    /// options, which shows nothing until module names are shown, and then
    /// would spell `Swift.Int`. An async function's partial functions —
    /// where it resumes after each suspension point — keep what they are,
    /// `(1) suspend resume partial function for …`, which `.simplified`
    /// drops: without it every part of the function reads as the function.
    private static let demangleOptions = DemangleOptions.simplified.union([.displayModuleNames, .showAsyncResumePartial]).subtracting(.displayStdlibModule)

    let spelling: SwiftSymbolSpelling
    private var displayNamesBySymbol: [String: String] = [:]

    package init(spelling: SwiftSymbolSpelling) {
        self.spelling = spelling
    }

    /// The function's name, or the address of its first instruction when
    /// nothing names it.
    package func displayName(of function: CodeFunction) -> String {
        function.name.map(displayName(of:)) ?? "0x" + String(function.location.address, radix: 16)
    }

    package func displayName(of name: CodeFunction.Name) -> String {
        switch name {
        case .symbol(let symbol): displayName(ofSymbol: symbol)
        case .objectiveCMethod: name.spelling
        case .swiftMetadata(let mangledName): displayName(ofSymbol: mangledName)
        }
    }

    /// A symbol as the text spells it: a Swift name demangled — unless the
    /// mangled spelling was asked for, or it does not demangle — and any
    /// other name as it is.
    package func displayName(ofSymbol symbol: String) -> String {
        // Every prefix the demangler reads (`isSwiftSymbol`): `$s`, Swift
        // 4.2's `$S` and embedded Swift's `$e`, each with or without the
        // leading underscore, and Swift 4.0's `_T0`.
        guard spelling == .demangled, symbol.isSwiftSymbol else { return symbol }
        if let displayName = displayNamesBySymbol[symbol] { return displayName }
        let displayName = (try? demangleAsNodeTransient(symbol))?.print(using: Self.demangleOptions) ?? symbol
        displayNamesBySymbol[symbol] = displayName
        return displayName
    }
}

extension CodeFunction.Name {
    /// The name as the annotated text, an unnamed function's context and
    /// `swift-section functions` print it: a Swift name — a mangled symbol,
    /// or one rebuilt from metadata — demangled with its module, unless
    /// `spelling` asks for the mangled form or it does not demangle; an
    /// Objective-C method as `±[Class selector]`; any other name as the
    /// symbol table spells it.
    ///
    /// Demangling runs on the calling thread.
    public func displayName(swiftSymbols spelling: SwiftSymbolSpelling = .demangled) -> String {
        DisplayNameSpeller(spelling: spelling).displayName(of: self)
    }
}
