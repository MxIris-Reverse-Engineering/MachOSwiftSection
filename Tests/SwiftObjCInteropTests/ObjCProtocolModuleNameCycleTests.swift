import Foundation
import Testing
import MachOKit
import MachOFoundation
@testable import MachOSwiftSection
import SwiftObjCInterop
import SwiftSectionFixtureSupport

/// An image built without reflection metadata has no field descriptor of
/// kind `ObjCProtocol`; its `@objc` protocols declared in Swift are told by
/// their runtime names naming one of the image's own modules, which the
/// index read by walking every descriptor's parents up to the module. A
/// parent pointer leading back to its own descriptor — only a malformed
/// binary has one — kept that walk going for ever (2026-12-04 codebase
/// audit, finding 8; the 2026-11-29 audit bounded seven such walks and
/// missed this one). In a child process, with a watchdog turning the hang
/// into an exit code.
@Suite
struct ObjCProtocolModuleNameCycleTests {
    private static let moduleName = "ObjCProtocolModuleNameCycleFixture"

    private static let source = """
    import Foundation

    public final class FixtureAnchor {}

    @objc public protocol Observer {
        func observe()
    }

    public struct Box<Value> {
        public var value: Value
    }
    """

    /// What the child exits with when the index has not answered in time.
    private static let watchdogExitCode: Int32 = 124

    @Test func aDescriptorThatIsItsOwnParentLeavesTheProtocolsReadable() async {
        await #expect(processExitsWith: .success) {
            let watchdog = Thread {
                Thread.sleep(forTimeInterval: 120)
                exit(Self.watchdogExitCode)
            }
            watchdog.start()
            exit(Self.readTheProtocolsBesideTheTypeThatIsItsOwnParent())
        }
    }

    private static func readTheProtocolsBesideTheTypeThatIsItsOwnParent() -> Int32 {
        do {
            let library = try FixtureCompiler.shared.dynamicLibrary(
                named: moduleName,
                language: .swift,
                source: source,
                arguments: ["-swift-version", "5", "-Onone", "-target", "arm64-apple-macosx15.0", "-Xfrontend", "-disable-reflection-metadata"]
            )
            // A context descriptor's parent pointer sits at offset 4, after
            // its flags; -4 leads back to the descriptor itself.
            let patchedLibrary = try CompiledFixtureCopies.patchedCopy(of: library) { bytes, file in
                let box = try #require(try file.swift.typeContextDescriptors.first { try $0.namedContextDescriptor.name(in: file.context) == "Box" }).typeContextDescriptor.offset
                CompiledFixtureCopies.write(Int32(-4), at: box + 4, in: &bytes)
            }
            let patched = try HostSlice.machOFile(at: patchedLibrary)
            guard (try? patched.swift.fieldDescriptors) == nil else { return 3 }
            let protocols = SwiftDeclaredObjCProtocolIndex.shared.protocols(in: patched)
            return protocols.contains { $0.qualifiedName == "\(moduleName).Observer" } ? EXIT_SUCCESS : 2
        } catch {
            return EXIT_FAILURE
        }
    }
}
