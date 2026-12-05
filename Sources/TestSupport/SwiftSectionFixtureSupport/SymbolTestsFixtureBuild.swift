import Foundation
import CryptoKit

/// Builds the SymbolTests fixture — `SymbolTestsHelper.framework` and
/// `SymbolTestsCore.framework`, the Helper embedded in the Core — with the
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
/// The cache lives under `Tests/Projects/SymbolTests/.build/` unless
/// `SYMBOL_TESTS_FIXTURE_CACHE` names another directory; an agent points it
/// into its own build directory.
package struct SymbolTestsFixtureBuild: Sendable {
    package struct Products: Sendable, Equatable {
        /// `…/SymbolTestsCore.framework/Versions/A/SymbolTestsCore`.
        package let coreBinary: URL
        /// The top-level copy: `…/SymbolTestsHelper.framework/Versions/A/SymbolTestsHelper`.
        package let helperBinary: URL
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

    /// The products named `coreModuleName` and `helperModuleName`, built from
    /// the `.swift` files of the directories of those names under `sourceRoot`.
    package let sourceRoot: URL
    package let cacheRoot: URL
    package let coreModuleName: String
    package let helperModuleName: String

    package init(sourceRoot: URL, cacheRoot: URL, coreModuleName: String = "SymbolTestsCore", helperModuleName: String = "SymbolTestsHelper") {
        self.sourceRoot = sourceRoot
        self.cacheRoot = cacheRoot
        self.coreModuleName = coreModuleName
        self.helperModuleName = helperModuleName
    }

    /// The package root, three levels above this file (`AGENTS.md` on
    /// `Sources/` grouping and `#filePath`).
    package static let packageRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent() // SwiftSectionFixtureSupport
        .deletingLastPathComponent() // TestSupport
        .deletingLastPathComponent() // Sources
        .deletingLastPathComponent()

    /// The fixture the tests read.
    package static func standard(environment: [String: String] = ProcessInfo.processInfo.environment) -> SymbolTestsFixtureBuild {
        let sourceRoot = packageRoot.appendingPathComponent("Tests/Projects/SymbolTests")
        let cacheRoot = environment["SYMBOL_TESTS_FIXTURE_CACHE"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? sourceRoot.appendingPathComponent(".build", isDirectory: true)
        return SymbolTestsFixtureBuild(sourceRoot: sourceRoot, cacheRoot: cacheRoot)
    }

    /// The standard fixture's products, built at most once per process; a
    /// failure is remembered too, so every reader reports the same one.
    package static let standardProducts: Result<Products, any Error> = Result { try standard().products().products }

    /// The arguments every build passes to `swiftc`, mirroring what the
    /// SymbolTests Xcode project used to: optimized whole-module, library
    /// evolution, Swift 5 mode with the upcoming features of
    /// `SWIFT_APPROACHABLE_CONCURRENCY`, macOS 26, and `-g` — the STABS
    /// entries keep members in source order in the dump snapshots.
    package static let compilerArguments: [String] = [
        "-O", "-whole-module-optimization", "-enable-library-evolution", "-disable-cmo",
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

    private static let inProcessLock = NSLock()

    /// What one build depends on: the sources, and the key they hash to with
    /// the compiler and SDK.
    private struct Inputs {
        let helperSources: [URL]
        let coreSources: [URL]
        let key: String
        let compilerVersion: String
    }

    private func inputs() throws -> Inputs {
        let compilerDescription = try Self.run(["swiftc", "--version"])
        let sdkVersion = try Self.run(["--show-sdk-version"]).trimmingCharacters(in: .whitespacesAndNewlines)
        let helperSources = try swiftFiles(of: helperModuleName)
        let coreSources = try swiftFiles(of: coreModuleName)
        let key = try Self.key(
            sources: helperSources + coreSources,
            relativeTo: sourceRoot,
            facts: Self.compilerArguments + [coreModuleName, helperModuleName, compilerDescription, sdkVersion]
        )
        return Inputs(helperSources: helperSources, coreSources: coreSources, key: key, compilerVersion: Self.majorMinorVersion(in: compilerDescription))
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
        let helperSources = inputs.helperSources
        let coreSources = inputs.coreSources
        let key = inputs.key
        let directory = cacheRoot.appendingPathComponent(key, isDirectory: true)
        let compilerVersion = inputs.compilerVersion
        let products = Products(
            coreBinary: Self.binary(of: coreModuleName, in: directory),
            helperBinary: Self.binary(of: helperModuleName, in: directory),
            compilerVersion: compilerVersion,
            directory: directory
        )

        Self.inProcessLock.lock()
        defer { Self.inProcessLock.unlock() }
        if Self.isComplete(directory) { return (products, false) }

        try FileManager.default.createDirectory(at: cacheRoot, withIntermediateDirectories: true)
        let lockDescriptor = open(cacheRoot.appendingPathComponent("\(key).lock").path, O_CREAT | O_RDWR, 0o644)
        guard lockDescriptor >= 0 else { throw BuildError.toolFailed(command: "open lock file", output: String(cString: strerror(errno))) }
        defer { close(lockDescriptor) }
        flock(lockDescriptor, LOCK_EX)
        defer { flock(lockDescriptor, LOCK_UN) }
        if Self.isComplete(directory) { return (products, false) }

        let scratch = cacheRoot.appendingPathComponent("\(key).partial-\(getpid())-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        try build(into: scratch, helperSources: helperSources, coreSources: coreSources, failureLog: cacheRoot.appendingPathComponent("\(key).failure.log"))
        try compilerVersion.write(to: scratch.appendingPathComponent("compiler-version.txt"), atomically: true, encoding: .utf8)
        try FileManager.default.moveItem(at: scratch, to: directory)
        return (products, true)
    }

    // MARK: - Building

    private func build(into scratch: URL, helperSources: [URL], coreSources: [URL], failureLog: URL) throws {
        let fileManager = FileManager.default
        let modules = scratch.appendingPathComponent("Modules", isDirectory: true)
        try fileManager.createDirectory(at: modules, withIntermediateDirectories: true)

        let helperBinary = Self.binary(of: helperModuleName, in: scratch)
        try fileManager.createDirectory(at: helperBinary.deletingLastPathComponent(), withIntermediateDirectories: true)
        try compile(
            product: helperModuleName,
            arguments: ["-emit-library", "-module-name", helperModuleName]
                + Self.compilerArguments
                + ["-emit-module", "-emit-module-path", modules.appendingPathComponent("\(helperModuleName).swiftmodule").path]
                + helperSources.map(\.path)
                + ["-o", helperBinary.path]
                + Self.installNameArguments(for: helperModuleName),
            failureLog: failureLog
        )

        let coreBinary = Self.binary(of: coreModuleName, in: scratch)
        try fileManager.createDirectory(at: coreBinary.deletingLastPathComponent(), withIntermediateDirectories: true)
        try compile(
            product: coreModuleName,
            arguments: ["-emit-library", "-module-name", coreModuleName]
                + Self.compilerArguments
                + ["-I", modules.path]
                + coreSources.map(\.path)
                + [helperBinary.path, "-o", coreBinary.path]
                + Self.installNameArguments(for: coreModuleName)
                + ["-Xlinker", "-rpath", "-Xlinker", "@loader_path/Frameworks"],
            failureLog: failureLog
        )

        try Self.linkFrameworkVersion(of: helperModuleName, in: scratch)
        try Self.linkFrameworkVersion(of: coreModuleName, in: scratch)
        let embeddedFrameworks = coreBinary.deletingLastPathComponent().appendingPathComponent("Frameworks", isDirectory: true)
        try fileManager.createDirectory(at: embeddedFrameworks, withIntermediateDirectories: true)
        try fileManager.copyItem(
            at: scratch.appendingPathComponent("\(helperModuleName).framework"),
            to: embeddedFrameworks.appendingPathComponent("\(helperModuleName).framework")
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
        return files.sorted { $0.path < $1.path }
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
