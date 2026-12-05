import Foundation
import MachOFixtureSupport

extension MachOFileName {
    /// The SymbolTests fixture binaries, built at test time by
    /// `SymbolTestsFixtureBuild` — the first read of either builds both, once
    /// per process and per source and compiler on disk.
    ///
    /// When the build fails the name still points at where the product would
    /// be, so a load fails with `FixtureLoadError.fixtureFileMissing`, whose
    /// description carries the compiler's output.
    package static let SymbolTestsCore = symbolTestsProduct(\.coreBinary, moduleName: "SymbolTestsCore")
    /// SymbolTestsCore's resilient-parent dependency, the top-level copy (the
    /// Core loads the one embedded in its framework). Kept OUT of the shared
    /// suites deliberately: `PerImageCacheEvictionTests` needs an image no
    /// concurrently-running suite touches, so its cache-membership
    /// assertions cannot race another suite's indexer lifecycle.
    package static let SymbolTestsHelper = symbolTestsProduct(\.helperBinary, moduleName: "SymbolTestsHelper")

    private static func symbolTestsProduct(_ binary: KeyPath<SymbolTestsFixtureBuild.Products, URL>, moduleName: String) -> MachOFileName {
        switch SymbolTestsFixtureBuild.standardProducts {
        case .success(let products):
            return MachOFileName(path: products[keyPath: binary].path)
        case .failure:
            let unbuilt = SymbolTestsFixtureBuild.standard().cacheRoot
                .appendingPathComponent("unbuilt/\(moduleName).framework/Versions/A/\(moduleName)")
            return MachOFileName(path: unbuilt.path)
        }
    }
}
