import LegacySwiftMetadata
import SwiftDiffing

extension ABIUnrecordedFacts {
    /// The one place where what a reader of old metadata reports becomes what
    /// a snapshot records: `SwiftDiffing` does not know that reader. A kind of
    /// fact missing here is one no comparison hears of.
    init(_ unrecordedFacts: UnrecordedSwiftFacts) {
        self = []
        for correspondence in Self.correspondences where unrecordedFacts.contains(correspondence.reported) {
            insert(correspondence.recorded)
        }
    }

    private static let correspondences: [(reported: UnrecordedSwiftFacts, recorded: ABIUnrecordedFacts)] = [
        (.conformanceWitnesses, .conformanceWitnesses),
        (.protocolRequirements, .protocolRequirements),
        (.genericRequirements, .genericRequirements),
        (.protocolConstraints, .protocolConstraints),
        (.superclasses, .superclasses),
        (.fieldTypes, .fieldTypes),
        (.enclosingTypes, .enclosingTypes),
        (.virtualMethods, .virtualMethods),
        (.methodOverrides, .methodOverrides),
        (.retroactiveConformances, .retroactiveConformances),
        (.requirementNames, .requirementNames),
        (.escapingClosures, .escapingClosures),
        (.associatedTypeWitnesses, .associatedTypeWitnesses),
    ]
}
