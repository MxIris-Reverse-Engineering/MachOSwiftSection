import Foundation
import Testing
import SwiftSectionFixtureSupport

/// Building the SwiftFixture fixture at test time: once per source and
/// compiler, shared across processes, laid out as the frameworks the tests
/// have always read. Most tests build two one-file probe modules shaped like
/// the fixture (a module linking and embedding its dependency), which compile in a
/// second or two; the exit test reads the real fixture. Each probe builds
/// into its own cache, and in-process locks are per cache, so the waiting
/// build in `twoProcessesBuildingAtOnceShareOneProduct` can only be held up
/// by the `flock` the test holds; serialized all the same, to keep the
/// probes' compiles from competing.
@Suite(.serialized)
struct SwiftFixtureBuildTests {
    private static let fixtureModuleName = "FixtureBuildProbe"
    private static let dependencyModuleName = "FixtureBuildProbeDependency"

    private static let dependencySource = """
    public struct ProbeDependencyValue {
        public var value: Int
        public init(value: Int) { self.value = value }
    }
    """

    private static let fixtureSource = """
    import FixtureBuildProbeDependency

    public struct ProbeValue {
        public var dependency: ProbeDependencyValue
    }

    public final class ProbeClass {}
    """

    /// A source root holding the two probe modules, and an empty cache.
    private func makeProbe(fixtureSource: String = Self.fixtureSource) throws -> SwiftFixtureBuild {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("SwiftFixtureBuildTests-\(UUID().uuidString)", isDirectory: true)
        for (moduleName, source) in [(Self.dependencyModuleName, Self.dependencySource), (Self.fixtureModuleName, fixtureSource)] {
            let directory = root.appendingPathComponent("Sources/\(moduleName)", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try source.write(to: directory.appendingPathComponent("\(moduleName).swift"), atomically: true, encoding: .utf8)
        }
        return SwiftFixtureBuild(
            sourceRoot: root.appendingPathComponent("Sources", isDirectory: true),
            cacheRoot: root.appendingPathComponent("Cache", isDirectory: true),
            fixtureModuleName: Self.fixtureModuleName,
            dependencyModuleName: Self.dependencyModuleName
        )
    }

    private func removeProbe(_ build: SwiftFixtureBuild) {
        try? FileManager.default.removeItem(at: build.sourceRoot.deletingLastPathComponent())
    }

    private func otool(_ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = ["otool"] + arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    @Test func theFixtureIsBuiltOnceForOneSourceAndCompiler() throws {
        let build = try makeProbe()
        defer { removeProbe(build) }

        let first = try build.products()
        let second = try build.products()

        #expect(first.didBuild)
        #expect(!second.didBuild)
        #expect(first.products == second.products)
        #expect(FileManager.default.fileExists(atPath: first.products.fixtureBinary.path))
    }

    @Test func theLatestLinkLeadsToTheLastBuild() throws {
        let build = try makeProbe()
        defer { removeProbe(build) }

        let products = try build.products().products

        let latest = build.cacheRoot.appendingPathComponent("latest")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: latest.path) == products.directory.lastPathComponent)
    }

    @Test func aChangedSourceFileBuildsUnderANewKey() throws {
        let build = try makeProbe()
        defer { removeProbe(build) }
        let before = try build.products().products

        let fixtureFile = build.sourceRoot.appendingPathComponent("\(Self.fixtureModuleName)/\(Self.fixtureModuleName).swift")
        try (Self.fixtureSource + "\npublic enum ProbeAddedEnum { case added }\n").write(to: fixtureFile, atomically: true, encoding: .utf8)
        let after = try build.products()

        #expect(after.didBuild)
        #expect(after.products.directory != before.directory)
    }

    @Test func twoProcessesBuildingAtOnceShareOneProduct() throws {
        let build = try makeProbe()
        defer { removeProbe(build) }
        let location = try build.cacheLocation()

        // Another process holds the key's lock while it builds.
        try FileManager.default.createDirectory(at: build.cacheRoot, withIntermediateDirectories: true)
        let lockDescriptor = open(location.lockFile.path, O_CREAT | O_RDWR, 0o644)
        try #require(lockDescriptor >= 0)
        flock(lockDescriptor, LOCK_EX)

        let finished = DispatchSemaphore(value: 0)
        let outcome = OutcomeBox()
        Thread {
            outcome.value = Result { try build.products().didBuild }
            finished.signal()
        }.start()

        #expect(finished.wait(timeout: .now() + 1) == .timedOut, "the build must wait for the other process's lock")

        // The other process finishes: its product is in place, then it unlocks.
        try FileManager.default.createDirectory(at: location.directory, withIntermediateDirectories: true)
        try "6.4".write(to: location.directory.appendingPathComponent("compiler-version.txt"), atomically: true, encoding: .utf8)
        flock(lockDescriptor, LOCK_UN)
        close(lockDescriptor)

        #expect(finished.wait(timeout: .now() + 60) == .success)
        #expect(try outcome.value?.get() == false, "the waiting build reuses the product instead of building again")
    }

