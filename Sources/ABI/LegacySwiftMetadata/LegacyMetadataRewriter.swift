/// Rewrites one old layout's records in the Swift 5 layout, inside a
/// ``LegacyImage``.
///
/// A rewriter appends the new records and points the lists at them; the
/// sections get their `__swift5_*` names last, when everything they list is in
/// the new layout. What the old layout has no place for, and the records it
/// cannot read, it leaves out and names in its result. It throws when a list
/// itself is damaged, or the image cannot take the new records.
protocol LegacyMetadataRewriter {
    init(image: LegacyImage, dependencies: any LegacyDependencyProvider)

    func rewrite() throws -> LegacyMetadataRewriteResult
}

struct LegacyMetadataRewriteResult {
    var unrecordedFacts: UnrecordedSwiftFacts
    var skippedRecords: [SkippedSwiftMetadataRecord]
}

extension SwiftMetadataLayoutVersion {
    /// What rewrites this layout; `nil` for the current one and for those
    /// nothing here reads.
    var rewriterType: (any LegacyMetadataRewriter.Type)? {
        switch self {
        case .v3_0: Swift3MetadataRewriter.self
        case .v4_2: Swift4_2MetadataRewriter.self
        case .v1_0, .v4_1, .v5_0: nil
        }
    }
}
