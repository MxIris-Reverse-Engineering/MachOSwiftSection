import Foundation
import Testing
import MachOKit
import MachOFoundation
@testable import MachOSwiftSection
@_spi(Internals) import SwiftInspection
@testable import SwiftThunkAnalysis
import SwiftSectionFixtureSupport

/// A generic argument buffer — the one an accessor thunk reads its owner's
/// arguments from, the one a metadata accessor takes — opens with one
/// length word per pack shape class, before the parameters and the witness
/// tables (`swift/include/swift/ABI/GenericContext.h`,
/// `GenericPackShapeHeader`). The thunk analysis counted the owner's words
/// from the first parameter, and the accessor's prefix by its packs — a
/// pack of witness tables included — rather than by its shape classes;
/// either way every later word was read as its neighbour (2026-12-04
/// codebase audit, finding 6).
@Suite
struct ParameterPackThunkLayoutTests {
    private static let moduleName = "ParameterPackThunkLayoutFixture"

    /// `FixtureAnchor` is ballast: a fixture dylib with no class has no
    /// `__DATA` segment, which older MachOKit releases mis-walked.
    /// `Box`'s one shape class covers two packs: `Trailing`'s metadata and
    /// its witness tables for `Shape`.
    private static let source = """
    public final class FixtureAnchor {}

    public protocol Shape {}

    public struct PackOwner<Leading, each Trailing> {
        public var leading: Leading
        public var trailing: (repeat each Trailing)
    }

    public struct Box<Leading, each Trailing: Shape>: Shape {
        public init() {}
    }
    """

    private static func machOFile() throws -> MachOFile {
        let library = try FixtureCompiler.shared.dynamicLibrary(
            named: moduleName,
            language: .swift,
            source: source,
            arguments: ["-swift-version", "5", "-Onone", "-target", "arm64-apple-macosx15.0"]
        )
        return try HostSlice.machOFile(at: library)
    }

    private static func typeDescriptor(named name: String, in machOFile: MachOFile) throws -> TypeContextDescriptorWrapper {
        try #require(try machOFile.swift.typeContextDescriptors.first { try $0.namedContextDescriptor.name(in: machOFile.context) == name }, "no \(name) in the fixture")
    }

    @Test func theOwnersPackLengthWordNamesNoParameter() throws {
        let machOFile = try Self.machOFile()
        let owner = try Self.typeDescriptor(named: "PackOwner", in: machOFile).typeContextDescriptor
        let genericContext = try #require(try owner.genericContext(in: machOFile.context))
        let depthLayout = GenericParameterDepthLayout.make(for: genericContext, ownedBy: owner, in: machOFile.context)
        for layout in [AccessorThunkOwnerLayout(genericContext: genericContext), AccessorThunkOwnerLayout(genericContext: genericContext, depthLayout: depthLayout)] {
            #expect(layout.genericParameterPosition(ofKeyArgumentAt: 0) == nil, "word 0 is the pack's length")
            let leading = try #require(layout.genericParameterPosition(ofKeyArgumentAt: 1))
            let trailing = try #require(layout.genericParameterPosition(ofKeyArgumentAt: 2))
            #expect(leading.depth == 0 && leading.index == 0)
            #expect(trailing.depth == 0 && trailing.index == 1)
        }
    }

    @Test func anAccessorTakesOneLengthWordPerShapeClass() throws {
        let machOFile = try Self.machOFile()
        let box = try Self.typeDescriptor(named: "Box", in: machOFile).typeContextDescriptor
        let slots = MachOThunkEnvironment(machO: machOFile).accessorArgumentSlots(ofDescriptorAt: box.offset, in: machOFile)
        #expect(slots == [.other, .type, .other, .witnessTable])
    }
}
