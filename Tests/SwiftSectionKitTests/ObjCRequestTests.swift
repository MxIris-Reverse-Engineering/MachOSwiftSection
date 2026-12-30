import Foundation
import Testing
import MachO
import ObjCDiffing
import ObjCOutputTransformer
import OutputTransformer
import SwiftSectionKit

/// The `objc` requests against the SwiftFixture fixture, whose
/// `@objc`-exposed classes give it a small Objective-C side.
@Suite
struct ObjCRequestTests {
    private static let fixture = MachOSource.file(path: FixtureFiles.swiftFixture, architecture: nil)
    private static let bridgeClassName = "SwiftFixtureObjCBridgeClass"

    @Test("A filtered dump prints the matching declaration, each followed by an empty line")
    func filteredDump() async throws {
        let output = RecordingOutput()
        let outcome = try await ObjCDumpRequest(source: Self.fixture, kinds: [.classes], nameFilter: Self.bridgeClassName)
            .run(output: output)

        #expect(outcome.emittedCount == 1)
        #expect(output.printedProduct.hasPrefix("@interface SwiftFixtureObjCBridgeClass : NSObject {\n"))
        #expect(output.printedProduct.hasSuffix("@end\n\n"))
        #expect(output.diagnostics.isEmpty)
    }

    /// What lets a host write each declaration into a file of its own; the
    /// empty line after the piece is no declaration.
    @Test("A dump hands each declaration over with its kind and name")
    func dumpNamesEachDeclaration() async throws {
        let output = DeclarationRecordingOutput()
        try await ObjCDumpRequest(source: Self.fixture, kinds: [.classes], nameFilter: Self.bridgeClassName)
            .run(output: output)

        let declarationPieces = output.declarationPieces
        #expect(declarationPieces.map(\.declaration) == [.objc(.classes, name: Self.bridgeClassName)])
        #expect(declarationPieces.first?.declarationText?.hasPrefix("@interface SwiftFixtureObjCBridgeClass : NSObject {\n") == true)
        #expect(output.pieces.count == 2)
        #expect(output.pieces.last?.declaration == nil)
    }

    @Test("A kind asked for by name that is empty is noted, under the image description given")
    func emptyRequestedKindIsNoted() async throws {
        let derived = RecordingOutput()
        try await ObjCDumpRequest(source: Self.fixture, kinds: [.unions]).run(output: derived)
        #expect(derived.messages(of: .note) == ["no unions found in \(FixtureFiles.swiftFixture)"])

        let described = RecordingOutput()
        try await ObjCDumpRequest(source: Self.fixture, kinds: [.unions], imageDescription: "SwiftFixture").run(output: described)
        #expect(described.messages(of: .note) == ["no unions found in SwiftFixture"])
    }

    /// A custom ivar-offset wording on its own would otherwise be silently
    /// inert, since ivar offset comments are off by default.
    @Test("A custom ivar-offset comment turns ivar offset comments on")
    func ivarOffsetCommentImpliesTheComments() async throws {
        let withComment = RecordingOutput()
        try await ObjCInterfaceRequest(
            declarationName: Self.bridgeClassName,
            source: Self.fixture,
            ivarOffsetComment: Transformer.ObjCIvarOffset(isEnabled: true, template: "IVAR@${offset}", useHexadecimal: true)
        ).run(output: withComment)
        let withoutComment = RecordingOutput()
        try await ObjCInterfaceRequest(declarationName: Self.bridgeClassName, source: Self.fixture).run(output: withoutComment)

        #expect(withComment.printedProduct.contains("// IVAR@0x"))
        #expect(!withoutComment.printedProduct.contains("IVAR@"))
    }

