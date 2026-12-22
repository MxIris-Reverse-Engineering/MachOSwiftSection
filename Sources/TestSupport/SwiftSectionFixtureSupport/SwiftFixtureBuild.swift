import Foundation
import CryptoKit

/// Builds the SwiftFixture fixture — `SwiftFixtureDependency.framework` and
/// `SwiftFixture.framework`, the dependency embedded in the fixture — with the
/// toolchain `xcrun swiftc` resolves to, once per source and compiler.
///
/// The products are cached on disk under a key hashed from every source
/// file, the compiler arguments, `xcrun swiftc --version` and the SDK
/// version, so a changed source or another toolchain builds under a new key
/// and every later reader — in this process, a parallel one, an exit test's
/// child — reuses what is there. A build runs under an in-process lock and a
/// `flock` on the key's lock file, into a scratch directory renamed into
/// place when it is complete.
///
/// The cache lives under `Tests/Projects/SwiftFixture/.build/` unless
/// `SWIFT_FIXTURE_CACHE` names another directory; an agent points it
/// into its own build directory.
package struct SwiftFixtureBuild: Sendable {
    package struct Products: Sendable, Equatable {
        /// `…/SwiftFixture.framework/Versions/A/SwiftFixture`.
        package let fixtureBinary: URL
        /// The top-level copy: `…/SwiftFixtureDependency.framework/Versions/A/SwiftFixtureDependency`.
        package let dependencyBinary: URL
        /// `major.minor` of the Swift compiler that built them (`6.4`).
        package let compilerVersion: String
        /// The directory of this build, named after its key.
        package let directory: URL
    }

    package enum BuildError: Error, CustomStringConvertible {
        case toolFailed(command: String, output: String)
        case compilationFailed(product: String, log: URL, output: String)

        package var description: String {
            switch self {
            case .toolFailed(let command, let output):
                return "`\(command)` failed:\n\(output)"
            case .compilationFailed(let product, let log, let output):
                return "Building the \(product) fixture failed (log: \(log.path)):\n\(output)"
            }
        }
    }

    /// The products named `fixtureModuleName` and `dependencyModuleName`, built from
    /// the `.swift` files of the directories of those names under `sourceRoot`.
    package let sourceRoot: URL
    package let cacheRoot: URL
    package let fixtureModuleName: String
    package let dependencyModuleName: String

    package init(sourceRoot: URL, cacheRoot: URL, fixtureModuleName: String = "SwiftFixture", dependencyModuleName: String = "SwiftFixtureDependency") {
        self.sourceRoot = sourceRoot
        self.cacheRoot = cacheRoot
        self.fixtureModuleName = fixtureModuleName
        self.dependencyModuleName = dependencyModuleName
    }

    /// The package root, three levels above this file (`AGENTS.md` on
    /// `Sources/` grouping and `#filePath`).
    package static let packageRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent() // SwiftSectionFixtureSupport
        .deletingLastPathComponent() // TestSupport
        .deletingLastPathComponent() // Sources
        .deletingLastPathComponent()

    /// The fixture the tests read.
    package static func standard(environment: [String: String] = ProcessInfo.processInfo.environment) -> SwiftFixtureBuild {
        let sourceRoot = packageRoot.appendingPathComponent("Tests/Projects/SwiftFixture")
        let cacheRoot = environment["SWIFT_FIXTURE_CACHE"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? sourceRoot.appendingPathComponent(".build", isDirectory: true)
        return SwiftFixtureBuild(sourceRoot: sourceRoot, cacheRoot: cacheRoot)
    }

    /// The standard fixture's products, built at most once per process; a
    /// failure is remembered too, so every reader reports the same one.
    package static let standardProducts: Result<Products, any Error> = Result { try standard().products().products }

    /// The arguments every build passes to `swiftc`, mirroring what the
    /// fixture's Xcode project (since deleted) used to: optimized whole-module, library
    /// evolution, Swift 5 mode with the upcoming features of
    /// `SWIFT_APPROACHABLE_CONCURRENCY`, macOS 26, and `-g` — the STABS
    /// entries keep members in source order in the dump snapshots.
    ///
    /// `-num-threads` makes whole-module optimization emit one object per
    /// source file, as Xcode does: function merging and symbol order follow
    /// the per-file split, and the dump snapshots read which of several
    /// symbols at one address comes first. The count only sets parallelism,
    /// not the split, so any positive value builds the same binary.
    package static let compilerArguments: [String] = [
        "-O", "-whole-module-optimization", "-num-threads", "8", "-enable-library-evolution", "-disable-cmo",
        "-swift-version", "5", "-target", "arm64-apple-macos26.0", "-g",
        "-enable-bare-slash-regex",
        "-enable-experimental-feature", "DebugDescriptionMacro",
        "-enable-upcoming-feature", "DisableOutwardActorInference",
        "-enable-upcoming-feature", "GlobalActorIsolatedTypesUsability",
        "-enable-upcoming-feature", "InferIsolatedConformances",
        "-enable-upcoming-feature", "InferSendableFromCaptures",
        "-enable-upcoming-feature", "MemberImportVisibility",
        "-enable-upcoming-feature", "NonisolatedNonsendingByDefault",
    ]

    /// Bumped whenever the build's steps change in a way `compilerArguments`
    /// does not show — the link arguments, the framework layout, what is
    /// embedded — so that no build of the old recipe is reused.
    package static let recipeVersion = 2

    /// Everything about a build the key must change with besides the
    /// sources, the compiler arguments, the compiler and the SDK.
    private static func recipeFacts(fixtureModuleName: String, dependencyModuleName: String) -> [String] {
        ["recipe \(recipeVersion)", fixtureModuleName, dependencyModuleName]
            + installNameArguments(for: dependencyModuleName)
            + installNameArguments(for: fixtureModuleName)
            + fixtureOnlyLinkArguments
    }

    /// One in-process lock per cache directory: builds into different
    /// caches never wait for each other, so the only thing a build of one
    /// cache waits on besides its own process is the key's `flock`.
    private static let inProcessLocks = InProcessLockTable()

    private static func inProcessLock(for cacheRoot: URL) -> NSLock {
        inProcessLocks.lock(for: cacheRoot.standardizedFileURL.path)
    }

    /// The fixture's link arguments beyond the install name: it finds the
    /// dependency embedded in its own framework.
    private static let fixtureOnlyLinkArguments = ["-Xlinker", "-rpath", "-Xlinker", "@loader_path/Frameworks"]

    /// What one build depends on: the sources, and the key they hash to with
    /// the compiler and SDK.
    private struct Inputs {
        let dependencySources: [URL]
        let fixtureSources: [URL]
        let key: String
        let compilerVersion: String
    }

    private func inputs() throws -> Inputs {
        let compilerDescription = try Self.run(["swiftc", "--version"])
        let sdkVersion = try Self.run(["--show-sdk-version"]).trimmingCharacters(in: .whitespacesAndNewlines)
        let dependencySources = try swiftFiles(of: dependencyModuleName)
        let fixtureSources = try swiftFiles(of: fixtureModuleName)
        let key = try Self.key(
            sources: dependencySources + fixtureSources,
            relativeTo: sourceRoot,
            facts: Self.compilerArguments + Self.recipeFacts(fixtureModuleName: fixtureModuleName, dependencyModuleName: dependencyModuleName) + [compilerDescription, sdkVersion]
        )
        return Inputs(dependencySources: dependencySources, fixtureSources: fixtureSources, key: key, compilerVersion: Self.majorMinorVersion(in: compilerDescription))
    }

    /// The directory the current sources and toolchain build into, and the
    /// lock file a build of it holds.
    package func cacheLocation() throws -> (directory: URL, lockFile: URL) {
        let key = try inputs().key
        return (cacheRoot.appendingPathComponent(key, isDirectory: true), cacheRoot.appendingPathComponent("\(key).lock"))
    }

    /// Builds the products if no build of the current key exists, and
    /// reports whether this call built them.
    package func products() throws -> (products: Products, didBuild: Bool) {
        let inputs = try inputs()
        let dependencySources = inputs.dependencySources
        let fixtureSources = inputs.fixtureSources
        let key = inputs.key
        let directory = cacheRoot.appendingPathComponent(key, isDirectory: true)
        let compilerVersion = inputs.compilerVersion
        let products = Products(
            fixtureBinary: Self.binary(of: fixtureModuleName, in: directory),
            dependencyBinary: Self.binary(of: dependencyModuleName, in: directory),
            compilerVersion: compilerVersion,
            directory: directory
        )

        let inProcessLock = Self.inProcessLock(for: cacheRoot)
        inProcessLock.lock()
        defer { inProcessLock.unlock() }
        defer { if Self.isComplete(directory) { linkLatest(to: directory) } }
        if Self.isComplete(directory) { return (Self.reportingRecordedCompiler(of: products), false) }

        try FileManager.default.createDirectory(at: cacheRoot, withIntermediateDirectories: true)
        let lockDescriptor = open(cacheRoot.appendingPathComponent("\(key).lock").path, O_CREAT | O_RDWR, 0o644)
        guard lockDescriptor >= 0 else { throw BuildError.toolFailed(command: "open lock file", output: String(cString: strerror(errno))) }
        defer { close(lockDescriptor) }
        guard flock(lockDescriptor, LOCK_EX) == 0 else {
            throw BuildError.toolFailed(command: "flock \(key).lock", output: String(cString: strerror(errno)))
        }
        defer { flock(lockDescriptor, LOCK_UN) }
        if Self.isComplete(directory) { return (Self.reportingRecordedCompiler(of: products), false) }

        // Holding the key's lock, no other build of this key is running: a
        // scratch directory of it is what a killed build left behind.
        let leftoverPrefix = "\(key).partial-"
        for leftover in (try? FileManager.default.contentsOfDirectory(atPath: cacheRoot.path)) ?? [] where leftover.hasPrefix(leftoverPrefix) {
            try? FileManager.default.removeItem(at: cacheRoot.appendingPathComponent(leftover))
        }
        let scratch = cacheRoot.appendingPathComponent("\(key).partial-\(getpid())-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        try build(into: scratch, dependencySources: dependencySources, fixtureSources: fixtureSources, failureLog: cacheRoot.appendingPathComponent("\(key).failure.log"))
        try compilerVersion.write(to: scratch.appendingPathComponent("compiler-version.txt"), atomically: true, encoding: .utf8)
        // A directory of this key without `compiler-version.txt` is not one
        // this type completed — a copy interrupted half way, say — and would
        // make the move fail on every run until removed.
        if FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
        try FileManager.default.moveItem(at: scratch, to: directory)
        return (products, true)
    }

    // MARK: - Building

    private func build(into scratch: URL, dependencySources: [URL], fixtureSources: [URL], failureLog: URL) throws {
        let fileManager = FileManager.default
        let modules = scratch.appendingPathComponent("Modules", isDirectory: true)
        try fileManager.createDirectory(at: modules, withIntermediateDirectories: true)

        let dependencyBinary = Self.binary(of: dependencyModuleName, in: scratch)
        try fileManager.createDirectory(at: dependencyBinary.deletingLastPathComponent(), withIntermediateDirectories: true)
        try compile(
            product: dependencyModuleName,
            arguments: ["-emit-library", "-module-name", dependencyModuleName]
                + Self.compilerArguments
                + ["-emit-module", "-emit-module-path", modules.appendingPathComponent("\(dependencyModuleName).swiftmodule").path]
                + dependencySources.map(\.path)
                + ["-o", dependencyBinary.path]
                + Self.installNameArguments(for: dependencyModuleName),
            failureLog: failureLog
        )

        let fixtureBinary = Self.binary(of: fixtureModuleName, in: scratch)
        try fileManager.createDirectory(at: fixtureBinary.deletingLastPathComponent(), withIntermediateDirectories: true)
        try compile(
            product: fixtureModuleName,
            arguments: ["-emit-library", "-module-name", fixtureModuleName]
                + Self.compilerArguments
                + ["-I", modules.path]
                + fixtureSources.map(\.path)
                + [dependencyBinary.path, "-o", fixtureBinary.path]
                + Self.installNameArguments(for: fixtureModuleName)
                + Self.fixtureOnlyLinkArguments,
            failureLog: failureLog
        )

        try Self.linkFrameworkVersion(of: dependencyModuleName, in: scratch)
        try Self.linkFrameworkVersion(of: fixtureModuleName, in: scratch)
        let embeddedFrameworks = fixtureBinary.deletingLastPathComponent().appendingPathComponent("Frameworks", isDirectory: true)
        try fileManager.createDirectory(at: embeddedFrameworks, withIntermediateDirectories: true)
        try fileManager.copyItem(
            at: scratch.appendingPathComponent("\(dependencyModuleName).framework"),
            to: embeddedFrameworks.appendingPathComponent("\(dependencyModuleName).framework")
        )
    }

    private func compile(product: String, arguments: [String], failureLog: URL) throws {
        let (status, output) = Self.execute(["swiftc"] + arguments)
        guard status == 0 else {
            try? output.write(to: failureLog, atomically: true, encoding: .utf8)
            throw BuildError.compilationFailed(product: product, log: failureLog, output: output)
        }
    }

    private static func installNameArguments(for moduleName: String) -> [String] {
        ["-Xlinker", "-install_name", "-Xlinker", "@rpath/\(moduleName).framework/Versions/A/\(moduleName)", "-Xlinker", "-reproducible"]
    }

    private static func binary(of moduleName: String, in directory: URL) -> URL {
        directory.appendingPathComponent("\(moduleName).framework/Versions/A/\(moduleName)")
    }

    /// `Versions/Current → A` and the top-level `<Name> → Versions/Current/<Name>`.
    private static func linkFrameworkVersion(of moduleName: String, in directory: URL) throws {
        let framework = directory.appendingPathComponent("\(moduleName).framework", isDirectory: true)
        try FileManager.default.createSymbolicLink(atPath: framework.appendingPathComponent("Versions/Current").path, withDestinationPath: "A")
        try FileManager.default.createSymbolicLink(atPath: framework.appendingPathComponent(moduleName).path, withDestinationPath: "Versions/Current/\(moduleName)")
    }

    /// `<cache>/latest → <key>`: the build a person runs `swift-section` on
    /// by hand. Replaced atomically; a reader that raced another toolchain's
    /// build may find the other one there, which is all the link promises.
    private func linkLatest(to directory: URL) {
        let latest = cacheRoot.appendingPathComponent("latest")
        let temporaryLink = cacheRoot.appendingPathComponent("latest.\(getpid()).\(UUID().uuidString)")
        guard (try? FileManager.default.createSymbolicLink(atPath: temporaryLink.path, withDestinationPath: directory.lastPathComponent)) != nil else { return }
        if rename(temporaryLink.path, latest.path) != 0 {
            try? FileManager.default.removeItem(at: temporaryLink)
        }
    }

    /// The products of a build already on disk, reporting the compiler its
    /// `compiler-version.txt` records. That is the running compiler's in
    /// every build this type makes — the key hashes the compiler — but a
    /// build placed under a key by hand (a fixture built by another
    /// toolchain, to record that toolchain's snapshots) says which it is.
    private static func reportingRecordedCompiler(of products: Products) -> Products {
        let recorded = try? String(contentsOf: products.directory.appendingPathComponent("compiler-version.txt"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let recorded, !recorded.isEmpty else { return products }
        return Products(fixtureBinary: products.fixtureBinary, dependencyBinary: products.dependencyBinary, compilerVersion: recorded, directory: products.directory)
    }

    private static func isComplete(_ directory: URL) -> Bool {
        FileManager.default.fileExists(atPath: directory.appendingPathComponent("compiler-version.txt").path)
    }

    // MARK: - Key

    private func swiftFiles(of moduleName: String) throws -> [URL] {
        let directory = sourceRoot.appendingPathComponent(moduleName, isDirectory: true)
        guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil) else {
            throw BuildError.toolFailed(command: "list \(directory.path)", output: "no such directory")
        }
        var files: [URL] = []
        while let url = enumerator.nextObject() as? URL {
            if url.pathExtension == "swift" { files.append(url) }
        }
        // Case-insensitively, the order Xcode passed them in: the objects
        // link in this order, which decides symbol order.
        return files.sorted { $0.path.lowercased() < $1.path.lowercased() }
    }

    private static func key(sources: [URL], relativeTo root: URL, facts: [String]) throws -> String {
        var hasher = SHA256()
        for fact in facts {
            hasher.update(data: Data(fact.utf8))
            hasher.update(data: Data([0]))
        }
        let rootPath = root.standardizedFileURL.path
        for source in sources {
            let relativePath = String(source.standardizedFileURL.path.dropFirst(rootPath.count))
            hasher.update(data: Data(relativePath.utf8))
            hasher.update(data: Data([0]))
            hasher.update(data: try Data(contentsOf: source))
            hasher.update(data: Data([0]))
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined().prefix(24).description
    }

    /// `6.4` out of `… Apple Swift version 6.4.2 (swiftlang-…) …`.
    static func majorMinorVersion(in compilerDescription: String) -> String {
        guard let range = compilerDescription.range(of: "Swift version ") else { return "unknown" }
        let numbers = compilerDescription[range.upperBound...].prefix { $0.isNumber || $0 == "." }.split(separator: ".")
        return numbers.prefix(2).joined(separator: ".")
    }

    // MARK: - Running tools

    private static func run(_ arguments: [String]) throws -> String {
        let (status, output) = execute(arguments)
        guard status == 0 else { throw BuildError.toolFailed(command: "xcrun " + arguments.joined(separator: " "), output: output) }
        return output
    }

    /// Runs `xcrun <arguments>`, its standard output and error merged.
    private static func execute(_ arguments: [String]) -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
        } catch {
            return (-1, String(describing: error))
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}

/// The in-process locks of `SwiftFixtureBuild`, one per cache
/// directory, created on first use.
private final class InProcessLockTable: @unchecked Sendable {
    private let tableLock = NSLock()
    private var locks: [String: NSLock] = [:]

    func lock(for cachePath: String) -> NSLock {
        tableLock.lock()
        defer { tableLock.unlock() }
        if let lock = locks[cachePath] { return lock }
        let lock = NSLock()
        locks[cachePath] = lock
        return lock
    }
}
