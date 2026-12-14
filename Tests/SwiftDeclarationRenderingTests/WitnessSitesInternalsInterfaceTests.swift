import Foundation
import Testing
import MachOKit
import MachOSwiftSection
@_spi(Internals) import SwiftDeclarationRendering
@_spi(Internals) import SwiftInspection
import SwiftSectionFixtureSupport

// The witness sites and the process-scoped memo probe are read by a package
// outside this one: the cross-reference analysis that builds the dump's
// witness provider moved out (evolution proposal
// `move-disassembly-from-open-source-packages`). A test target of this package
// sees `package` declarations anyway, so these reads go through public
// inlinable bodies, which — like code of another package — may name what is
// public or SPI but never what is `package`: the file stops compiling if a
// member falls back to `package`.

/// Every function-kind witness site of `conformance` with the entries a
/// provider would be asked about.
@_spi(Internals) @inlinable
public func witnessSitesThroughTheInternalsInterface(of conformance: ProtocolConformance, in machOFile: MachOFile) -> [(site: WitnessSite, entryCandidates: [UInt64])] {
    ConformanceWitnessSites.sites(of: conformance, in: machOFile).map { site in
        let address: UInt64
        switch site.location {
        case .slot(let slotAddress):
            address = slotAddress
        case .record(let recordAddress):
            address = recordAddress
        }
        let rebuiltSite = WitnessSite(location: site.location, recordKind: site.recordKind)
        return (rebuiltSite, ConformanceWitnessSites.entryCandidates(forWitnessAt: address, recordKind: rebuiltSite.recordKind, in: machOFile))
    }
}

@_spi(Internals) @inlinable
public func processScopedMemoThroughTheInternalsInterface(holdsTypeFor mangledName: MangledName) -> Bool {
    SymbolicDemangler.processScopedMemoHoldsType(for: mangledName)
}

@Suite
struct WitnessSitesInternalsInterfaceTests {
    /// A protocol of the library itself, for a non-generic type: its
    /// conformance has no resilient witnesses, so its two function
    /// requirements are read from witness table slots.
    private static let fixtureSource = """
    protocol InternalsProbeRequirements {
        func run(_ count: Int) -> Int
        var value: Int { get }
    }

    struct InternalsProbeConformer: InternalsProbeRequirements {
        var stored: Int
        func run(_ count: Int) -> Int { count + stored }
        var value: Int { stored }
    }

    // Gives the library the `__DATA` segment every on-the-fly fixture here carries.
    public final class InternalsProbeAnchor {
        public init() {}
    }

    public func makeInternalsProbe() -> Any { InternalsProbeConformer(stored: 2) }
    """

    @Test func theWitnessSitesAreReachableThroughTheInternalsInterface() throws {
        let libraryURL = try FixtureCompiler.shared.dynamicLibrary(named: "InternalsProbe", language: .swift, source: Self.fixtureSource)
        let machOFile = try HostSlice.machOFile(at: libraryURL)

        let sitesByConformance = try machOFile.swift.protocolConformances.map { conformance in
            witnessSitesThroughTheInternalsInterface(of: conformance, in: machOFile)
        }
        let slotSites = sitesByConformance.joined().filter { site, _ in
            if case .slot = site.location { true } else { false }
        }
        #expect(slotSites.count == 2, "\(sitesByConformance)")
        for (site, entryCandidates) in slotSites {
            #expect(site.recordKind == .code)
            // For a code witness, the address handed in is the only
            // candidate.
            guard case .slot(let slotAddress) = site.location else { continue }
            #expect(entryCandidates == [slotAddress])
        }
    }

    @Test func theProcessScopedMemoProbeIsReachableThroughTheInternalsInterface() throws {
        let identifier = "InternalsProbe" + UUID().uuidString.filter(\.isLetter)
        let typeKey = "1M\(identifier.utf8.count)\(identifier)V"
        let buffer = try #require(strdup(typeKey))
        defer { free(buffer) }
        let mangledName = try MangledName.resolve(at: UnsafeRawPointer(buffer), in: InProcessContext.shared)

        #expect(!processScopedMemoThroughTheInternalsInterface(holdsTypeFor: mangledName))
        _ = try SymbolicDemangler.demangleType(for: mangledName, in: InProcessContext.shared)
        #expect(processScopedMemoThroughTheInternalsInterface(holdsTypeFor: mangledName))
    }
}