    @Test func aScratchDirectoryAKilledBuildLeftIsRemoved() throws {
        let build = try makeProbe()
        defer { removeProbe(build) }
        let key = try build.cacheLocation().lockFile.deletingPathExtension().lastPathComponent
        let leftover = build.cacheRoot.appendingPathComponent("\(key).partial-99999-left-by-a-killed-build", isDirectory: true)
        try FileManager.default.createDirectory(at: leftover, withIntermediateDirectories: true)

        _ = try build.products()

        #expect(!FileManager.default.fileExists(atPath: leftover.path))
    }

    @Test func anIncompleteDirectoryOfTheKeyIsBuiltOver() throws {
        let build = try makeProbe()
        defer { removeProbe(build) }
        let location = try build.cacheLocation()
        // A copy interrupted half way: the key's directory, without the
        // `compiler-version.txt` a completed build writes last.
        try FileManager.default.createDirectory(at: location.directory, withIntermediateDirectories: true)
        try "partial".write(to: location.directory.appendingPathComponent("leftover"), atomically: true, encoding: .utf8)

        let outcome = try build.products()

        #expect(outcome.didBuild)
        #expect(FileManager.default.fileExists(atPath: outcome.products.fixtureBinary.path))
        #expect(!FileManager.default.fileExists(atPath: location.directory.appendingPathComponent("leftover").path))
    }

    @Test func theDependencyIsEmbeddedInTheFixtureFramework() throws {
        let build = try makeProbe()
        defer { removeProbe(build) }
        let products = try build.products().products

        let embedded = products.fixtureBinary.deletingLastPathComponent()
            .appendingPathComponent("Frameworks/\(Self.dependencyModuleName).framework/Versions/A/\(Self.dependencyModuleName)")
        #expect(FileManager.default.fileExists(atPath: embedded.path))
        #expect(FileManager.default.fileExists(atPath: products.dependencyBinary.path))
        let topLevelLink = products.fixtureBinary
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(Self.fixtureModuleName)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: topLevelLink.path) == "Versions/Current/\(Self.fixtureModuleName)")
    }

    @Test func theInstallNamesMatchTheFrameworkLayout() throws {
        let build = try makeProbe()
        defer { removeProbe(build) }
        let products = try build.products().products

        let fixtureIdentity = try otool(["-D", products.fixtureBinary.path])
        let fixtureDependencies = try otool(["-L", products.fixtureBinary.path])
        let fixtureLoadCommands = try otool(["-l", products.fixtureBinary.path])

        #expect(fixtureIdentity.contains("@rpath/\(Self.fixtureModuleName).framework/Versions/A/\(Self.fixtureModuleName)"))
        #expect(fixtureDependencies.contains("@rpath/\(Self.dependencyModuleName).framework/Versions/A/\(Self.dependencyModuleName)"))
        #expect(fixtureLoadCommands.contains("@loader_path/Frameworks"))
    }

    @Test func aCompileErrorReachesTheBuildError() throws {
        let build = try makeProbe(fixtureSource: "public struct Broken { let value: NoSuchType }")
        defer { removeProbe(build) }

        let error = #expect(throws: SwiftFixtureBuild.BuildError.self) { try build.products() }

        #expect(String(describing: error).contains("NoSuchType"))
    }

    @Test func theCacheDirectoryFollowsTheEnvironmentVariable() {
        let standard = SwiftFixtureBuild.standard(environment: ["SWIFT_FIXTURE_CACHE": "/tmp/somewhere-else"])
        let defaulted = SwiftFixtureBuild.standard(environment: [:])

        #expect(standard.cacheRoot.path == "/tmp/somewhere-else")
        #expect(defaulted.cacheRoot.path.hasSuffix("Tests/Projects/SwiftFixture/.build"))
    }

    @Test func anExitTestChildReusesTheCachedFixture() async throws {
        _ = try SwiftFixtureBuild.standard().products()

        await #expect(processExitsWith: .success) {
            guard let outcome = try? SwiftFixtureBuild.standard().products(), !outcome.didBuild else {
                exit(1)
            }
        }
    }
}

private final class OutcomeBox: @unchecked Sendable {
    var value: Result<Bool, any Error>?
}
