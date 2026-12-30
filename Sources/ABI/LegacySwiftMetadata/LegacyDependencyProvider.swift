import Foundation
import FoundationToolbox
import MachOBase
import MachODependencies
import MachOKit

/// Finds the images a rewritten one links, for what its own records leave to
/// them: the name of an associated type is only in the protocol declaring it.
protocol LegacyDependencyProvider {
    /// The image installed at `installPath` on the system the rewritten file
    /// belongs to, or `nil` when there is none to be had.
    func image(installedAt installPath: String) -> LegacyImage?
}

/// Opens the images a file links where the system it was taken from has them
/// as files, each once per rewrite.
///
/// The images are only read, in the layout they are in; nothing rewrites them.
@Loggable(.private, subsystem: "com.machoswiftsection.legacy-swift-metadata", category: "InstalledLegacyDependencies")
final class InstalledLegacyDependencies: LegacyDependencyProvider {
    private let root: MachOFile
    private let namedSearchPaths: [DependencySearchPath]
    /// Made on first use: most rewrites need no other image, and a file in the
    /// current layout is not rewritten at all.
    private lazy var locator = makeLocator()
    private var imagesByInstallPath: [String: LegacyImage?] = [:]

    /// - Parameters:
    ///   - root: The file that is rewritten.
    ///   - searchPaths: Where its dependencies are looked for before the
    ///     system its own location implies.
    init(of root: MachOFile, searchPaths: [DependencySearchPath]) {
        self.root = root
        namedSearchPaths = searchPaths
    }

    /// `nil` also for an image without old metadata. No rewrite asks for one,
    /// and a ``LegacyImage`` is a copy of the whole file.
    func image(installedAt installPath: String) -> LegacyImage? {
        if let knownAnswer = imagesByInstallPath[installPath] {
            return knownAnswer
        }
        let image = openImage(installedAt: installPath)
        imagesByInstallPath.updateValue(image, forKey: installPath)
        return image
    }

    private func openImage(installedAt installPath: String) -> LegacyImage? {
        guard let machOFile = locator.locate(loadName: installPath), machOFile.header.cpuType == .x86_64,
              let layoutVersion = try? machOFile.swiftMetadataLayoutVersion, layoutVersion < .v5_0
        else { return nil }
        do {
            return try LegacyImage(machOFile)
        } catch {
            #log(.error, "\(installPath, privacy: .public), which \(self.root.imagePath, privacy: .public) links, cannot be read: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    private func makeLocator() -> FileDependencyLocator {
        let locator = FileDependencyLocator(searchPaths: fileSearchPaths(), preferredCPU: root.header.cpu)
        for loadFailure in locator.loadFailures {
            #log(.error, "\(loadFailure.searchPath.description, privacy: .public), where the images \(self.root.imagePath, privacy: .public) links are looked for, cannot be opened: \(String(describing: loadFailure.error), privacy: .public)")
        }
        return locator
    }

    /// The search paths that lead to files.
    private func fileSearchPaths() -> [DependencySearchPath] {
        // A framework is mostly named by the link at its top, which its install
        // name does not go through.
        let locations = root.url.map { [$0, $0.resolvingSymlinksInPath()] } ?? []
        var impliedSearchPaths: [DependencySearchPath] = []
        for location in locations where impliedSearchPaths.isEmpty {
            impliedSearchPaths = DependencySearchPath.inferred(forRootFileAt: location, installName: root.imagePath, architectureName: "x86_64")
        }
        return (namedSearchPaths + impliedSearchPaths).flatMap { searchPath -> [DependencySearchPath] in
            switch searchPath {
            case .machOFile: [searchPath]
            case .systemRoot(let path): Self.searchPaths(inSystemRoot: path, forFileAt: locations)
            case .dyldSharedCache, .systemDyldSharedCache: []
            }
        }
    }

    /// The system root at `path`, and for a file of Mac Catalyst the directory
    /// that has Mac Catalyst's own libraries as well: a load name need not
    /// spell `/System/iOSSupport` out. dyld looks there before the system's own
    /// too.
    private static func searchPaths(inSystemRoot path: String, forFileAt locations: [URL]) -> [DependencySearchPath] {
        let supportPath = "/System/iOSSupport"
        // The install name of the file itself may leave it out as well.
        let systemPath = path.hasSuffix(supportPath) ? String(path.dropLast(supportPath.count)) : path
        guard locations.contains(where: { $0.path.hasPrefix("\(systemPath)\(supportPath)/") }) else {
            return [.systemRoot(path: path)]
        }
        return [.systemRoot(path: systemPath + supportPath), .systemRoot(path: systemPath.isEmpty ? "/" : systemPath)]
    }
}
