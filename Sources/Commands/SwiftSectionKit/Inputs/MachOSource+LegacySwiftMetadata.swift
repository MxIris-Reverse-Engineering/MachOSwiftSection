import Foundation
import LegacySwiftMetadata
import MachODependencies
import MachOFoundation
import MachOKit
import SwiftPrinting

extension MachOSource {
    /// Loads the image for a request that reads its Swift metadata and nothing
    /// without it. Metadata in the layout of Swift 3.0 to 4.0 or 4.2 is read
    /// from a copy rewritten in memory, which `output` is told; a layout that
    /// cannot be rewritten throws a `SwiftMetadataUpgradeError` instead of reading as
    /// an image without any type.
    ///
    /// - Parameter dependencySearchPaths: Where the images the file links are
    ///   looked for, before the system its own location implies.
    func loadForSwift(dependencySearchPaths: [DependencySearchPath] = [], reportingTo output: some SwiftSectionOutput) throws -> MachOFile {
        try load().upgradingSwiftMetadata(dependencySearchPaths: dependencySearchPaths, reportingTo: output)
    }
}

extension MachOFile {
    /// How many of the records a rewrite left out are listed one by one.
    private static let listedSkippedRecordCount = 20

    /// This file as a Swift request reads it, see
    /// ``MachOSource/loadForSwift(dependencySearchPaths:reportingTo:)``.
    func upgradingSwiftMetadata(dependencySearchPaths: [DependencySearchPath] = [], reportingTo output: some SwiftSectionOutput) throws -> MachOFile {
        let upgradedFile = try upgradingSwiftMetadata(dependencySearchPaths: dependencySearchPaths)
        guard upgradedFile !== self, let source = upgradedFile.upgradedSwiftMetadataSource else { return upgradedFile }

        let path = source.url.path
        output.reportProgress("\(path) has Swift metadata in the layout of \(source.layoutVersion.releasesDescription); reading a copy rewritten in the current one")
        for skippedRecord in source.skippedRecords.prefix(Self.listedSkippedRecordCount) {
            output.reportWarning("warning: \(path): \(skippedRecord)")
        }
        if source.skippedRecords.count > Self.listedSkippedRecordCount {
            output.reportWarning("warning: \(path): \(source.skippedRecords.count) records of the old metadata could not be read in full; the first \(Self.listedSkippedRecordCount) are listed above")
        }
        return upgradedFile
    }

    /// This file as a request reads it that answers from the Objective-C side
    /// as well: where the Swift metadata cannot be upgraded, the file as
    /// opened, and a warning that says so.
    func upgradingSwiftMetadataIfSupported(dependencySearchPaths: [DependencySearchPath] = [], reportingTo output: some SwiftSectionOutput) -> MachOFile {
        do {
            return try upgradingSwiftMetadata(dependencySearchPaths: dependencySearchPaths, reportingTo: output)
        } catch {
            output.reportWarning("warning: \(RelationshipGraphLoader.imagePath(of: self)) is read without its Swift side: \(error.localizedDescription)")
            return self
        }
    }
}

extension InterfaceHeaderInfo {
    /// The header of what a request prints of `machOFile`.
    init(input machOFile: MachOFile, environment: SwiftSectionEnvironment, explainsAccessLevels: Bool) {
        self.init(
            machO: machOFile,
            generatorName: environment.generator.name,
            generatorVersion: environment.generator.version,
            explainsAccessLevels: explainsAccessLevels
        )
        // The header says which file was read. The `LC_UUID` of a rewritten
        // copy is no file's.
        if let source = machOFile.upgradedSwiftMetadataSource {
            uuid = source.uuid
        }
    }
}
