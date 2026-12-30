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

    // When the branch that renames `associatedTypeConstraints` to
    // `protocolConstraints` and adds `superclasses` is merged, follow the
    // former here and add `(.superclasses, .superclasses)`.
    private static let correspondences: [(reported: UnrecordedSwiftFacts, recorded: ABIUnrecordedFacts)] = [
        (.conformanceWitnesses, .conformanceWitnesses),
        (.protocolRequirements, .protocolRequirements),
        (.genericRequirements, .genericRequirements),
        (.associatedTypeConstraints, .protocolConstraints),
        (.fieldTypes, .fieldTypes),
        (.enclosingTypes, .enclosingTypes),
        (.virtualMethods, .virtualMethods),
        (.methodOverrides, .methodOverrides),
    ]
}
