import Foundation
import MachOBase
import MachOKit

/// The layout a compiler wrote an image's Swift metadata in, named after the
/// first release that used it.
public enum SwiftMetadataLayoutVersion: Int, Sendable, Comparable, CaseIterable {
    /// Swift 1.x and 2.x: conformance records only.
    case v1_0
    /// Swift 3.0 through 4.0.
    case v3_0
    /// Swift 4.1.
    case v4_1
    /// Swift 4.2.
    case v4_2
    /// Swift 5.0 and later, the layout `MachOSwiftSection` reads.
    case v5_0

    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    /// The compiler releases that wrote this layout, as a message names them.
    package var releasesDescription: String {
        switch self {
        case .v1_0: "Swift 1.x or 2.x"
        case .v3_0: "Swift 3.0 to 4.0"
        case .v4_1: "Swift 4.1"
        case .v4_2: "Swift 4.2"
        case .v5_0: "Swift 5.0 or later"
        }
    }
}

// MARK: - Recognition

extension SwiftMetadataLayoutVersion {
    /// The layout of the Swift metadata in `machOFile`, or `nil` when it has
    /// none.
    ///
    /// Swift 4.2 and 5.0 each gave the sections names of their own. Everything
    /// before shares `__swift2_*` and `__swift3_*`, and there the version byte
    /// of the Objective-C image info tells the releases apart. Without one the
    /// sections do not say which layout they hold, and this throws
    /// ``SwiftMetadataUpgradeError/undeterminedLayout`` instead of guessing.
    static func detected(in machOFile: MachOFile) throws -> SwiftMetadataLayoutVersion? {
        let sections = machOFile.sections
        let sectionNames = sections.map(\.sectionName)
        func hasSection(withPrefix prefix: String) -> Bool {
            sectionNames.contains { $0.hasPrefix(prefix) }
        }
        if hasSection(withPrefix: "__swift5_") {
            return .v5_0
        }
        if hasSection(withPrefix: "__swift4_") {
            return .v4_2
        }
        guard hasSection(withPrefix: "__swift2_") || hasSection(withPrefix: "__swift3_") else {
            return nil
        }
        // `IRGenModule::swiftVersion` of the releases: 4 in 3.0 and 3.1, 5 in
        // 4.0, 6 in 4.1 (and 4.2, whose sections were renamed), 7 from 5.0 on.
        switch try compilerABIVersion(recordedIn: sections, of: machOFile) {
        case 1 ... 3: return .v1_0
        case 4, 5: return .v3_0
        case 6: return .v4_1
        default: throw SwiftMetadataUpgradeError.undeterminedLayout
        }
    }

    /// The layout to take a file without any Swift metadata for, so that its
    /// symbols get names readers know: a library of functions and constants
    /// alone, as some overlays of the system are, has no Swift section at all.
    ///
    /// `nil` where the symbols need no other names, from Swift 4.2 on, and for
    /// a file that cannot be rewritten: nothing in it says that it has such
    /// symbols, so it is no error either. One of Swift 4.1 is among these: it
    /// records the same compiler as one of 4.2.
    static func forSymbolsWithoutMetadata(in machOFile: MachOFile) -> SwiftMetadataLayoutVersion? {
        guard machOFile.header.cpuType == .x86_64, !machOFile.isLoadedFromDyldCache,
              let compilerABIVersion = try? Self.compilerABIVersion(recordedIn: machOFile), [4, 5].contains(compilerABIVersion)
        else { return nil }
        return .v3_0
    }

    /// The Swift compiler's ABI version as `machOFile` records it. The releases
    /// that share the ``v3_0`` layout differ in it, and in how they mangle.
    static func compilerABIVersion(recordedIn machOFile: MachOFile) throws -> UInt8 {
        try compilerABIVersion(recordedIn: machOFile.sections, of: machOFile)
    }

    /// Bits 8 to 15 of the flags of `objc_image_info`, where the Swift
    /// compiler writes its ABI version.
    private static func compilerABIVersion(recordedIn sections: [any SectionProtocol], of machOFile: MachOFile) throws -> UInt8 {
        let imageInfoSize: UInt64 = 8
        guard let section = sections.first(where: { $0.sectionName == "__objc_imageinfo" }), section.unsignedSize >= imageInfoSize else {
            throw SwiftMetadataUpgradeError.undeterminedLayout
        }
        // An image of a dyld cache counts its offsets from the shared region.
        let sectionStart = if let cache = machOFile.cache {
            section.unsignedAddress &- cache.mainCacheHeader.sharedRegionStart
        } else {
            section.unsignedOffset
        }
        guard let sectionOffset = Int(exactly: sectionStart), sectionOffset <= Int.max - 4,
              let flags: UInt32 = try? machOFile.readElement(offset: sectionOffset + 4) as UInt32
        else {
            throw SwiftMetadataUpgradeError.undeterminedLayout
        }
        return UInt8(truncatingIfNeeded: flags >> 8)
    }
}
