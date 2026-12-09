import Foundation
import Testing
import ObjCDeclarationRendering
import ObjCIndexing
import Semantic
@testable import SwiftSectionKit

/// `objc dump` renders every declaration through one `ObjCResolutionSession`
/// (RuntimeViewer's proposal `draft-index-memory-slimming`): the index keeps light
/// records, each declaration is parsed as it is rendered, and the session
/// shares the superclasses and protocols the declarations have in common.
/// The session may change how often they are parsed, never what is printed.
///
/// PencilKit is read out of the running system's dyld shared cache as a
/// file, so its classes' superclass chains cross into AppKit and libobjc —
/// what the session caches — and nothing in the process can change the
/// bytes between two renderings.
@Suite
struct ObjCDumpResolutionSessionTests {
    private static let source = MachOSource.systemDyldSharedCache(image: .name("PencilKit"))

    @Test("A dump prints what rendering each declaration on its own prints")
    func dumpMatchesRenderingEachDeclarationAlone() async throws {
        let directoryURL = try FixtureFiles.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directoryURL) }
        let dumpPath = directoryURL.appendingPathComponent("PencilKit.h").path
        let outcome = try await ObjCDumpRequest(source: Self.source, destination: .file(path: dumpPath)).run(output: RecordingOutput())
        let dumpedText = try String(contentsOfFile: dumpPath, encoding: .utf8)

        let session = try await Self.makeSession()
        var renderedAloneText = ""
        var renderedCount = 0
        for kind in ObjCDeclarationKind.allCases {
            for name in session.names(of: kind) {
                guard let interface = session.interface(of: kind, named: name) else { continue }
                renderedAloneText.append(interface.string)
                renderedAloneText.append("\n\n")
                renderedCount += 1
            }
        }

        #expect((outcome.nameCountByKind[.classes] ?? 0) > 0)
        #expect(outcome.emittedCount == renderedCount)
        #expect(dumpedText == renderedAloneText)
    }

    @Test("A class, protocol or category renders the same with a shared resolution session as without one")
    func sharedResolutionSessionChangesNoDeclaration() async throws {
        let session = try await Self.makeSession()
        let resolutionSession = ObjCResolutionSession()
        var comparedCount = 0
        for kind in [ObjCDeclarationKind.classes, .protocols, .categories] {
            for name in session.names(of: kind) {
                let withoutSession = session.interface(of: kind, named: name)?.string
                let withSession = session.interface(of: kind, named: name, resolutionSession: resolutionSession)?.string
                #expect(withSession == withoutSession, "\(kind) \(name)")
                comparedCount += 1
            }
        }
        #expect(comparedCount > 0)
    }

    private static func makeSession() async throws -> ObjCInterfaceSession {
        try await ObjCInterfaceSession.make(
            source: source,
            generation: ObjCGenerationOptions(),
            cTypeReplacements: [:],
            ivarOffsetComment: nil,
            reportsIndexingProgress: false,
            output: RecordingOutput()
        )
    }
}
