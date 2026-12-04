import Foundation
import Testing
import MachOKit
import MachOKitExtensions
import SwiftSectionKit
@testable import SwiftSectionTestingSupport

/// `dump --emit-witness-implementations` on a library whose internal
/// protocols' witnesses lost every name to the linker (evolution proposal
/// `witness-implementation-references`). The copy built with its symbols is
/// the ground truth: it lays its code out at the same addresses and names
/// what the stripped one cannot.
struct WitnessImplementationRequestTests {
    /// One `// Witness: 0x… tail-calls 0x… …` line, taken apart.
    private struct TailCallWitness: Equatable {
        let entry: String
        let implementation: String
        let name: String
    }

    private func dump(_ variant: StrippedWitnessFixture.Variant) async throws -> RecordingOutput {
        let output = RecordingOutput()
        try await DumpRequest(
            source: .file(path: try StrippedWitnessFixture.libraryURL(variant).path, architecture: nil),
            sections: .only([.protocolConformances]),
            emitsWitnessImplementations: true
        ).run(output: output, environment: .testing)
        return output
    }

    private func commentLines(of product: String) -> [String] {
        product.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private func tailCallWitnesses(in lines: [String]) -> [TailCallWitness] {
        lines.compactMap { line in
            guard line.hasPrefix("// Witness: 0x"), line.contains(" tail-calls 0x") else { return nil }
            let words = line.dropFirst("// Witness: ".count).split(separator: " ", maxSplits: 3).map(String.init)
            guard words.count == 4 else { return nil }
            return TailCallWitness(entry: words[0], implementation: words[2], name: words[3])
        }
    }

    /// The `0x… references:` block under the witness tail-calling into
    /// `implementation`.
    private func references(of implementation: String, in lines: [String]) -> [String] {
        guard let headerIndex = lines.firstIndex(of: "// \(implementation) references:") else { return [] }
        return lines[(headerIndex + 1)...].prefix { $0.hasPrefix("//   ") }.map { String($0.dropFirst("//   ".count)) }
    }

    @Test func strippedLibraryWitnessReachesTheImplementationAddressOfTheUnstrippedSymbol() async throws {
        let named = tailCallWitnesses(in: commentLines(of: try await dump(.symbols).printedProduct))
        let updateWitness = try #require(named.first { $0.name.contains("update") }, "the fixture's thunks should only tail-call: \(named)")
        let describeWitness = try #require(named.first { $0.name.contains("describe") }, "\(named)")

        let strippedLines = commentLines(of: try await dump(.stripped).printedProduct)
        #expect(strippedLines.contains("// Witness: \(updateWitness.entry) tail-calls \(updateWitness.implementation) (no symbol)"))
        #expect(strippedLines.contains("// Witness: \(describeWitness.entry) tail-calls \(describeWitness.implementation) (no symbol)"))
    }

    @Test func strippedImplementationListsItsNamedCallee() async throws {
        let named = tailCallWitnesses(in: commentLines(of: try await dump(.symbols).printedProduct))
        let updateWitness = try #require(named.first { $0.name.contains("update") })

        let strippedReferences = references(of: updateWitness.implementation, in: commentLines(of: try await dump(.stripped).printedProduct))
        #expect(strippedReferences.contains { $0.contains("witnessFixtureLog") }, "\(strippedReferences)")
    }

    @Test func strippedImplementationListsTheTypeItReferences() async throws {
        let named = tailCallWitnesses(in: commentLines(of: try await dump(.symbols).printedProduct))
        let describeWitness = try #require(named.first { $0.name.contains("describe") })

        let strippedReferences = references(of: describeWitness.implementation, in: commentLines(of: try await dump(.stripped).printedProduct))
        #expect(strippedReferences.contains { $0.hasPrefix("type ") && $0.contains("WitnessFixtureBox") }, "\(strippedReferences)")
    }

    @Test func runtimeHelperCallsAreLeftOut() async throws {
        let strippedLines = commentLines(of: try await dump(.stripped).printedProduct)
        let referenceLines = strippedLines.filter { $0.hasPrefix("//   ") }
        #expect(!referenceLines.isEmpty)
        #expect(!referenceLines.contains { $0.contains("swift_retain") || $0.contains("swift_release") }, "\(referenceLines)")
    }

    @Test func namedImplementationsListNoReferences() async throws {
        let lines = commentLines(of: try await dump(.symbols).printedProduct)
        for witness in tailCallWitnesses(in: lines) where witness.name != "(no symbol)" {
            #expect(!lines.contains("// \(witness.implementation) references:"))
        }
    }

    @Test func nonArm64InputReportsAWarningAndDumpsWithoutWitnessLines() async throws {
        let output = try await dump(.intel)
        #expect(output.messages(of: .warning).contains { $0.contains("reads arm64 code only") }, "\(output.diagnostics)")
        #expect(!output.printedProduct.contains("// Witness:"))
    }

    /// Nothing calls `neverCalled()`, the second requirement of its internal
    /// protocol: whole-module optimization removes its witness and IRGen
    /// binds the slot to `swift_deletedMethodError`. The protocol is not
    /// resilient, so no `…Tq` symbol names its requirements: the witness is
    /// told by its position.
    @Test func neverCalledRequirementOfAnInternalProtocolIsReportedAsRemoved() async throws {
        let lines = commentLines(of: try await dump(.wholeModule).printedProduct)
        let blockStart = try #require(lines.firstIndex { $0.contains("WitnessFixturePartlyUsedConformer: ") && $0.hasSuffix("{") }, "\(lines)")
        let block = Array(lines[blockStart...].prefix { $0 != "}" })
        let witnessLines = block.filter { $0.hasPrefix("// Witness:") }
        #expect(witnessLines.count == 2, "\(block)")
        #expect(witnessLines.last?.hasPrefix("// Witness: swift_deletedMethodError (") == true, "\(block)")
    }

    /// In a dyld shared cache a witness table slot is rebased, not bound: a
    /// slot whose witness the optimizer removed holds the address of
    /// libswiftCore's `swift_deletedMethodError`, outside the conformer's
    /// image. The witness lines looked that address up among the
    /// conformer's own functions and called it "not the start of a
    /// function" (2026-12-04 codebase audit, finding 1). SwiftData of macOS
    /// 27.2 has 27 such slots.
    @Test func aSlotLeadingIntoAnotherCacheImageIsReadInThatImage() async throws {
        let imageName = "SwiftData"
        let fullCache = try #require(FullDyldCache.cachedHost, "no host dyld shared cache")
        let machOFile = try #require(fullCache.machOFile(by: .name(imageName)), "the host cache has no \(imageName)")
        let textSegment = try #require(machOFile.segments.first { $0.segmentName == "__TEXT" })
        let textStart = UInt64(textSegment.virtualMemoryAddress)
        let textRange = textStart ..< textStart + UInt64(textSegment.virtualMemorySize)

        let output = RecordingOutput()
        try await DumpRequest(
            source: .systemDyldSharedCache(image: .name(imageName)),
            sections: .only([.protocolConformances]),
            emitsWitnessImplementations: true
        ).run(output: output, environment: .testing)
        let lines = commentLines(of: output.printedProduct)

        let notAFunctionSuffix = " (not the start of a function)"
        let addressesOutsideTheImage = lines.compactMap { line -> String? in
            guard line.hasPrefix("// Witness: 0x"), line.hasSuffix(notAFunctionSuffix) else { return nil }
            let addressText = String(line.dropFirst("// Witness: ".count).dropLast(notAFunctionSuffix.count))
            guard let address = UInt64(addressText.dropFirst(2), radix: 16) else { return addressText }
            return textRange.contains(address) ? nil : addressText
        }
        #expect(addressesOutsideTheImage.isEmpty, "addresses in another image read as no function: \(Set(addressesOutsideTheImage).sorted())")
        if !lines.contains(where: { $0.hasPrefix("// Witness: swift_deletedMethodError (") }) {
            withKnownIssue("this build of \(imageName) has no witness the optimizer removed") {
                Issue.record("nothing leads into another image")
            }
        }
    }
}
