/// Finds the images a rewritten one links, for what its own records leave to
/// them: the name of an associated type is only in the protocol declaring it.
protocol LegacyDependencyProvider {
    /// The image installed at `installPath` on the system the rewritten file
    /// belongs to, or `nil` when there is none to be had.
    func image(installedAt installPath: String) -> LegacyImage?
}

/// Knows no other image. What would need one is left out and reported.
struct NoLegacyDependencies: LegacyDependencyProvider {
    func image(installedAt installPath: String) -> LegacyImage? {
        nil
    }
}
