import Foundation
import Testing
import MachOKit
import SwiftSectionFixtureSupport
import SwiftSectionTestingSupport
@testable import MachOSwiftSection

extension Evolution {
    /// Every archived macOS that has Mac Catalyst's frameworks, 10.14 → 27.0:
    /// the frameworks of 10.14 and 10.15 as files, then the caches that
    /// `ArchivedCaches` reads. Labels are macOS versions, so the availability
    /// is spelled for macOS, not in Mac Catalyst's own version numbers.
    ///
    /// A version without the primary image, or without the metadata of the
    /// pipeline's language, is off the axis: UIKitCore carries no Swift in
    /// 10.15, so its Swift evolution starts later than its Objective-C one.
    /// The Swift 4.2 metadata of 10.14 to 10.14.3 counts, for an image that
    /// has any.
    final class ArchivedSystems: MultiVersionDyldCacheImageTests, nonisolated EvolutionDumpTests, @unchecked Sendable {
        override class var systemImagesSources: [any SystemImagesSource] { archivedMacOSSystems }

        override class var availabilityPlatform: AvailabilityPlatform? { .macOS }

        override class var configuration: CacheImagesConfiguration { .catalystUIKitCore }

        @available(macOS 13.0, iOS 16.0, tvOS 16.0, watchOS 9.0, *)
        @Test func swiftReportFile() async throws {
            try await dump(.swiftReport, to: .file)
        }

        @available(macOS 13.0, iOS 16.0, tvOS 16.0, watchOS 9.0, *)
        @Test func swiftReportString() async throws {
            try await dump(.swiftReport, to: .console)
        }

        @available(macOS 13.0, iOS 16.0, tvOS 16.0, watchOS 9.0, *)
        @Test func swiftInterfaceFile() async throws {
            try await dump(.swiftInterface, to: .file)
        }

        @available(macOS 13.0, iOS 16.0, tvOS 16.0, watchOS 9.0, *)
        @Test func swiftInterfaceString() async throws {
            try await dump(.swiftInterface, to: .console)
        }

        @available(macOS 13.0, iOS 16.0, tvOS 16.0, watchOS 9.0, *)
        @Test func objcReportFile() async throws {
            try await dump(.objcReport, to: .file)
        }

        @available(macOS 13.0, iOS 16.0, tvOS 16.0, watchOS 9.0, *)
        @Test func objcReportString() async throws {
            try await dump(.objcReport, to: .console)
        }

        @available(macOS 13.0, iOS 16.0, tvOS 16.0, watchOS 9.0, *)
        @Test func objcInterfaceFile() async throws {
            try await dump(.objcInterface, to: .file)
        }

        @available(macOS 13.0, iOS 16.0, tvOS 16.0, watchOS 9.0, *)
        @Test func objcInterfaceString() async throws {
            try await dump(.objcInterface, to: .console)
        }
    }
}
