import Foundation
import MachOKit
import MachOFoundation

/// An on-the-fly fixture for the entries of an image's interface and their
/// members (evolution proposal `member-addresses-and-type-interface`): one
/// declaration for each way an extension, a conformance or a protocol's
/// default implementation reaches an entry.
package enum InterfaceEntryFixture {
    package static let moduleName = "InterfaceEntryFixture"

    package static func libraryURL() throws -> URL {
        try FixtureCompiler.shared.dynamicLibrary(
            named: moduleName,
            language: .swift,
            source: source,
            // Library evolution gives a requirement whose default comes from
            // a parent protocol a default witness of its own, which only the
            // protocol's own indexing finds.
            arguments: ["-swift-version", "5", "-O", "-enable-library-evolution", "-target", "arm64-apple-macosx15.0"]
        )
    }

    package static func machOFile() throws -> MachOFile {
        try HostSlice.machOFile(at: libraryURL())
    }

    private static let source = """
    import Foundation

    // Protocols and their default implementations.

    public protocol Greeting {
        func greet() -> String
        var tone: Int { get }
    }
    extension Greeting {
        public func greet() -> String { "hello \\(tone)" }
        public var loudness: Int { tone + 1 }
    }
    public enum Namespace {
        public protocol NestedGreeting {
            func nestedGreet() -> String
        }
        public struct NestedValue {
            public var stored: Int = Int.random(in: 0 ... 9)
            public init() {}
            public func nestedMember() -> Int { stored }
        }
    }
    extension Namespace.NestedGreeting {
        public func nestedGreet() -> String { "nested" }
    }
    public protocol DescribingBase {}
    extension DescribingBase {
        public func describe() -> String { "base" }
    }
    public protocol Describing: DescribingBase {
        func describe() -> String
    }
    extension String {
        public protocol GreetingInExtension: DescribingBase {
            func describe() -> String
        }
        public struct ValueInExtension {
            public init() {}
            public func memberInExtension() -> Int { 1 }
        }
        public func stringMember() -> Int { count }
    }

    extension Notification.Name {
        public static var entryFixtureName: Notification.Name { Notification.Name("entry") }
    }

    // Types of the image, with extensions and conformances.

    public struct Container<Element> {
        public var value: Element
        public init(value: Element) { self.value = value }
        public func overloaded(_ number: Int) -> Int { number + 1 }
        public func overloaded(_ text: String) -> String { text + "1" }
        public static func make(_ element: Element) -> Container { Container(value: element) }
        public static var shared: Int { get { sharedStorage } set { sharedStorage = newValue } }
        public subscript(position: Int) -> Int { get { position } set { print(newValue) } }
    }
    nonisolated(unsafe) private var sharedStorage: Int = 0
    // Moved here from another module, whose name it keeps. An extension of it
    // is one of another module's type to the compiler, so what is declared
    // there has the extension for a parent.
    @available(macOS 10.15, *)
    @_originallyDefinedIn(module: "InterfaceEntryFixtureOrigin", macOS 14.0)
    public struct Moved {
        public init() {}
    }
    extension Moved {
        public struct MovedValue {
            public init() {}
            public func movedMember() -> Int { 1 }
        }
        public protocol MovedGreeting {
            func movedGreet()
        }
    }
    extension Container {
        public struct DeclaredInExtension {
            public init() {}
        }
        public func extensionMember() -> Int { 2 }
    }
    extension Container where Element == Int {
        public func sum() -> Int { value }
    }
    extension Container: Greeting {
        public func greet() -> String { "container" }
        public var tone: Int { 3 }
    }
    open class Owner {
        nonisolated(unsafe) public static var ownerCount: Int = 0
        public var name: String
        public init(name: String) { self.name = name }
        open func open() { print(name) }
        deinit { print("deinit", name) }
    }
    public struct Token: ~Copyable {
        public var identifier: Int
        public init(identifier: Int) { self.identifier = identifier }
        deinit { print("token", identifier) }
    }

    // Types of other images, and one imported from C.

    extension Date: Greeting {
        public var tone: Int { 4 }
    }
    extension ComparisonResult: Greeting {
        public var tone: Int { 5 }
    }
    extension ComparisonResult {
        public static var importedTypeExtensionMember: Int { 6 }
        public struct DeclaredInImportedType {
            public init() {}
        }
    }
    @inline(never) public func rawValue<Value: RawRepresentable>(of value: Value) -> Value.RawValue { value.rawValue }
    @inline(never) public func hashValue<Value: Hashable>(of value: Value) -> Int { value.hashValue }
    public func exerciseImportedConformances(_ result: ComparisonResult) -> Int {
        rawValue(of: result) + hashValue(of: result)
    }

    // Objective-C protocols, and the classes that adopt them in categories.

    @objc public protocol ObjCGreeting {
        func objcGreet()
    }
    extension ObjCGreeting {
        public func objcGreetTwice() { objcGreet(); objcGreet() }
    }
    @objc private protocol PrivateObjCGreeting {
        func privateObjCGreet()
    }
    extension ByteCountFormatter: ObjCGreeting {
        public func objcGreet() { print("bytes") }
    }
    extension DateComponentsFormatter: Greeting, ObjCGreeting {
        public var tone: Int { 7 }
        public func objcGreet() { print("components") }
    }
    extension PersonNameComponentsFormatter: PrivateObjCGreeting {
        func privateObjCGreet() { print("private") }
    }
    public func exercisePrivateGreeting() {
        (PersonNameComponentsFormatter() as AnyObject as? PrivateObjCGreeting)?.privateObjCGreet()
    }
    """
}
