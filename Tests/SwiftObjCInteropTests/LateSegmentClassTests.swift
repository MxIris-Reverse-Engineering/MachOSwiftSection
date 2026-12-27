import Foundation
import Testing
import MachOKit
import MachOFoundation
@testable import SwiftObjCInterop
import MachOSwiftSection
import SwiftSectionFixtureSupport

/// A class whose metadata lies in a segment behind zero-filled memory, as in the
/// GameServices framework Xcode ships: `__DATA_DIRTY` follows `__DATA`, whose
/// zero-filled tail takes addresses and no bytes of the file. The descriptor names
/// the metadata by its distance in memory; added to a file offset it led past the
/// class, and one the class list does not have was lost.
@Suite
struct LateSegmentClassTests {
    private static let source = """
    open class Base<Element> { public var element: Element; public init(_ element: Element) { self.element = element } }
    public final class Child: Base<Int> { public var name = "" }
    nonisolated(unsafe) public var zeroFilledMemory = InlineArray<0x40000, UInt8>(repeating: 0)
    """

    private static func library(movesData: Bool) throws -> MachOFile {
        let renames = ["__data", "__objc_data"].flatMap { section in
            ["-Xlinker", "-rename_section", "-Xlinker", "__DATA", "-Xlinker", section, "-Xlinker", "__DATA_DIRTY", "-Xlinker", section]
        }
        return try MachOFile(url: FixtureCompiler.shared.dynamicLibrary(
            named: "LateSegmentClass\(movesData ? "Moved" : "Control")",
            language: .swift,
            source: source,
            arguments: ["-swift-version", "5", "-target", "arm64-apple-macosx26.0"] + (movesData ? renames : [])
        ))
    }

    @Test(arguments: [false, true])
    func aClassWithoutAClassObjectIsFound(movesData: Bool) throws {
        let file = try Self.library(movesData: movesData)
        if movesData {
            let late = try #require(file.segments64.first { $0.segmentName == "__DATA_DIRTY" })
            #expect(late.virtualMemoryAddress != late.fileOffset, "the segment is not displaced, so this shows nothing")
        }
        let classes = SwiftClassWithoutClassObjectIndex.shared.classes(in: file)
        #expect(classes.contains { $0.name.hasSuffix("Child") && $0.kind == .genericAncestry }, "\(classes.map(\.name))")
    }
}
