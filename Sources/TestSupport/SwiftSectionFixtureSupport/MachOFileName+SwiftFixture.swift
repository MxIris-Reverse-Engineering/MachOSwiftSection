import Foundation
import MachOFixtureSupport

extension MachOFileName {
    /// The SwiftFixture fixture binaries, built at test time by
    /// `SwiftFixtureBuild` — the first read of either builds both, once
    /// per process and per source and compiler on disk.
    ///
    /// When the build fails the name still points at where the product would
    /// be, so a load fails with `FixtureLoadError.fixtureFileMissing`, whose
    /// description carries the compiler's output.
    package static let SwiftFixture = swiftFixtureProduct(\.fixtureBinary, moduleName: "SwiftFixture")
    /// SwiftFixture's resilient-parent dependency, the top-level copy (the
    /// fixture loads the one embedded in its framework). Kept OUT of the shared
    /// suites deliberately: `PerImageCacheEvictionTests` needs an image no
    /// concurrently-running suite touches, so its cache-membership
    /// assertions cannot race another suite's indexer lifecycle.
    package static let SwiftFixtureDependency = swiftFixtureProduct(\.dependencyBinary, moduleName: "SwiftFixtureDependency")

    private static func swiftFixtureProduct(_ binary: KeyPath<SwiftFixtureBuild.Products, URL>, moduleName: String) -> MachOFileName {
        switch SwiftFixtureBuild.standardProducts {
        case .success(let products):
            return MachOFileName(path: products[keyPath: binary].path)
        case .failure:
            let unbuilt = SwiftFixtureBuild.standard().cacheRoot
                .appendingPathComponent("unbuilt/\(moduleName).framework/Versions/A/\(moduleName)")
            return MachOFileName(path: unbuilt.path)
        }
    }
}
