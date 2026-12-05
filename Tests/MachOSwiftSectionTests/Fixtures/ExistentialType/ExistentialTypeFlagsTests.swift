import Foundation
import Testing
@testable import MachOSwiftSection
@testable import SwiftSectionTestingSupport
import SwiftSectionFixtureSupport

/// Fixture-based Suite for `ExistentialTypeFlags`.
///
/// Phase C3: real InProcess test against the flags slice of stdlib
/// existentials. Two metadata sources are used:
///
///   - `Any.self` flags (`0x80000000`) — anchor `rawValue`,
///     `init(rawValue:)`, `numberOfWitnessTables` (0),
///     `hasSuperclassConstraint` (false), `specialProtocol` (`.none`).
///
///   - `AnyObject.self` flags (`0x0`) — anchor `classConstraint` (`.class`);
///     `Any.self` reading `.any` is pinned by `FlagWordDecodingTests`.
@Suite
final class ExistentialTypeFlagsTests: MachOSwiftSectionFixtureTests, HandWrittenCoverage, @unchecked Sendable {
    static let testedTypeName = "ExistentialTypeFlags"
    static let coveredMemberNames: Set<String> = ["classConstraint", "hasSuperclassConstraint", "init(rawValue:)", "numberOfWitnessTables", "rawValue", "specialProtocol"]

    @Test("init(rawValue:)") func initializer() async throws {
        let result = try usingInProcessOnly { context in
            let metadata = try ExistentialTypeMetadata.resolve(at: InProcessMetadataPicker.stdlibAnyExistential, in: context)
            return ExistentialTypeFlags(rawValue: metadata.layout.flags.rawValue).rawValue
        }
        #expect(result == 0x8000_0000)
    }

    @Test func rawValue() async throws {
        let result = try usingInProcessOnly { context in
            try ExistentialTypeMetadata.resolve(at: InProcessMetadataPicker.stdlibAnyExistential, in: context)
                .layout.flags.rawValue
        }
        #expect(result == 0x8000_0000)
    }

    @Test func numberOfWitnessTables() async throws {
        let result = try usingInProcessOnly { context in
            try ExistentialTypeMetadata.resolve(at: InProcessMetadataPicker.stdlibAnyExistential, in: context)
                .layout.flags.numberOfWitnessTables
        }
        #expect(result == 0)
    }

    @Test func classConstraint() async throws {
        // `AnyObject.self` flags decode to `classConstraint == .class`.
        // `Any.self` reads `.any`; `FlagWordDecodingTests` pins that.
        let result = try usingInProcessOnly { context in
            try ExistentialTypeMetadata.resolve(at: InProcessMetadataPicker.stdlibAnyObjectExistential, in: context)
                .layout.flags.classConstraint.rawValue
        }
        #expect(result == 0)
    }

    @Test func hasSuperclassConstraint() async throws {
        let result = try usingInProcessOnly { context in
            try ExistentialTypeMetadata.resolve(at: InProcessMetadataPicker.stdlibAnyExistential, in: context)
                .layout.flags.hasSuperclassConstraint
        }
        #expect(result == false)
    }

    @Test func specialProtocol() async throws {
        let result = try usingInProcessOnly { context in
            try ExistentialTypeMetadata.resolve(at: InProcessMetadataPicker.stdlibAnyExistential, in: context)
                .layout.flags.specialProtocol?.rawValue
        }
        #expect(result == 0)
    }
}
