import Foundation
import Testing
@testable import MachOSwiftSection
@testable import SwiftSectionTestingSupport
import SwiftSectionFixtureSupport

/// Fixture-based Suite for `MetadataRequest`.
///
/// `MetadataRequest` is a `MutableFlagSet` packing `state` (8 bits) and
/// the runtime's `NonBlocking_bit` (bit 8) into a single `Int` raw value.
/// The bit says NON-blocking (`swift/ABI/MetadataValues.h`): a raw value
/// of 0 is a blocking request for complete metadata, the one compiled code
/// passes for `T.self`, and `isBlocking` is the bit's negation. Bit-packing
/// invariants are reader-independent — there is no Mach-O serialised
/// presence — but Phase C5 wraps each test in `usingInProcessOnly` so
/// the suite is classified as `.inProcessOnly` by the behavior scanner
/// (rather than `.sentinel`). The `InProcessContext` is unused; the
/// assertions exercise the flag-set bit-packing accessors directly.
@Suite
final class MetadataRequestTests: MachOSwiftSectionFixtureTests, HandWrittenCoverage, @unchecked Sendable {
    static let testedTypeName = "MetadataRequest"
    static let coveredMemberNames: Set<String> = ["completeAndBlocking", "init", "init(rawValue:)", "init(state:isBlocking:)", "isBlocking", "rawValue", "state"]

    /// Default `init()` produces a zero-valued request, which the runtime
    /// reads as `.complete` and blocking.
    @Test("init") func defaultInitializer() async throws {
        _ = try usingInProcessOnly { _ in
            let request = MetadataRequest()
            #expect(request.rawValue == 0)
            #expect(request.state == .complete)
            #expect(request.isBlocking == true)
            return request.rawValue
        }
    }

    /// `init(rawValue:)` accepts a raw integer; the projected `state` and
    /// `isBlocking` decode from the bit fields.
    @Test("init(rawValue:)") func initializerWithRawValue() async throws {
        _ = try usingInProcessOnly { _ in
            let raw = 0x3F
            let request = MetadataRequest(rawValue: raw)
            #expect(request.rawValue == raw)
            #expect(request.state == .layoutComplete)
            #expect(request.isBlocking == true)
            let nonBlockingRequest = MetadataRequest(rawValue: 0x13F)
            #expect(nonBlockingRequest.state == .layoutComplete)
            #expect(nonBlockingRequest.isBlocking == false)
            return request.rawValue
        }
    }

    /// `init(state:isBlocking:)` constructs a request with explicit fields.
    @Test("init(state:isBlocking:)") func initializerWithStateAndBlocking() async throws {
        _ = try usingInProcessOnly { _ in
            let request = MetadataRequest(state: .complete, isBlocking: true)
            #expect(request.state == .complete)
            #expect(request.isBlocking == true)
            #expect(request.rawValue == 0)
            let nonBlockingRequest = MetadataRequest(state: .abstract, isBlocking: false)
            #expect(nonBlockingRequest.state == .abstract)
            #expect(nonBlockingRequest.isBlocking == false)
            #expect(nonBlockingRequest.rawValue == 0x1FF)
            return request.rawValue
        }
    }

    /// `completeAndBlocking` is the static convenience constructor.
    @Test func completeAndBlocking() async throws {
        _ = try usingInProcessOnly { _ in
            let request = MetadataRequest.completeAndBlocking
            #expect(request.state == .complete)
            #expect(request.isBlocking == true)
            #expect(request.rawValue == 0)
            return request.rawValue
        }
    }

    /// `state` setter writes the 8-bit field at offset 0.
    @Test func state() async throws {
        _ = try usingInProcessOnly { _ in
            var request = MetadataRequest()
            request.state = .abstract
            #expect(request.state == .abstract)
            #expect(request.rawValue == 0xFF)
            return request.rawValue
        }
    }

    /// `isBlocking` setter writes the negation of the bit at offset 8, the
    /// runtime's `NonBlocking_bit`.
    @Test func isBlocking() async throws {
        _ = try usingInProcessOnly { _ in
            var request = MetadataRequest()
            request.isBlocking = false
            #expect(request.isBlocking == false)
            #expect(request.rawValue == 0x100)
            request.isBlocking = true
            #expect(request.isBlocking == true)
            #expect(request.rawValue == 0)
            return request.rawValue
        }
    }

    /// `rawValue` projects the underlying integer; setter (inherited from
    /// `MutableFlagSet`) is exercised via `state`/`isBlocking` setters
    /// above.
    @Test func rawValue() async throws {
        _ = try usingInProcessOnly { _ in
            let request = MetadataRequest(rawValue: 0x42)
            #expect(request.rawValue == 0x42)
            return request.rawValue
        }
    }
}
