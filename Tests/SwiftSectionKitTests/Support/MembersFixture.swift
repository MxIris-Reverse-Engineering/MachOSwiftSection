import Foundation
import SwiftSectionFixtureSupport
import SwiftSectionKit

/// One library with a type for each way a request about a single type can find
/// it and each side its members can be on (evolution proposal
/// `member-addresses-and-type-interface`).
enum MembersFixture {
    static let moduleName = "MembersFixture"

    static func source() throws -> MachOSource {
        .file(path: try libraryURL().path, architecture: nil)
    }

    static func libraryURL() throws -> URL {
        let baseLibraryDirectory = try baseLibraryURL().deletingLastPathComponent().path
        return try FixtureCompiler.shared.dynamicLibrary(named: moduleName, language: .swift, source: librarySource, arguments: commonArguments + [
            "-I", moduleDirectory.path, "-L", baseLibraryDirectory, "-l\(baseModuleName)", "-Xlinker", "-rpath", "-Xlinker", baseLibraryDirectory,
        ])
    }

    /// The module of a Swift class the library extends for Objective-C.
    static let baseModuleName = "MembersFixtureBase"

    private static let commonArguments = ["-swift-version", "5", "-target", "arm64-apple-macosx15.0"]

    private static let moduleDirectory = FixtureCompiler.shared.productsDirectory.appendingPathComponent("MembersFixtureModules", isDirectory: true)

    private static func baseLibraryURL() throws -> URL {
        try FileManager.default.createDirectory(at: moduleDirectory, withIntermediateDirectories: true)
        return try FixtureCompiler.shared.dynamicLibrary(named: baseModuleName, language: .swift, source: baseLibrarySource, arguments: commonArguments + [
            "-emit-module", "-emit-module-path", moduleDirectory.appendingPathComponent("\(baseModuleName).swiftmodule").path,
        ])
    }

    private static let baseLibrarySource = """
    import Foundation

    open class Base: NSObject {}
    """

    private static let librarySource = """
    import Foundation
    import MembersFixtureBase

    public struct Plain {
        public var stored: Int
        public init(stored: Int) { self.stored = stored }
        public func double(by factor: Int) -> Int { stored * factor }
        public struct Token {
            public init() {}
            public func nestedOnly() {}
        }
    }
    extension Plain: CustomStringConvertible {
        public var description: String { "\\(stored)" }
    }
    extension Plain {
        public static func makeDefault() -> Plain { Plain(stored: 1) }
    }
    public struct Token {
        public init() {}
        public func topLevelOnly() {}
    }

    @objc(MFPanel) open class Panel: NSObject {
        @objc open var title: String = ""
        @objc open func present(animated: Bool) {}
        open func swiftOnly() {}
    }
    open class GenericPanel<Content>: NSObject {
        @objc open func refresh() {}
    }

    public protocol Requiring {
        func required()
        func defaulted()
    }
    extension Requiring {
        public func defaulted() { required() }
    }
    public protocol OnlyRequirements { func nothingElse() }

    extension String {
        public func onlyInThisImage() -> Int { count }
    }
    extension NSUUID {
        @objc public func mf_describe() -> String { "uuid" }
        public func swiftDescribe() -> String { "uuid" }
    }
    extension Notification.Name {
        public static var onlyInThisFixture: Notification.Name { Notification.Name("fixture") }
    }
    // Extended under several constraints, which the symbols and the
    // descriptors spell differently.
    public struct Free<Value> { public init() {} }
    extension Free where Value: Sendable {
        public struct Inner<Element> {
            public init() {}
            public func innerMember() {}
        }
    }
    extension Free.Inner where Element == Int {
        public func onlyForIntegers() {}
    }
    extension Array {
        public func addedToEveryArray() {}
    }
    extension Array where Element == Int {
        public func addedToIntegerArrays() {}
    }

    struct NotExported {
        func notExportedEither() {}
    }

    extension Base {
        @objc public func addedToBase() {}
    }
    """
}
