import FoundationToolbox

/// One record of the old metadata that is not in the rewritten file.
///
/// Usually the whole record is gone. Where the record itself could be kept and
/// one reference in it could not — a stored property whose type cannot be
/// read, a class whose superclass cannot — `reason` says what is missing.
public struct SkippedSwiftMetadataRecord: Sendable, Hashable, CustomStringConvertible {
    /// The section whose list leads to the record, or the load command for a
    /// table of names.
    public let section: String
    /// The record's unslid address.
    public let address: UInt64
    /// What is wrong with it.
    public let reason: String

    public var description: String {
        "the record at \(address.hexadecimalDescription) of \(section): \(reason)"
    }
}

/// The records one rewrite leaves out, each once, in the order they were met.
@Loggable(.private, subsystem: "com.machoswiftsection.legacy-swift-metadata", category: "SkippedRecordList")
final class SkippedRecordList {
    private let imagePath: String
    private var knownRecords: Set<SkippedSwiftMetadataRecord> = []
    private(set) var records: [SkippedSwiftMetadataRecord] = []

    init(imagePath: String) {
        self.imagePath = imagePath
    }

    func append(section: String, address: UInt64, reason: String) {
        let record = SkippedSwiftMetadataRecord(section: section, address: address, reason: reason)
        guard knownRecords.insert(record).inserted else { return }
        records.append(record)
        #log(.error, "left out of the upgraded Swift metadata of \(self.imagePath, privacy: .public): \(record.description, privacy: .public)")
    }

    func append(section: String, address: UInt64, error: any Error) {
        append(section: section, address: address, reason: Self.reason(of: error))
    }

    /// Runs `body`, which reads the record at `address`. What it throws costs
    /// that record alone, and the answer is `nil`.
    func reading<Result>(section: String, address: UInt64, _ body: () throws -> Result) -> Result? {
        do {
            return try body()
        } catch {
            append(section: section, address: address, error: error)
            return nil
        }
    }

    static func reason(of error: any Error) -> String {
        switch error {
        case let error as UnreadableRecordError: error.reason
        case let error as LegacyImageError: error.reason
        default: String(describing: error)
        }
    }
}

/// A record that is all there and still says nothing a rewriter can use.
struct UnreadableRecordError: Error {
    let reason: String
}

extension LegacyImageError {
    var reason: String {
        let place = "\(location) at \(address.hexadecimalDescription)"
        return switch problem {
        case .outOfBounds: "it leads to \(place), where the file has nothing to read"
        case .unterminatedString: "the string in \(place) has no end"
        case .unreachableTarget: "what \(place) refers to is too far away, or not aligned"
        case .malformedHeader, .invalidSection, .noRoomForUUID: "\(place) is malformed"
        case .tooMuchAppended: "the rewritten metadata is too large"
        case .tooMuchRead: "\(place) is not read any more: the records before it lie on top of one another, and come to more than the file"
        }
    }
}

extension UInt64 {
    var hexadecimalDescription: String {
        "0x" + String(self, radix: 16)
    }
}
