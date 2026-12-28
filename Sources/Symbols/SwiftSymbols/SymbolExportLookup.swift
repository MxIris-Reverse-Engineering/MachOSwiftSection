import MachOFoundation
import Demangling
import OrderedCollections
@_spi(Internals) import MachOSymbols

/// What one image says about a symbol name: whether it has the symbol, and
/// whether the symbol is exported.
package enum SymbolPresence: Sendable, Hashable {
    case absent
    case unexported
    case exported
}

/// Answers questions about many symbol names of one image, holding the
/// image's storage instead of looking it up for every name.
package struct SymbolExportLookup: Sendable {
    private let storage: SwiftSymbolIndexStore.Storage

    init(storage: SwiftSymbolIndexStore.Storage) {
        self.storage = storage
    }

    /// Whether the image has an export trie to judge by. Without one,
    /// ``presence(ofSymbolNamed:)`` answers `unexported` for every symbol
    /// and says nothing about it.
    package var hasExportInformation: Bool {
        storage.exportFacts.hasExportInformation
    }

    /// See `SwiftSymbolIndexStore.Storage.hidesVisibleDeclarations`.
    package var hidesVisibleDeclarations: Bool {
        storage.hidesVisibleDeclarations
    }

    /// Whether the image has a dispatch thunk, which only a module built
    /// with library evolution does.
    package var hasDispatchThunks: Bool {
        storage.symbolRowsByKind[.dispatchThunk]?.isEmpty == false
    }

    /// Whether a symbol of a declaration of this module may be a copy of
    /// another image's: the image declares types, and none in this module.
    package func isForeign(moduleNamed name: String) -> Bool {
        let modules = storage.modulesDeclaringTypes
        return !modules.isEmpty && !modules.contains(name)
    }

    package func presence(ofSymbolNamed name: String) -> SymbolPresence {
        guard let row = storage.symbolTable.row(forName: name) else {
            return storage.exportFacts.isExported(name: name, in: storage.symbolTable) == true ? .exported : .absent
        }
        if storage.exportFacts.isExported(row: row) {
            return .exported
        }
        return storage.isBackedBySymbol(row: row) ? .unexported : .absent
    }
}

extension SwiftSymbolIndexStore {
    /// `nil` when the image has no storage.
    package func exportLookup(in machO: some MachORepresentableWithCache) -> SymbolExportLookup? {
        storage(in: machO).map(SymbolExportLookup.init(storage:))
    }
}
