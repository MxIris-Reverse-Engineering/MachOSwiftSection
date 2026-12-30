import LegacySwiftMetadata
import Testing

@Suite
struct UnrecordedSwiftFactsTests {
    /// A host may have stored them.
    @Test("A fact is stored as the number it always was")
    func rawValues() {
        let facts: [UnrecordedSwiftFacts] = [
            .methodOverrides,
            .conformanceWitnesses,
            .genericRequirements,
            .fieldTypes,
            .protocolRequirements,
            .protocolConstraints,
            .enclosingTypes,
            .virtualMethods,
            .superclasses,
            .retroactiveConformances,
            .requirementNames,
            .escapingClosures,
            .associatedTypeWitnesses,
        ]
        #expect(facts.map(\.rawValue) == (0 ..< 13).map { UInt32(1) << $0 })
    }
}
