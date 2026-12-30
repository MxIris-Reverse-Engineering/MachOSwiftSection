import Foundation
import MachOBase
import MachODependencies
import MachOKit

/// Facts an old layout has no place for. A reader that finds one missing
/// must not take it for absent from the source.
public struct UnrecordedSwiftFacts: OptionSet, Sendable, Hashable, Codable {
    public let rawValue: UInt32

    public init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    /// Which methods override one of a superclass.
    public static let methodOverrides = Self(rawValue: 1 << 0)
    /// The members a conformance is implemented by.
    public static let conformanceWitnesses = Self(rawValue: 1 << 1)
    /// Constraints in the `where` clauses of generic types, of extensions and
    /// of conformances: all of them, of which only the number is known, or some
    /// that cannot be read.
    public static let genericRequirements = Self(rawValue: 1 << 2)
    /// The types of some stored properties.
    public static let fieldTypes = Self(rawValue: 1 << 3)
    /// The requirements of protocols.
    public static let protocolRequirements = Self(rawValue: 1 << 4)
    /// What protocols ask for besides the protocols they refine: the class
    /// conforming types have to inherit from, and the `where` clauses on
    /// associated types.
    public static let protocolConstraints = Self(rawValue: 1 << 5)
    /// The types private types are nested in.
    public static let enclosingTypes = Self(rawValue: 1 << 6)
    /// Which methods of a class can be overridden: its method table is
    /// missing.
    public static let virtualMethods = Self(rawValue: 1 << 7)
    /// The superclasses of some classes. These look like classes without one.
    public static let superclasses = Self(rawValue: 1 << 8)
    /// Which conformances Swift 5 counts as retroactive. Swift 4.2 told by the
    /// module of the C declaration where Swift 5 goes by the Swift overlay it
    /// has, and did not mark the conformances its compiler made for C types.
    /// Nothing marks one before. The names of generic types have the same gap:
    /// they spell the retroactive conformances of their arguments.
    public static let retroactiveConformances = Self(rawValue: 1 << 9)
    /// The names of some requirements of protocols, which are there themselves:
    /// of refined protocols, associated types and their conformances, and of
    /// every requirement of a protocol that is not resilient.
    public static let requirementNames = Self(rawValue: 1 << 10)
    /// Which closures a function takes may escape. Mangled names say so from
    /// Swift 4.2 on; before, every closure is spelled like one that may.
    public static let escapingClosures = Self(rawValue: 1 << 11)
    /// The types some conformances have for the associated types of their
    /// protocols. They are part of what the compiler writes for reflection, and
    /// none of the libraries Swift 3 built for macOS has any of that.
    public static let associatedTypeWitnesses = Self(rawValue: 1 << 12)
}

/// Where a file with upgraded Swift metadata came from.
public struct UpgradedSwiftMetadataSource: Sendable, Hashable {
    /// The file that was opened, not the rewritten copy. A file opened from
    /// bytes in memory has none, and its `imagePath` stands in.
    public let url: URL
    public let layoutVersion: SwiftMetadataLayoutVersion
    public let unrecordedFacts: UnrecordedSwiftFacts
    /// The records left out of the rewritten file because they cannot be read.
    public let skippedRecords: [SkippedSwiftMetadataRecord]
    /// The `LC_UUID` of the file that was opened. The rewritten copy has one of
    /// its own, which names no file.
    package let uuid: UUID?
}

public enum SwiftMetadataUpgradeError: Error, LocalizedError, Sendable, Equatable {
    /// The metadata is in a layout nothing here reads.
    case unsupportedLayout(SwiftMetadataLayoutVersion)
    /// The metadata is in a layout from before Swift 4.2, and the file does
    /// not record which.
    case undeterminedLayout
    /// Only x86_64 files are rewritten.
    case unsupportedArchitecture(CPUType)
    /// An image inside a dyld shared cache cannot be rewritten on its own.
    case insideDyldSharedCache(imagePath: String)
    /// The file is damaged. `section` names the section, segment or load
    /// command the record at `address` belongs to.
    case malformedRecord(section: String, address: UInt64)

    public var errorDescription: String? {
        switch self {
        case .unsupportedLayout(let layoutVersion):
            "The Swift metadata is in the layout of \(layoutVersion.releasesDescription), which is not supported."
        case .undeterminedLayout:
            "The Swift metadata is in a layout from before Swift 4.2, and the file does not record which compiler wrote it."
        case .unsupportedArchitecture(let cpuType):
            "The Swift metadata is in a layout from before Swift 5.0, which is only supported for x86_64, not \(cpuType)."
        case .insideDyldSharedCache(let imagePath):
            "The Swift metadata of '\(imagePath)' is in a layout from before Swift 5.0, which is not supported inside a dyld shared cache."
        case .malformedRecord(let section, let address):
            "The Swift metadata cannot be upgraded: the record at 0x\(String(address, radix: 16)) of \(section) is malformed."
        }
    }
}

