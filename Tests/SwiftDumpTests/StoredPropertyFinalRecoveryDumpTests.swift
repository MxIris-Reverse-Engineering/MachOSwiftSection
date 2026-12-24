import Foundation
import Testing
import MachOKit
import MachOFoundation
import Demangling
import MachOSwiftSection
@testable import SwiftDump
import SwiftDeclarationRendering
import Semantic
import SwiftSectionTestingSupport
import SwiftSectionFixtureSupport

/// An `@objc dynamic` stored property has no vtable entry, as a `final` one
/// has none; what tells them apart is the `@objc`. The dump read it off the
/// `To` thunk symbols alone, which every OS framework strips, and printed
/// `final var progress` there. The class's ObjC method table still names the
/// property's accessors.
@Suite(.serialized)
struct StoredPropertyFinalRecoveryDumpTests {
    private static let fixtureSource = """
    import Foundation

    public class StoredPropertyWidget: NSObject {
        @objc public var count: Int = 0
        @objc public dynamic var progress: Int = 0
        public final var finalCount: Int = 0
        // An `@objc` method of the property's name makes the property no less
        // `final`: SwiftUI's `PasteboardDataProvider` has both an
        // `operationQueue` and an `@objc func operationQueue(for:)`.
        public final var queue: Int = 0
        @objc public func queue(for provider: Int) -> Int { provider }
        public override init() { super.init() }
    }
    """

    private func dump(stripped isStripped: Bool) async throws -> String {
        let libraryURL = try FixtureCompiler.shared.dynamicLibrary(
            named: "StoredPropertyFinalRecoveryFixture",
            language: .swift,
            source: Self.fixtureSource,
            arguments: ["-swift-version", "5", "-Onone", "-framework", "Foundation"]
        )
        let machOFile = try HostSlice.machOFile(at: isStripped ? CompiledFixtureCopies.strippedCopy(of: libraryURL) : libraryURL)
        for typeContextDescriptor in try machOFile.swift.typeContextDescriptors {
            guard case .class(let classDescriptor) = typeContextDescriptor else { continue }
            let classType = try Class(descriptor: classDescriptor, in: machOFile.context)
            return try await classType.dump(using: .demangleOptions(.default), in: machOFile).string
        }
        Issue.record("the fixture has no class")
        return ""
    }

    @Test(arguments: [false, true])
    func anObjCDynamicStoredPropertyIsNotFinal(isStripped: Bool) async throws {
        let output = try await dump(stripped: isStripped)
        let lines = output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        #expect(lines.contains("var count: Swift.Int"), "\(output)")
        #expect(lines.contains("var progress: Swift.Int"), "\(output)")
        #expect(lines.contains("final var finalCount: Swift.Int"), "\(output)")
        #expect(lines.contains("final var queue: Swift.Int"), "\(output)")
    }
}
