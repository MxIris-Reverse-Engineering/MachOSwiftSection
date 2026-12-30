/// Something in the file is not where, or what, it has to be.
///
/// Reading a damaged file ends in one of these and never in a trap. Whoever
/// walks a list decides what one bad record costs;
/// ``LegacyImage/readingRecord(at:of:_:)`` names the record in the error.
struct LegacyImageError: Error, Equatable {
    enum Problem: Equatable {
        /// The file has no such bytes.
        case outOfBounds
        /// A string runs to the end of its segment.
        case unterminatedString
        /// A relative reference cannot span the distance, or would lose the
        /// bits its flags take.
        case unreachableTarget
        /// The header, a load command, or how the segments lie is not what a
        /// linker writes.
        case malformedHeader
        /// More was appended than any file's metadata comes to.
        case tooMuchAppended
        /// More was read, piece by piece, than the file has: its records lie
        /// on top of one another.
        case tooMuchRead
        /// The section is not there, or its new name does not fit.
        case invalidSection
        /// The file has no `LC_UUID` and no room to add one.
        case noRoomForUUID
    }

    let problem: Problem
    /// The section, segment or load command concerned.
    let location: String
    let address: UInt64

    var upgradeError: SwiftMetadataUpgradeError {
        .malformedRecord(section: location, address: address)
    }
}
