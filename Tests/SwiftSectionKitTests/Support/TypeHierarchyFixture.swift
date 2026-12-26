#if os(macOS)

import Foundation
import SwiftSectionFixtureSupport
import SwiftSectionKit

/// Three images compiled while the tests run: a dependent one, the base
/// declaring its superclasses and protocols, and a second dependency that
/// declares nothing the dependent derives from. Read as files, never loaded.
enum TypeHierarchyFixture {
    enum Image: String, CaseIterable {
        case base = "HierarchyBase"
        case unrelated = "HierarchyUnrelated"
        case dependent = "HierarchyDependent"

        /// How a report names the image.
        var fileName: String { "lib\(rawValue).dylib" }

        fileprivate var dependencies: [Image] {
            self == .dependent ? [.unrelated, .base] : []
        }

        fileprivate var source: String {
            switch self {
            case .base:
                """
                import Foundation

                public protocol Readable {}
                public protocol Writable: Readable {}
                open class Panel: NSObject { public override init() { super.init() } }
                public struct Choice {}
                """
            case .unrelated:
                """
                public struct Bystander { public init() {} }
                """
            case .dependent:
                """
                import Foundation
                import HierarchyBase
                import HierarchyUnrelated

                public protocol Marking: Writable {}

                public class SidePanel: Panel, Marking, NSCopying {
                    public func copy(with zone: NSZone? = nil) -> Any { self }
                }
                public class Listener: NSObject, StreamDelegate {}
                public struct Token: Marking {}
                public enum Choice: Readable { case first }
                public enum Namespace {
                    public class Token: Panel {}
                }
                public func bystander() -> Bystander { Bystander() }
                """
            }
        }
    }

    /// Where the modules the dependent image is compiled against are.
    private static let moduleDirectory: URL = {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("TypeHierarchyFixture-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        atexit { try? FileManager.default.removeItem(at: TypeHierarchyFixture.moduleDirectory) }
        return directory
    }()

    static func path(of image: Image) throws -> String {
        var arguments = [
            "-swift-version", "5",
            "-emit-module", "-emit-module-path", moduleDirectory.appendingPathComponent("\(image.rawValue).swiftmodule").path,
            "-I", moduleDirectory.path,
        ]
        for dependency in image.dependencies {
            let libraryDirectory = try URL(fileURLWithPath: path(of: dependency)).deletingLastPathComponent().path
            arguments += ["-L", libraryDirectory, "-l\(dependency.rawValue)"]
        }
        return try FixtureCompiler.shared.dynamicLibrary(named: image.rawValue, language: .swift, source: image.source, arguments: arguments).path
    }

    static func source(of image: Image) throws -> MachOSource {
        .file(path: try path(of: image), architecture: nil)
    }
}

#endif
