import Foundation
import Testing
import MachOKit
import MachOFoundation
@_spi(Support) import SwiftInterface
@_spi(Support) import SwiftPrinting
import Semantic
import SwiftSectionFixtureSupport

/// An enum's cases are records of its field descriptor as a struct's stored
/// properties are. `case wrappedValue` was read as the `wrappedValue` property
/// a property wrapper declares, and the enum printed `@propertyWrapper`.
@Suite(.serialized)
struct WrappedValueEnumCaseTests {
    private static let source = """
    /// For the `__DATA` segment the readers want.
    public class Anchor { public init() {} }

    public enum Component { case wrappedValue, projectedValue }
    public enum PayloadComponent { case wrappedValue(Int), name(String) }

    @propertyWrapper public struct Stored {
        public var wrappedValue: Int
        public init(wrappedValue: Int) { self.wrappedValue = wrappedValue }
    }

    /// An enum may be a property wrapper too, by a computed property.
    @propertyWrapper public enum Lazy {
        case uninitialized
        case initialized(Int)
        public var wrappedValue: Int { 0 }
        public init(wrappedValue: Int) { self = .initialized(wrappedValue) }
    }
    """

    @Test func anEnumCaseIsNoWrappedValueProperty() async throws {
        let libraryURL = try FixtureCompiler.shared.dynamicLibrary(
            named: "WrappedValueEnumCaseFixture",
            language: .swift,
            source: Self.source,
            arguments: ["-swift-version", "5", "-Onone"]
        )
        let builder = try SwiftInterfaceBuilder(configuration: SwiftInterfaceBuilderConfiguration(), eventHandlers: [], in: HostSlice.machOFile(at: libraryURL))
        try await builder.prepare()
        let interface = try await builder.printRoot().string
        let lines = interface.split(separator: "\n").map(String.init)

        func printsAttribute(aboveTypeStartingWith header: String) throws -> Bool {
            let index = try #require(lines.firstIndex { $0.hasPrefix(header) || $0.hasPrefix("@propertyWrapper \(header)") }, "\(header) not in:\n\(interface)")
            return lines[index].hasPrefix("@propertyWrapper") || (index > 0 && lines[index - 1] == "@propertyWrapper")
        }
        #expect(try !printsAttribute(aboveTypeStartingWith: "enum Component"), "\(interface)")
        #expect(try !printsAttribute(aboveTypeStartingWith: "enum PayloadComponent"), "\(interface)")
        #expect(try printsAttribute(aboveTypeStartingWith: "struct Stored"), "\(interface)")
        #expect(try printsAttribute(aboveTypeStartingWith: "enum Lazy"), "\(interface)")
    }
}