extension MachOFile {
    /// The layout of this file's Swift metadata, or `nil` when it has none.
    ///
    /// Throws ``SwiftMetadataUpgradeError/undeterminedLayout`` when there is
    /// metadata and the file does not say which of the oldest layouts it is in.
    public var swiftMetadataLayoutVersion: SwiftMetadataLayoutVersion? {
        get throws {
            try SwiftMetadataLayoutVersion.detected(in: self)
        }
    }

    /// This file with its Swift metadata in the Swift 5 layout: the file
    /// itself when it already is or has none, a rewritten copy otherwise. One
    /// with none is rewritten too when the compiler that mangled its symbols was
    /// one of Swift 3.0 to 4.0. That of 4.1 cannot be told from that of 4.2, so
    /// a file of 4.1 without metadata keeps the names it has.
    ///
    /// The copy keeps the code and data where they are, so every function has
    /// the address it has in this file, and carries a `LC_UUID` of its own, so
    /// that nothing cached for one is taken for the other. It is in memory only:
    /// its `url` is `nil`, and ``upgradedSwiftMetadataSource`` has the
    /// original's.
    ///
    /// A single record that is damaged costs that record, not the file: it is
    /// left out and named in ``UpgradedSwiftMetadataSource/skippedRecords``.
    /// This throws when a list of records, or the file around them, is.
    ///
    /// Some of what a record says takes another image's metadata: a constraint
    /// on an associated type has the type's name in the protocol alone. Those
    /// images are looked for in the system this file's own place on disk
    /// implies: opened at `<root>/usr/lib/libExample.dylib`, a library
    /// installed at `/usr/lib/libExample.dylib` finds its dependencies under
    /// `<root>`. What none of them has is left out and named in the same list.
    public func upgradingSwiftMetadata() throws -> MachOFile {
        try upgradingSwiftMetadata(dependencySearchPaths: [])
    }

    /// As ``upgradingSwiftMetadata()``, looking for the images this one links
    /// in `dependencySearchPaths` before the place its own location implies.
    /// Only files are read: a dyld shared cache among the paths is passed over.
    package func upgradingSwiftMetadata(dependencySearchPaths: [DependencySearchPath]) throws -> MachOFile {
        try upgradingSwiftMetadata(dependencies: InstalledLegacyDependencies(of: self, searchPaths: dependencySearchPaths))
    }

    /// As ``upgradingSwiftMetadata()``, asking `dependencies` for what other
    /// images' records say.
    func upgradingSwiftMetadata(dependencies: any LegacyDependencyProvider) throws -> MachOFile {
        guard upgradedSwiftMetadataSource == nil else { return self }
        let recordedLayoutVersion = try swiftMetadataLayoutVersion
        guard let layoutVersion = recordedLayoutVersion ?? SwiftMetadataLayoutVersion.forSymbolsWithoutMetadata(in: self), layoutVersion != .v5_0
        else {
            return self
        }
        guard !isLoadedFromDyldCache else {
            throw SwiftMetadataUpgradeError.insideDyldSharedCache(imagePath: imagePath)
        }
        guard let rewriterType = layoutVersion.rewriterType else {
            throw SwiftMetadataUpgradeError.unsupportedLayout(layoutVersion)
        }
        guard header.cpuType == .x86_64 else {
            throw SwiftMetadataUpgradeError.unsupportedArchitecture(header.cpuType ?? .any)
        }

        do {
            let image = try LegacyImage(self)
            let result = try rewriterType.init(image: image, dependencies: dependencies).rewrite()
            let upgradedFile = try image.makeMachOFile()
            UpgradedSwiftMetadataSourceStore.setSource(
                UpgradedSwiftMetadataSource(
                    url: url ?? URL(fileURLWithPath: imagePath),
                    layoutVersion: layoutVersion,
                    unrecordedFacts: result.unrecordedFacts,
                    skippedRecords: result.skippedRecords,
                    uuid: loadCommands.info(of: LoadCommand.uuid)?.uuid
                ),
                of: upgradedFile
            )
            return upgradedFile
        } catch {
            // A file without metadata does not say that it has symbols to
            // rename, so it is no error that they cannot be.
            guard recordedLayoutVersion != nil else { return self }
            throw (error as? LegacyImageError)?.upgradeError ?? error
        }
    }

    /// The file this one was rewritten from, or `nil` for a file as opened.
    public var upgradedSwiftMetadataSource: UpgradedSwiftMetadataSource? {
        UpgradedSwiftMetadataSourceStore.source(of: self)
    }
}
