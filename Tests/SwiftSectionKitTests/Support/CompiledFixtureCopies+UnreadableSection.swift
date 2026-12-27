#if os(macOS)

import Foundation
import SwiftSectionFixtureSupport
import Testing

extension CompiledFixtureCopies {
    /// Makes the header of `sectionName` place its contents beyond the end of
    /// the file. A header begins with the section's name and its segment's,
    /// each padded to 16 bytes; the offset of the contents is 48 bytes in.
    static func placeContentsBeyondEnd(ofSection sectionName: String, inSegment segmentName: String, in bytes: inout Data) throws {
        let headerStart = Data(sectionName.utf8) + Data(count: 16 - sectionName.utf8.count) + Data(segmentName.utf8)
        let sectionHeader = try #require(bytes.range(of: headerStart))
        write(UInt32(Int32.max), at: sectionHeader.lowerBound + 48, in: &bytes)
    }
}

#endif
