/// Rewrites the metadata of Swift 3.0 through 4.0.
///
/// Rewrites nothing yet, and so leaves the sections their old names: under
/// `__swift5_*` the old records would be read as garbage.
struct Swift3MetadataRewriter: LegacyMetadataRewriter {
    let image: LegacyImage

    init(image: LegacyImage, dependencies: any LegacyDependencyProvider) {
        self.image = image
    }

    func rewrite() throws -> LegacyMetadataRewriteResult {
        LegacyMetadataRewriteResult(unrecordedFacts: [.methodOverrides, .virtualMethods, .genericRequirements, .protocolRequirements, .associatedTypeConstraints], skippedRecords: [])
    }
}
