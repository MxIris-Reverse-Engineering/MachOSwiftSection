import Foundation
import Testing
import MachOKit
import MachOFoundation
@testable import MachOSwiftSection
@testable import SwiftLayout
import SwiftSectionFixtureSupport

/// `unowned` storage has one extra inhabitant, null, and an `Optional`
/// reference stores its `nil` there: none is left, and an enum over such a
/// field needs a tag byte. Compared with the metadata the runtime builds.
@Suite(.serialized)
struct OptionalUnownedReferenceLayoutTests {
    private static let moduleName = "OptionalUnownedReferenceFixture"

    private static let source = """
    public final class Referent { public init() {} }
    public struct PlainHolder { public unowned var reference: Referent }
    public struct OptionalHolder { public unowned var reference: Referent? }
    public enum OptionalChoice { case holder(OptionalHolder), none }
    public protocol Bound: AnyObject {}
    public struct OptionalExistentialHolder { public unowned var reference: (any Bound)? }
    public struct OptionalUnmanagedHolder { public unowned(unsafe) var reference: Referent? }
    public struct UnmanagedExistentialHolder { public unowned(unsafe) var reference: any Bound }
    public struct OptionalUnmanagedExistentialHolder { public unowned(unsafe) var reference: (any Bound)? }
    """

    private static func loadedImage() throws -> MachOImage {
        let library = try FixtureCompiler.shared.dynamicLibrary(
            named: moduleName,
            language: .swift,
            source: source,
            arguments: ["-swift-version", "5", "-Onone", "-target", "arm64-apple-macosx15.0"]
        )
        _ = library.path.withCString { dlopen($0, RTLD_NOW) }
        return try #require(MachOImage(name: library.deletingPathExtension().lastPathComponent))
    }

    @Test(arguments: [
        "PlainHolder", "OptionalHolder", "OptionalChoice", "OptionalExistentialHolder",
        "OptionalUnmanagedHolder", "UnmanagedExistentialHolder", "OptionalUnmanagedExistentialHolder",
    ])
    func theStaticLayoutIsTheRuntimes(typeName: String) throws {
        let machOImage = try Self.loadedImage()
        let descriptor = try #require(try machOImage.swift.typeContextDescriptors.first { try $0.namedContextDescriptor.name(in: machOImage.context) == typeName })
        let staticLayout = try StaticLayoutCalculator(machO: machOImage).typeLayout(forDescriptor: descriptor)
        let accessor = try #require(try descriptor.typeContextDescriptor.metadataAccessorFunction(in: machOImage.context))
        let runtimeLayout = try accessor(request: .init()).value.resolve(in: machOImage.context).valueWitnessTable(in: machOImage.context).typeLayout
        #expect(staticLayout.size == Int(runtimeLayout.size))
        #expect(staticLayout.stride == Int(runtimeLayout.stride))
        #expect(staticLayout.extraInhabitantCount == Int(runtimeLayout.extraInhabitantCount))
    }
}
