/// Rewrites the metadata of Swift 4.2.
///
/// Rewrites nothing yet, and so leaves the sections their old names: under
/// `__swift5_*` the old records would be read as garbage.
struct Swift4_2MetadataRewriter: LegacyMetadataRewriter {
    let image: LegacyImage

    init(image: LegacyImage) {
        self.image = image
    }

    func rewrite() throws -> UnrecordedSwiftFacts {
        [.methodOverrides]
    }
}
