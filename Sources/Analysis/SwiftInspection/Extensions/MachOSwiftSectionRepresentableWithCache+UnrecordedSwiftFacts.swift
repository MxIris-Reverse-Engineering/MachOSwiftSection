import LegacySwiftMetadata
import MachOKitExtensions
import MachOSwiftSection

extension MachOSwiftSectionRepresentableWithCache {
    /// What this image cannot say, because a compiler from before Swift 5.0
    /// wrote its metadata and the layout of the time has no place for it
    /// (evolution proposal `legacy-swift-metadata`). Empty for every other
    /// image: only a file is ever read from a rewritten copy.
    ///
    /// The answer is one of the whole image, looked up and not computed: ask
    /// once per type or per question, not once per member.
    package var unrecordedSwiftFacts: UnrecordedSwiftFacts {
        asMachOFile?.upgradedSwiftMetadataSource?.unrecordedFacts ?? []
    }

    /// Whether the image records what its private types are declared in. Where
    /// it does not, a private type nothing else tells the surroundings of is
    /// named like a local one, see ``LocalTypeNaming/positionBased``.
    package var recordsEnclosingTypes: Bool {
        !unrecordedSwiftFacts.contains(.enclosingTypes)
    }

    /// Whether the image records what its protocols require. Where it does not,
    /// a protocol without requirements is no protocol that has none.
    package var recordsProtocolRequirements: Bool {
        !unrecordedSwiftFacts.contains(.protocolRequirements)
    }

    /// Whether a stored property, or an enum case with a payload, can have a
    /// record without a type here: the type is recorded nowhere, or could not
    /// be read when the file was rewritten. A compiler since Swift 5.0 writes
    /// such a record for a case that is unavailable at run time alone, and that
    /// is another matter.
    package var mayLackFieldTypes: Bool {
        asMachOFile?.upgradedSwiftMetadataSource != nil
    }
}
