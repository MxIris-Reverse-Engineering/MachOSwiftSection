#if os(macOS)

import Foundation
import LegacySwiftMetadata
import MachODependencies
import MachOFoundation
import MachOKit
import SwiftDiffing
import SwiftSectionFixtureSupport
@testable import SwiftSectionKit
import Testing

/// What the requests make of files from before Swift 5.0 (evolution proposal
/// `legacy-swift-metadata`): which read a rewritten copy, what they say about
/// it, and what becomes of a layout nobody rewrites. What a rewritten file
/// holds is `LegacySwiftMetadataTests`' business.
@Suite
struct LegacySwiftMetadataRequestTests {
    /// A request that is about the Swift side alone. Every input is the file
    /// at one path.
    enum SwiftRequest: String, CaseIterable, Sendable {
        case dump, interface, snapshot, diff, annotatedDiff, evolution, annotatedEvolution

        var inputCount: Int {
            switch self {
            case .dump, .interface, .snapshot: 1
            case .diff, .annotatedDiff, .evolution, .annotatedEvolution: 2
            }
        }

        func run(onFileAt path: String, output: RecordingOutput) async throws {
            let source = MachOSource.file(path: path, architecture: nil)
            let input = SnapshotSource.path(path)
            let labels = ["1.0", "2.0"]
            switch self {
            case .dump:
                try await DumpRequest(source: source).run(output: output, environment: .testing)
            case .interface:
                try await InterfaceRequest(source: source).run(output: output, environment: .testing)
            case .snapshot:
                _ = try await ABISnapshotRequest(source: input).run(output: output, environment: .testing)
            case .diff:
                _ = try await ABIDiffRequest(old: input, new: input, report: .json).run(output: output, environment: .testing)
            case .annotatedDiff:
                _ = try await ABIDiffRequest(old: input, new: input, report: .annotatedInterface(format: .inline, includesBreakingChangeVerdict: false)).run(output: output, environment: .testing)
            case .evolution:
                _ = try await ABIEvolutionRequest(inputs: [input, input], labels: labels, report: .json).run(output: output, environment: .testing)
            case .annotatedEvolution:
                _ = try await ABIEvolutionRequest(inputs: [input, input], labels: labels, report: .annotatedInterface(availabilityAttributes: .none)).run(output: output, environment: .testing)
            }
        }
    }

    /// `Drawing`, which links `Other`, in a system of its own.
    private struct InstalledLibraries {
        let systemRoot: LegacySystemRoot
        let drawingPath: String

        init() throws {
            systemRoot = try LegacySystemRoot()
            try systemRoot.install(Swift4_2ExampleLibraries.other, at: "/usr/lib/libOther.dylib")
            drawingPath = try systemRoot.install(Swift4_2ExampleLibraries.drawing(), at: "/usr/lib/libDrawing.dylib").path
        }
    }

    private static let layoutDescription = "has Swift metadata in the layout of"

    private static func upgradeMessage(forFileAt path: String) -> String {
        "\(path) \(layoutDescription) Swift 4.2; reading a copy rewritten in the current one"
    }