    @Test("A declaration the binary does not have is an error naming it")
    func missingDeclaration() async throws {
        await #expect(throws: ObjCDeclarationLookupError.declarationNotFound("NoSuchDeclaration")) {
            try await ObjCInterfaceRequest(declarationName: "NoSuchDeclaration", source: Self.fixture).run(output: RecordingOutput())
        }
    }

    /// The bridge class is a Swift class renamed for Objective-C
    /// (`@objc(SwiftFixtureObjCBridgeClass)`), so its Swift view is the
    /// Swift class itself rather than names the importer's rules derive.
    @Test("The Swift view prints a Swift class as the Swift class")
    func swiftViewOfASwiftClass() async throws {
        let output = RecordingOutput()
        try await ObjCInterfaceRequest(declarationName: Self.bridgeClassName, source: Self.fixture, printsSwiftImport: true).run(output: output)

        #expect(output.printedProduct.contains("class ObjCBridge"), "\(output.printedProduct)")
        #expect(output.printedProduct.contains("var label: Swift.String"), "\(output.printedProduct)")
        #expect(!output.printedProduct.contains("@interface"), "\(output.printedProduct)")
    }

    @Test("A binary diffed against its own snapshot breaks no API")
    func diffAgainstOwnSnapshot() async throws {
        let directoryURL = try FixtureFiles.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directoryURL) }
        let documentPath = directoryURL.appendingPathComponent("baseline.json").path
        let snapshotOutput = RecordingOutput()
        let document = try await ObjCAPISnapshotRequest(source: .path(FixtureFiles.swiftFixture), label: "1.0", destination: .file(path: documentPath))
            .run(output: snapshotOutput, environment: .testing)
        #expect(document.provenance?.generatorVersion == "9.9.9")
        #expect(snapshotOutput.messages(of: .progress).last == "Snapshot written to \(documentPath)")

        let output = RecordingOutput()
        let outcome = try await ObjCAPIDiffRequest(old: .path(documentPath), new: .path(FixtureFiles.swiftFixture), report: .summary)
            .run(output: output, environment: .testing)
        #expect(!outcome.hasBreakingChange)
        #expect(output.printedProduct == "API-breaking: false · backward-compatible: true\n")
    }

    @Test("An ObjC evolution needs a label per input, checked before anything is loaded")
    func evolutionLabelCountIsCheckedFirst() async throws {
        await #expect(throws: ObjCAPIEvolutionError.labelCountMismatch(labelCount: 3, versionCount: 2)) {
            _ = try await ObjCAPIEvolutionRequest(inputs: [.path("/nonexistent/one"), .path("/nonexistent/two")], labels: ["a", "b", "c"])
                .run(output: RecordingOutput(), environment: .testing)
        }
    }

    /// One binary given twice changes nothing: the header carries the legend
    /// and the declarations `objc dump` renders, and no lifecycle annotation.
    @Test("An annotated ObjC evolution of one binary against itself annotates nothing")
    func annotatedEvolutionOfOneBinaryAnnotatesNothing() async throws {
        let output = RecordingOutput()
        let outcome = try await ObjCAPIEvolutionRequest(
            inputs: [.path(FixtureFiles.swiftFixture), .path(FixtureFiles.swiftFixture)],
            labels: ["1.0", "2.0"],
            report: .annotatedInterface(availabilityAttributes: .none)
        ).run(output: output, environment: .testing)

        guard case .annotatedInterface(let text, let style)? = output.products.first, output.products.count == 1 else {
            Issue.record("expected one annotated header, got \(output.products)")
            return
        }
        #expect(style == .evolution)
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        #expect(lines.prefix(2) == ["// ObjC API evolution across 2 versions: 1.0 → 2.0", "// Bitmap positions: [1] 1.0  [2] 2.0"])
        #expect(lines.contains { $0.hasPrefix("@interface \(Self.bridgeClassName)") })
        #expect(!lines.contains { $0.contains(" added in ") || $0.contains(" removed in ") || $0.contains(" modified in ") })
        #expect(!outcome.hasBreakingChange)
    }

    @Test("An annotated ObjC evolution explains its availability macros exactly when they are on", arguments: [
        (ObjCAPIEvolutionRequest.AvailabilityAttributes.none, false),
        (.inferredPlatform, true),
        (.platform("visionos"), true),
    ])
    func annotatedEvolutionAvailabilityLegend(availabilityAttributes: ObjCAPIEvolutionRequest.AvailabilityAttributes, expectsLegend: Bool) async throws {
        let output = RecordingOutput()
        _ = try await ObjCAPIEvolutionRequest(
            inputs: [.path(FixtureFiles.swiftFixture), .path(FixtureFiles.swiftFixture)],
            labels: ["1.0", "2.0"],
            report: .annotatedInterface(availabilityAttributes: availabilityAttributes)
        ).run(output: output, environment: .testing)

        guard case .annotatedInterface(let text, _)? = output.products.first else {
            Issue.record("expected an annotated header, got \(output.products)")
            return
        }
        let legendLines = text.split(separator: "\n").filter { $0.hasPrefix("// API_AVAILABLE and API_OBSOLETED versions are axis points") }
        #expect(legendLines.count == (expectsLegend ? 1 : 0))
    }

    @Test("An annotated ObjC evolution written to a file holds the bytes printing shows")
    func annotatedEvolutionToFile() async throws {
        let directoryURL = try FixtureFiles.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directoryURL) }
        let headerPath = directoryURL.appendingPathComponent("evolution.h").path
        let inputs: [SnapshotSource] = [.path(FixtureFiles.swiftFixture), .path(FixtureFiles.swiftFixture)]

        let printed = RecordingOutput()
        _ = try await ObjCAPIEvolutionRequest(inputs: inputs, labels: ["1.0", "2.0"], report: .annotatedInterface(availabilityAttributes: .none))
            .run(output: printed, environment: .testing)
        let written = RecordingOutput()
        _ = try await ObjCAPIEvolutionRequest(inputs: inputs, labels: ["1.0", "2.0"], report: .annotatedInterface(availabilityAttributes: .none), destination: .file(path: headerPath))
            .run(output: written, environment: .testing)

        #expect(try String(contentsOfFile: headerPath, encoding: .utf8) == printed.printedProduct)
        #expect(written.products.isEmpty)
        #expect(written.messages(of: .progress).last == "Annotated header written to \(headerPath)")
    }

    @Test("An annotated ObjC evolution refuses a snapshot document before loading anything")
    func annotatedEvolutionRejectsADocument() async throws {
        let directoryURL = try FixtureFiles.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directoryURL) }
        let documentPath = directoryURL.appendingPathComponent("baseline.json").path
        _ = try await ObjCAPISnapshotRequest(source: .path(FixtureFiles.swiftFixture), destination: .file(path: documentPath))
            .run(output: RecordingOutput(), environment: .testing)

        let output = RecordingOutput()
        await #expect(throws: SnapshotSourceError.binaryRequired(path: documentPath)) {
            _ = try await ObjCAPIEvolutionRequest(
                inputs: [.path(FixtureFiles.swiftFixture), .path(documentPath)],
                report: .annotatedInterface(availabilityAttributes: .none)
            ).run(output: output, environment: .testing)
        }
        #expect(output.events.isEmpty)
    }

    /// The copy names another platform than the fixture's macOS; a simulator
    /// counts as its device, and the names are the availability macros' own
    /// (`API_AVAILABLE(macCatalyst(…))`). Thrown after loading and before any
    /// indexing.
    @Test("Inputs naming different platforms leave no availability platform to infer", arguments: [
        (PLATFORM_IOSSIMULATOR, ["ios", "macos"]),
        (PLATFORM_TVOS, ["macos", "tvos"]),
        (PLATFORM_WATCHOSSIMULATOR, ["macos", "watchos"]),
        (PLATFORM_VISIONOSSIMULATOR, ["macos", "visionos"]),
        (PLATFORM_MACCATALYST, ["macCatalyst", "macos"]),
        (PLATFORM_DRIVERKIT, ["driverkit", "macos"]),
    ])
    func annotatedEvolutionRefusesConflictingPlatforms(buildPlatform: Int32, expectedPlatforms: [String]) async throws {
        let directoryURL = try FixtureFiles.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directoryURL) }
        let copyPath = try FixtureFiles.makeCopy(of: FixtureFiles.swiftFixture, buildPlatform: buildPlatform, in: directoryURL)

        let output = RecordingOutput()
        await #expect(throws: ObjCAvailabilityPlatformInferenceError.conflictingPlatforms(expectedPlatforms)) {
            _ = try await ObjCAPIEvolutionRequest(
                inputs: [.path(FixtureFiles.swiftFixture), .path(copyPath)],
                report: .annotatedInterface(availabilityAttributes: .inferredPlatform)
            ).run(output: output, environment: .testing)
        }
        #expect(!output.messages(of: .progress).contains { $0.hasPrefix("Indexing") })
    }

    /// The files of macOS before 10.14 have no `LC_BUILD_VERSION`. That each
    /// names a platform shows in the conflict with the one of the other input.
    @Test("An input from before LC_BUILD_VERSION names its availability platform by its minimum version", arguments: [
        (LC_VERSION_MIN_MACOSX, PLATFORM_IOS, ["ios", "macos"]),
        (LC_VERSION_MIN_IPHONEOS, PLATFORM_MACOS, ["ios", "macos"]),
        (LC_VERSION_MIN_TVOS, PLATFORM_MACOS, ["macos", "tvos"]),
        (LC_VERSION_MIN_WATCHOS, PLATFORM_MACOS, ["macos", "watchos"]),
    ] as [(Int32, Int32, [String])])
    func annotatedEvolutionInfersPlatformFromMinimumVersion(minimumVersionCommand: Int32, otherPlatform: Int32, expectedPlatforms: [String]) async throws {
        let directoryURL = try FixtureFiles.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directoryURL) }
        let oldPath = try FixtureFiles.makeCopy(of: FixtureFiles.swiftFixture, minimumVersionCommand: minimumVersionCommand, in: directoryURL)
        let otherPath = try FixtureFiles.makeCopy(of: FixtureFiles.swiftFixture, buildPlatform: otherPlatform, in: directoryURL)

        await #expect(throws: ObjCAvailabilityPlatformInferenceError.conflictingPlatforms(expectedPlatforms)) {
            _ = try await ObjCAPIEvolutionRequest(
                inputs: [.path(oldPath), .path(otherPath)],
                report: .annotatedInterface(availabilityAttributes: .inferredPlatform)
            ).run(output: RecordingOutput(), environment: .testing)
        }
    }

    @Test("An input naming a platform the availability macros cannot spell leaves nothing to infer")
    func annotatedEvolutionRefusesAnUnspellablePlatform() async throws {
        let directoryURL = try FixtureFiles.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directoryURL) }
        let copyPath = try FixtureFiles.makeCopy(of: FixtureFiles.swiftFixture, buildPlatform: PLATFORM_BRIDGEOS, in: directoryURL)

        let output = RecordingOutput()
        await #expect(throws: ObjCAvailabilityPlatformInferenceError.noPlatform(path: copyPath)) {
            _ = try await ObjCAPIEvolutionRequest(
                inputs: [.path(FixtureFiles.swiftFixture), .path(copyPath)],
                report: .annotatedInterface(availabilityAttributes: .inferredPlatform)
            ).run(output: output, environment: .testing)
        }
        #expect(!output.messages(of: .progress).contains { $0.hasPrefix("Indexing") })
    }

    // MARK: - SDK Swift names

    @Test("--mark-sdk-swift-names marks a class with the Swift name the SDK's API notes give it")
    func markSDKSwiftNamesMarksAnSDKClass() async throws {
        let output = RecordingOutput()
        try await ObjCInterfaceRequest(
            declarationName: "PKDrawing",
            kind: .classes,
            source: .systemDyldSharedCache(image: .name("PencilKit")),
            marksSDKSwiftNames: true
        ).run(output: output)
        #expect(output.printedProduct.hasPrefix("NS_SWIFT_NAME(PKDrawingReference)\n@interface PKDrawing"), "\(output.printedProduct.prefix(200))")
        #expect(output.messages(of: .warning).isEmpty)
    }

    @Test("--mark-sdk-swift-names leaves a class the API notes do not mention as it was")
    func markSDKSwiftNamesLeavesAnUnmentionedClassAlone() async throws {
        let plain = RecordingOutput()
        try await ObjCInterfaceRequest(declarationName: Self.bridgeClassName, source: Self.fixture).run(output: plain)
        let marked = RecordingOutput()
        try await ObjCInterfaceRequest(declarationName: Self.bridgeClassName, source: Self.fixture, marksSDKSwiftNames: true).run(output: marked)
        #expect(marked.printedProduct == plain.printedProduct)
        #expect(marked.messages(of: .warning).isEmpty)
    }

    @Test("--mark-sdk-swift-names on a binary no SDK covers warns and prints the plain interface")
    func missingSDKWarnsAndPrintsUnmarkedOutput() async throws {
        let directoryURL = try FixtureFiles.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directoryURL) }
        let copyPath = try FixtureFiles.makeCopy(of: FixtureFiles.swiftFixture, buildPlatform: PLATFORM_BRIDGEOS, in: directoryURL)
        let source = MachOSource.file(path: copyPath, architecture: nil)

        let plain = RecordingOutput()
        try await ObjCInterfaceRequest(declarationName: Self.bridgeClassName, source: source).run(output: plain)
        let marked = RecordingOutput()
        try await ObjCInterfaceRequest(declarationName: Self.bridgeClassName, source: source, marksSDKSwiftNames: true).run(output: marked)
        #expect(marked.printedProduct == plain.printedProduct)
        #expect(marked.messages(of: .warning).contains { $0.contains("--mark-sdk-swift-names") }, "\(marked.messages(of: .warning))")
    }
}
