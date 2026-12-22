import Foundation
import Testing
import MachOKit
import MachOFoundation
@testable import MachOSwiftSection
@_spi(Internals) import SwiftInspection
@testable import SwiftLayout
import SwiftSectionFixtureSupport

/// Two files of one module each declare a `private struct Storage`, of
/// different sizes, and each lays out a holder around its own. The layout
/// engine's type index used to key both on `Module.Storage`: the second
/// descriptor replaced the first, and the first file's holder was laid out
/// around the second file's `Storage` — wrong offsets, printed as computed
/// ones (2026-11-29 codebase audit, finding 1).
///
/// With its symbols, the image names the anonymous context holding each
/// `Storage`, which carries the file's discriminator: the two get two keys.
/// Stripped, it no longer can; the name then resolves to neither, and the
/// field reads as unknown rather than as the other type.
@Suite
struct SameNamedPrivateTypeLayoutTests {
    private static let moduleName = "SameNamedPrivateTypeLayoutFixture"

    /// `FixtureAnchor` is ballast: a fixture dylib with no class has no
    /// `__DATA` segment, which older MachOKit releases mis-walked.
    private static let firstFile = """
    public final class FixtureAnchor {}

    private struct Storage {
        var byte: Int8 = 0
    }

    public struct NarrowHolder {
        private var storage = Storage()
        public var after: Int64 = 0
        public init() {}
    }
    """

    private static let secondFile = """
    private struct Storage {
        var first: Int64 = 0
        var second: Int64 = 0
        var third: Int64 = 0
    }

    public struct WideHolder {
        private var storage = Storage()
        public var after: Int8 = 0
        public init() {}
    }
    """

    /// The holders as the compiler lays them out: `after` follows a one-byte
    /// `Storage` at 8, a 24-byte one at 24.
    private static let expectedLayouts: [(holderName: String, afterOffset: Int, size: Int)] = [
        ("NarrowHolder", 8, 16),
        ("WideHolder", 24, 25),
    ]

    private func compiledLibrary() throws -> URL {
        try FixtureCompiler.shared.dynamicLibrary(
            named: Self.moduleName,
            language: .swift,
            sourceFiles: [
                FixtureSourceFile(name: "NarrowStorage.swift", contents: Self.firstFile),
                FixtureSourceFile(name: "WideStorage.swift", contents: Self.secondFile),
            ],
            arguments: ["-swift-version", "5", "-Onone", "-target", "arm64-apple-macosx15.0"]
        )
    }

    private func holderLayout(named holderName: String, in machOFile: MachOFile) throws -> AggregateFieldLayout {
        let descriptor = try #require(
            try machOFile.swift.typeContextDescriptors.first { try $0.namedContextDescriptor.name(in: machOFile.context) == holderName },
            "no \(holderName) in the fixture"
        )
        let calculator = StaticLayoutCalculator(imageUniverse: try ImageUniverse.singleImage(machOFile))
        return try calculator.fieldLayout(of: descriptor)
    }

    @Test func eachHolderIsLaidOutAroundItsOwnFilesStorage() throws {
        let machOFile = try HostSlice.machOFile(at: try compiledLibrary())
        for expected in Self.expectedLayouts {
            let layout = try holderLayout(named: expected.holderName, in: machOFile)
            let after = try #require(layout.fields.first { $0.fieldName == "after" })
            #expect(after.resolution == .computed, "\(expected.holderName).after: \(after.resolution)")
            #expect(after.offset == expected.afterOffset, "\(expected.holderName).after")
            #expect(layout.size == expected.size, "\(expected.holderName)")
        }
    }

    // MARK: - Classes

    /// Two files each declare a `private final class Cell`; one inherits two
    /// words of stored properties, so its fields start at 32, the other's at
    /// 16. A class's fields start where its ObjC class object's
    /// `instanceStart` says, and the engine's table of those keyed both
    /// classes on `Module.Cell` — the first one listed kept the key, and the
    /// other was laid out from its start (2026-12-04 codebase audit,
    /// finding 2; the 2026-11-29 fix kept this table's key, reasoning that a
    /// runtime name spells its discriminator — it does, but the key was
    /// printed without it). The subclass's file comes first, so it is the
    /// one listed first.
    private static let wideCellFile = """
    open class WideBase {
        public var first: Int64 = 0
        public var second: Int64 = 0
        public init() {}
    }

    private final class Cell: WideBase {
        var wideValue: Int64 = 0
    }

    public func makeWideCell() -> AnyObject { Cell() }
    """

    private static let narrowCellFile = """
    private final class Cell {
        var narrowValue: Int64 = 0
    }

    public func makeNarrowCell() -> AnyObject { Cell() }
    """

    @Test func eachSameNamedPrivateClassStartsItsFieldsAtItsOwnInstanceStart() throws {
        let library = try FixtureCompiler.shared.dynamicLibrary(
            named: "SameNamedPrivateClassLayoutFixture",
            language: .swift,
            sourceFiles: [
                FixtureSourceFile(name: "WideCell.swift", contents: Self.wideCellFile),
                FixtureSourceFile(name: "NarrowCell.swift", contents: Self.narrowCellFile),
            ],
            arguments: ["-swift-version", "5", "-Onone", "-target", "arm64-apple-macosx15.0"]
        )
        let machOFile = try HostSlice.machOFile(at: library)
        let cells = try machOFile.swift.typeContextDescriptors.filter { try $0.namedContextDescriptor.name(in: machOFile.context) == "Cell" }
        try #require(cells.count == 2, "\(cells.count) classes named Cell")
        let calculator = StaticLayoutCalculator(imageUniverse: try ImageUniverse.singleImage(machOFile))
        var offsetsByFieldName: [String: Int] = [:]
        for cell in cells {
            let layout = try calculator.fieldLayout(of: cell)
            let field = try #require(layout.fields.first)
            #expect(field.resolution == .computed, "\(field.fieldName): \(field.resolution)")
            offsetsByFieldName[field.fieldName] = field.offset
        }
        #expect(offsetsByFieldName == ["wideValue": 32, "narrowValue": 16])
    }

    @Test func aStrippedImageReadsTheNameItCannotTellApartAsAmbiguous() throws {
        // Without its local symbols, the `…MXX` symbols naming the anonymous
        // contexts among them.
        let machOFile = try HostSlice.machOFile(at: try CompiledFixtureCopies.strippedCopy(of: try compiledLibrary()))
        for expected in Self.expectedLayouts {
            let layout = try holderLayout(named: expected.holderName, in: machOFile)
            let storage = try #require(layout.fields.first { $0.fieldName == "storage" })
            let after = try #require(layout.fields.first { $0.fieldName == "after" })
            if storage.resolution == .computed {
                // Whatever still tells the two apart, the offsets are right.
                #expect(after.resolution == .computed && after.offset == expected.afterOffset, "\(expected.holderName).after: \(after.resolution) at \(after.offset)")
            } else {
                #expect(storage.resolution == .unknown(reason: .ambiguousTypeName(qualifiedTypeName: "\(Self.moduleName).Storage")), "\(expected.holderName).storage: \(storage.resolution)")
                #expect(after.resolution != .computed, "\(expected.holderName).after: \(after.resolution)")
            }
        }
    }
}