    /// The declarations printed, on one line.
    private static func words(of output: RecordingOutput) -> String {
        output.printedProduct.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    // MARK: - Swift 4.2

    @Test("Every Swift request reads a file of Swift 4.2, and says once per input that it rewrote it", arguments: SwiftRequest.allCases)
    func swiftRequests(request: SwiftRequest) async throws {
        let libraries = try InstalledLibraries()
        let output = RecordingOutput()
        try await request.run(onFileAt: libraries.drawingPath, output: output)
        let upgradeMessages = output.messages(of: .progress).filter { $0.contains(Self.layoutDescription) }
        #expect(upgradeMessages == Array(repeating: Self.upgradeMessage(forFileAt: libraries.drawingPath), count: request.inputCount))
        #expect(output.messages(of: .warning).isEmpty)
        #expect(output.messages(of: .error).isEmpty)
        switch request {
        case .diff, .evolution:
            // Two readings of one file have nothing to report but the file.
            break
        case .dump, .interface, .snapshot, .annotatedDiff, .annotatedEvolution:
            #expect(output.printedProduct.contains("Point"), "\(output.printedProduct)")
        }
    }

    @Test("A constraint takes the name of an associated type from the library beside the file, and is reported missing without it")
    func dependencies() async throws {
        let libraries = try InstalledLibraries()
        let installed = RecordingOutput()
        try await SwiftRequest.interface.run(onFileAt: libraries.drawingPath, output: installed)
        #expect(installed.printedProduct.contains("A.Element: Drawing.Container"), "\(installed.printedProduct)")

        // Where the compiler wrote it, it is in no system.
        let path = try Swift4_2ExampleLibraries.drawing().libraryURL().path
        let standalone = RecordingOutput()
        try await SwiftRequest.interface.run(onFileAt: path, output: standalone)
        #expect(!standalone.printedProduct.contains("A.Element"))
        let warnings = standalone.messages(of: .warning)
        try #require(warnings.count == 1)
        #expect(warnings[0].hasPrefix("warning: \(path): the record at 0x"))
        #expect(warnings[0].contains("_$S5Other8SequenceMp"))

        let named = RecordingOutput()
        try await InterfaceRequest(
            source: .file(path: path, architecture: nil),
            dependencySearchPaths: [.machOFile(path: Swift4_2ExampleLibraries.other.libraryURL().path)]
        ).run(output: named, environment: .testing)
        #expect(named.printedProduct.contains("A.Element: Drawing.Container"))
        #expect(named.messages(of: .warning).isEmpty)
    }

    /// Swift 4.2 names the requirement a witness is for by its dispatch thunk,
    /// and has a `materializeForSet` where 5.0 has a `modify`.
    @Test("Witnesses known by the dispatch thunks of their requirements alone are printed, a writable property with both accessors")
    func witnessesNamedByDispatchThunks() async throws {
        let libraries = try InstalledLibraries()
        let interface = RecordingOutput()
        try await SwiftRequest.interface.run(onFileAt: libraries.drawingPath, output: interface)
        for declaration in ["extension Drawing.Point: Other.Element {", "func first()", " var count: Swift.Int { get set }", "static var limit: Swift.Int { get set }"] {
            #expect(Self.words(of: interface).contains(declaration), "no \(declaration) in:\n\(interface.printedProduct)")
        }

        let dump = RecordingOutput()
        try await SwiftRequest.dump.run(onFileAt: libraries.drawingPath, output: dump)
        for member in ["Other.Element.first() -> ()", "Other.Element.count.getter : Swift.Int", "Other.Element.limit.setter : Swift.Int"] {
            #expect(dump.printedProduct.contains(member), "no \(member) in:\n\(dump.printedProduct)")
        }
    }

    @Test("The records left out are listed one by one, and past twenty their number is given")
    func skippedRecords() async throws {
        func fixture(unreadableTypeCount: Int) -> LegacyMetadataFixture {
            LegacyMetadataFixture(
                swift4_2Library: "UnreadableTypes\(unreadableTypeCount)",
                types: ["Point"] + Array(repeating: ".long 0x40000000", count: unreadableTypeCount),
                records: [
                    Swift4_2Assembly.module("Module", name: "Drawing"),
                    Swift4_2Assembly.structure("Point", name: "Point", parent: "Module"),
                ]
            )
        }
        for (unreadableTypeCount, expectedWarningCount) in [(20, 20), (25, 21)] {
            let path = try fixture(unreadableTypeCount: unreadableTypeCount).libraryURL().path
            let output = RecordingOutput()
            try await SwiftRequest.dump.run(onFileAt: path, output: output)
            let warnings = output.messages(of: .warning)
            try #require(warnings.count == expectedWarningCount)
            #expect(warnings.prefix(20).allSatisfy { $0.hasPrefix("warning: \(path): the record at 0x") && $0.contains(" of __swift4_types: ") })
            #expect(Set(warnings).count == expectedWarningCount)
            if unreadableTypeCount > 20 {
                #expect(warnings.last == "warning: \(path): 25 records of the old metadata could not be read in full; the first 20 are listed above")
            }
            #expect(output.printedProduct.contains("Drawing.Point"))
        }
    }

    // MARK: - Where the input came from

    @Test("A snapshot, a diff and an evolution record the path they were given")
    func provenance() async throws {
        let libraries = try InstalledLibraries()
        let input = SnapshotSource.path(libraries.drawingPath)
        let document = try await ABISnapshotRequest(source: input).run(output: RecordingOutput(), environment: .testing)
        #expect(document.provenance?.binaryPath == libraries.drawingPath)
        let diffOutcome = try await ABIDiffRequest(old: input, new: input).run(output: RecordingOutput(), environment: .testing)
        let diff = try #require(diffOutcome.diff)
        #expect(diff.oldProvenance?.binaryPath == libraries.drawingPath)
        #expect(diff.newProvenance?.binaryPath == libraries.drawingPath)
        let evolutionOutcome = try await ABIEvolutionRequest(inputs: [input, input], labels: ["1.0", "2.0"]).run(output: RecordingOutput(), environment: .testing)
        let evolution = try #require(evolutionOutcome.evolution)
        #expect(evolution.versions.map(\.provenance?.binaryPath) == [libraries.drawingPath, libraries.drawingPath])
    }

    @Test("The header has the UUID of the file, not of the copy")
    func headerIdentity() async throws {
        let path = try InstalledLibraries().drawingPath
        let uuid = try #require(try MachOFile(url: URL(fileURLWithPath: path)).loadCommands.info(of: LoadCommand.uuid)?.uuid)
        let source = MachOSource.file(path: path, architecture: nil)
        let interface = RecordingOutput()
        try await InterfaceRequest(source: source, emitsHeader: true).run(output: interface, environment: .testing)
        #expect(interface.printedProduct.contains("UUID: \(uuid.uuidString)"))
        let dump = RecordingOutput()
        try await DumpRequest(source: source, emitsHeader: true).run(output: dump, environment: .testing)
        #expect(dump.printedProduct.contains("UUID: \(uuid.uuidString)"))
    }

    // MARK: - Requests about both languages

    @Test("members reads a rewritten file, and reports it by its own path")
    func members() async throws {
        let libraries = try InstalledLibraries()
        let output = RecordingOutput()
        try await MembersRequest(typeName: "Point", source: .file(path: libraries.drawingPath, architecture: nil), report: .json).run(output: output)
        #expect(output.messages(of: .progress).contains(Self.upgradeMessage(forFileAt: libraries.drawingPath)))
        let document = try JSONDecoder().decode(DecodedPaths.self, from: Data(output.printedProduct.utf8))
        #expect(document.searchedImagePaths == [libraries.drawingPath])
    }

    @Test("hierarchy follows a type of an old file into the old library beside it")
    func hierarchy() async throws {
        let libraries = try InstalledLibraries()
        let output = RecordingOutput()
        try await TypeHierarchyRequest(typeName: "Point", source: .file(path: libraries.drawingPath, architecture: nil)).run(output: output)
        #expect(output.printedProduct == """
        Drawing.Point             libDrawing.dylib
          protocol Other.Element  libOther.dylib

        """)
        #expect(output.messages(of: .progress).contains(Self.upgradeMessage(forFileAt: "\(libraries.systemRoot.path)/usr/lib/libOther.dylib")))
        #expect(output.messages(of: .warning).isEmpty)
    }

    /// The compilers before Swift 4.2 mangle another way, so the library
    /// exports its protocols under names that are none of today's.
    @Test("hierarchy follows a type into a library that exports its protocols under the names of Swift 3.0 to 4.0", arguments: LegacyMetadataFixture.Swift3Release.allCases)
    func hierarchyThroughOldNames(release: LegacyMetadataFixture.Swift3Release) async throws {
        let systemRoot = try LegacySystemRoot()
        let otherPath = try systemRoot.install(Swift3ExampleLibraries.other(release: release), at: "/usr/lib/libOther.dylib").path
        let drawingPath = try systemRoot.install(Swift3ExampleLibraries.drawing(release: release), at: "/usr/lib/libDrawing.dylib").path
        let output = RecordingOutput()
        try await TypeHierarchyRequest(typeName: "Point", source: .file(path: drawingPath, architecture: nil)).run(output: output)
        #expect(output.printedProduct == """
        Drawing.Point             libDrawing.dylib
          protocol Other.Element  libOther.dylib
            protocol Other.Base   libOther.dylib

        """)
        // Said once, however many times the library was looked in.
        let upgradeMessages = output.messages(of: .progress).filter { $0.contains(Self.layoutDescription) }
        #expect(upgradeMessages == [drawingPath, otherPath].map { path in
            "\(path) \(Self.layoutDescription) Swift 3.0 to 4.0; reading a copy rewritten in the current one"
        })
        #expect(output.messages(of: .warning).isEmpty)
    }

    @Test("relationships finds the types of an old file")
    func relationships() async throws {
        let libraries = try InstalledLibraries()
        let output = RecordingOutput()
        try await TypeRelationshipsRequest(typeName: "Element", source: .file(path: libraries.drawingPath, architecture: nil)).run(output: output)
        #expect(output.printedProduct.contains("Drawing.Point"), "\(output.printedProduct)")
        #expect(output.messages(of: .warning).isEmpty)
    }

    @Test("relationships finds a class of one old file that inherits from one of another")
    func subclassInAnotherFile() async throws {
        let baseSymbol = "$S5Other4BaseCMn"
        let baseLibrary = LegacyMetadataFixture(
            swift4_2Library: "OtherClasses",
            types: [baseSymbol],
            records: [
                Swift4_2Assembly.module("Module", name: "Other"),
                ".globl \"_\(baseSymbol)\"",
                Swift4_2Assembly.class(baseSymbol, name: "Base", parent: "Module"),
            ]
        )
        let derivedLibrary = try LegacyMetadataFixture(
            swift4_2Library: "DrawingClasses",
            types: ["Sprite"],
            records: [
                Swift4_2Assembly.module("Module", name: "Drawing"),
                Swift4_2Assembly.class("Sprite", name: "Sprite", parent: "Module", superclass: .init(kind: 1, symbol: "Base_slot")),
            ],
            data: [Swift4_2Assembly.slot("Base_slot", target: baseSymbol)],
            linkerArguments: [baseLibrary.libraryURL().path]
        )
        let output = RecordingOutput()
        try await TypeRelationshipsRequest(
            typeName: "Other.Base",
            source: .file(path: baseLibrary.libraryURL().path, architecture: nil),
            searchScope: .images(additional: [.file(path: derivedLibrary.libraryURL().path, architecture: nil)])
        ).run(output: output)
        #expect(output.printedProduct.contains("Drawing.Sprite"), "\(output.printedProduct)")
        #expect(output.messages(of: .warning).isEmpty)
    }

    // MARK: - Layouts that are not read

    /// Swift 2 metadata, by its section and the version byte.
    private static func unsupportedLibrary(named name: String = "UnsupportedLayout") throws -> String {
        try LegacyMetadataFixture(name: name, sectionName: "__TEXT,__swift2_proto", compilerABIVersion: 3).libraryURL().path
    }

    /// An Objective-C class beside Swift metadata from before 4.2 that says
    /// nothing about its compiler.
    private static func undeterminedLibrary() throws -> String {
        let source = """
        #import <objc/NSObject.h>

        @interface LegacyPanel : NSObject
        - (void)refresh;
        @end

        @implementation LegacyPanel
        - (void)refresh {}
        @end

        __asm__(".section __TEXT,__swift2_proto,regular,no_dead_strip\\n_undetermined_swift_record:\\n.long 0\\n");
        """
        return try FixtureCompiler.shared.dynamicLibrary(
            named: "UndeterminedLayout",
            language: .c,
            sourceFiles: [FixtureSourceFile(name: "UndeterminedLayout.m", contents: source)],
            arguments: ["-target", "x86_64-apple-macosx10.14", "-lobjc"]
        ).path
    }

    @Test("A Swift request throws for a layout nobody rewrites instead of finding nothing", arguments: SwiftRequest.allCases)
    func unsupportedLayout(request: SwiftRequest) async throws {
        let path = try Self.unsupportedLibrary()
        let output = RecordingOutput()
        await #expect(throws: UnreadableSwiftMetadataError(path: path, reason: .unsupportedLayout(.v1_0))) {
            try await request.run(onFileAt: path, output: output)
        }
        #expect(output.products.isEmpty)
    }

    /// Of several inputs, one is enough to end the request.
    @Test("The error for a layout nobody rewrites names the input that has it")
    func unsupportedLayoutAmongInputs() async throws {
        let readablePath = try InstalledLibraries().drawingPath
        let unreadablePath = try Self.unsupportedLibrary()
        let request = ABIEvolutionRequest(inputs: [.path(readablePath), .path(unreadablePath)], labels: ["1.0", "2.0"])
        do {
            _ = try await request.run(output: RecordingOutput(), environment: .testing)
            Issue.record("the evolution was made")
        } catch {
            #expect(error.localizedDescription == "\(unreadablePath): \(SwiftMetadataUpgradeError.unsupportedLayout(.v1_0).localizedDescription)")
        }

        // An image of a cache is named by the reason already.
        let imagePath = "/System/Library/Frameworks/Drawing.framework/Versions/A/Drawing"
        let reason = SwiftMetadataUpgradeError.insideDyldSharedCache(imagePath: imagePath)
        #expect(UnreadableSwiftMetadataError(path: imagePath, reason: reason).localizedDescription == reason.localizedDescription)
    }

    @Test("The requests that read Objective-C as well go on without the Swift side, and say so")
    func unsupportedLayoutBesideObjectiveC() async throws {
        let path = try Self.undeterminedLibrary()
        let source = MachOSource.file(path: path, architecture: nil)
        let expectedWarning = "warning: \(path) is read without its Swift side: \(SwiftMetadataUpgradeError.undeterminedLayout.localizedDescription)"

        let members = RecordingOutput()
        try await MembersRequest(typeName: "LegacyPanel", source: source).run(output: members)
        #expect(members.printedProduct.contains("refresh"))
        #expect(members.messages(of: .warning) == [expectedWarning])

        let hierarchy = RecordingOutput()
        try await TypeHierarchyRequest(typeName: "LegacyPanel", source: source).run(output: hierarchy)
        #expect(hierarchy.printedProduct.contains("LegacyPanel"))
        #expect(hierarchy.messages(of: .warning).filter { $0 == expectedWarning }.count == 1)

        let relationships = RecordingOutput()
        try await TypeRelationshipsRequest(typeName: "LegacyPanel", source: source).run(output: relationships)
        #expect(relationships.printedProduct.contains("LegacyPanel"))
        #expect(relationships.messages(of: .warning) == [expectedWarning])
    }

    /// A cache of the time is full of them.
    @Test("A search through a cache names the images it reads no Swift of in one warning per reason, and counts them as not read in full")
    func unsupportedLayoutsInsideACache() async throws {
        let paths = try [Self.unsupportedLibrary(named: "FirstOldImage"), Self.undeterminedLibrary(), Self.unsupportedLibrary(named: "SecondOldImage")]
        let images = paths.map { path in
            SearchableImage(imagePath: path) { try MachOFile(url: URL(fileURLWithPath: path)) }
        }
        let output = RecordingOutput()
        try await TypeRelationshipsRequest(typeName: "LegacyPanel", source: .systemDyldSharedCache(image: .name("AppKit")), searchScope: .entireDyldSharedCache)
            .search(DyldSharedCacheImages(cachePath: "/caches/dyld_shared_cache_x86_64", images: images), output: output)
        #expect(output.messages(of: .warning) == [
            "warning: 2 images, \(paths[0]) the first of them, are read without their Swift side: \(SwiftMetadataUpgradeError.unsupportedLayout(.v1_0).localizedDescription)",
            "warning: \(paths[1]) is read without its Swift side: \(SwiftMetadataUpgradeError.undeterminedLayout.localizedDescription)",
        ])
        #expect(output.printedProduct.hasPrefix("// Searched 0 images: /caches/dyld_shared_cache_x86_64; 3 more could not be read in full\n"))
        #expect(output.printedProduct.contains("LegacyPanel"))
    }

    // MARK: - What is left alone

    @Test("An objc request reads an old file as it is, supported or not, and says nothing of its layout")
    func objcRequests() async throws {
        for path in try [InstalledLibraries().drawingPath, Self.undeterminedLibrary(), Self.unsupportedLibrary()] {
            let output = RecordingOutput()
            try await ObjCDumpRequest(source: .file(path: path, architecture: nil)).run(output: output)
            #expect(!output.diagnostics.contains { $0.message.contains("Swift metadata") || $0.message.contains("Swift side") }, "\(output.diagnostics)")
        }
    }

    @Test("A file in the current layout and an image of a cache are read as they were opened, without a word")
    func currentLayout() throws {
        let sources: [MachOSource] = [
            .file(path: FixtureFiles.swiftFixture, architecture: nil),
            .systemDyldSharedCache(image: .name("SwiftUICore")),
            .systemDyldSharedCache(image: .path("/usr/lib/libobjc.A.dylib")),
        ]
        for source in sources {
            let output = RecordingOutput()
            let machOFile = try source.load()
            #expect(try machOFile.upgradingSwiftMetadata(reportingTo: output) === machOFile)
            #expect(machOFile.upgradingSwiftMetadataIfSupported(reportingTo: output) === machOFile)
            #expect(output.events.isEmpty)
        }
    }
}

/// The part of a members report these tests look at.
private struct DecodedPaths: Decodable {
    let searchedImagePaths: [String]
}

#endif
