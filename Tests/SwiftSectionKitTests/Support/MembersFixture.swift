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
        try FixtureCompiler.shared.dynamicLibrary(named: moduleName, language: .swift, source: librarySource, arguments: ["-swift-version", "5", "-target", "arm64-apple-macosx15.0"])
    }

    private static let librarySource = """
    import Foundation

    public struct Plain {
        public var stored: Int
        public init(stored: Int) { self.stored = stored }
        public func double(by factor: Int) -> Int { stored * factor }
        public struct Token { public init() {} public func nestedOnly() {} }
    }
    extension Plain: CustomStringConvertible {
        public var description: String { "\\(stored)" }
    }
    extension Plain {
        public static func makeDefault() -> Plain { Plain(stored: 1) }
    }
    public struct Token { public init() {} public func topLevelOnly() {} }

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
    extension NSUUID { public override func value(forUndefinedKey key: String) -> Any? { nil } }
    """
}
