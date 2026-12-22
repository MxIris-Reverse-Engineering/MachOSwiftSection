import Foundation
import Testing
import MachOKit
import MachOFoundation
import Demangling
import MachOSwiftSection
@testable import SwiftDump
import SwiftDeclarationRendering
import Semantic
import SwiftSectionTestingSupport
import SwiftSectionFixtureSupport

/// A type-level member with a vtable slot is a `class` member, and the dump
/// says so once: `class func Host.make()`. The keyword comes from the slot's
/// descriptor, while the member's demangled name spells the same fact as
/// `static`, so a slot used to print both — `class func static Host.make()`
/// (issues #99 and #140).
///
/// The fixture carries each way a slot is named: a method, a getter and an
/// `async` method with an implementation, and a method whose implementation
/// dead-method elimination removed, leaving the slot behind.
@Suite(.serialized)
struct TypeLevelVTableSlotKeywordTests {
    private static let fixtureSource = """
    import Foundation

    open class Host {
        open class func make() -> Int { 1 }
        open class func load() async -> Int { 2 }
        open class var title: String { "host" }
        open func tick() -> Int { 3 }
    }

    class Removed: NSObject {
        @objc class func classTick() -> Int { 4 }
    }

    public func makeRemoved() -> AnyObject { Removed() }
    """

    private static let moduleName = "TypeLevelVTableSlotFixture"

    private func dump(ofClassNamed className: String) async throws -> String {
        let libraryURL = try FixtureCompiler.shared.dynamicLibrary(
            named: Self.moduleName,
            language: .swift,
            source: Self.fixtureSource,
            arguments: ["-O", "-wmo"]
        )
        let machOFile = try HostSlice.machOFile(at: libraryURL)
        for typeContextDescriptor in try machOFile.swift.typeContextDescriptors {
            guard case .class(let classDescriptor) = typeContextDescriptor,
                  try classDescriptor.name(in: machOFile.context) == className else { continue }
            let classType = try Class(descriptor: classDescriptor, in: machOFile.context)
            return try await classType.dump(using: .demangleOptions(.default), in: machOFile).string
        }
        Issue.record("the fixture is missing the class \(className)")
        return ""
    }

    @Test(arguments: [
        "/* [Method] */ class func \(moduleName).Host.make() -> Swift.Int",
        "/* [Method] */ class func \(moduleName).Host.load() async -> Swift.Int",
        "/* [Getter] */ class \(moduleName).Host.title.getter : Swift.String",
        "/* [Method] */ func \(moduleName).Host.tick() -> Swift.Int",
    ])
    func slotWithAnImplementationNamesItsMemberOnce(_ declaration: String) async throws {
        let output = try await dump(ofClassNamed: "Host")
        #expect(output.contains(declaration), "\(output)")
    }

    @Test func slotWhoseImplementationWasRemovedNamesItsMemberOnce() async throws {
        let output = try await dump(ofClassNamed: "Removed")
        #expect(output.contains("""
            // No implementation in this image (deleted method — slot retained for ABI)
            /* [Method] */ class func \(Self.moduleName).Removed.classTick() -> Swift.Int
        """), "\(output)")
    }

    /// The member lists below the vtable carry no descriptor keyword, so the
    /// `static` of the demangled name stays there.
    @Test func memberListKeepsTheStaticOfTheDemangledName() async throws {
        let output = try await dump(ofClassNamed: "Host")
        #expect(output.contains("\n    static \(Self.moduleName).Host.make() -> Swift.Int"), "\(output)")
    }
}
