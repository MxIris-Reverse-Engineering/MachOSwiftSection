@testable import LegacySwiftMetadata
import MachOBase
import MachOKit
import SwiftSectionFixtureSupport
import Testing

private typealias Assembly = Swift4_2Assembly

/// Records are read whole. One that ends where its segment does has nothing
/// behind it that a read of too much would find.
@Suite
struct SegmentEndRecordTests {
    private static let segmentName = "__TAIL"

    /// A segment that ends with `assembly`, which is `size` bytes long.
    private static func segment(endingWith assembly: String, size: Int) -> LegacyMetadataFixture.Section {
        // At least as much as any linker rounds a segment up to.
        .init("\(segmentName),__records", ".p2align 14\n.space 0x4000 - \(size)\n\(assembly)")
    }

    /// What the tests are about, and nothing but the linker sees to.
    private static func requireRecord(_ symbol: String, ofSize size: Int, endsSegmentOf machOFile: MachOFile) throws {
        let segment = try #require(LegacyImage(machOFile).segments.first { $0.name == segmentName })
        try #require(machOFile.symbolAddress(symbol) + UInt64(size) == segment.address + UInt64(segment.fileSize))
    }

    @Test("A class whose descriptor is cut off is skipped; its neighbors stay")
    func truncatedClassDescriptor() throws {
        let truncatedSize = 24
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift4_2Library: "TruncatedClassDescriptor",
            types: ["First", "Truncated", "Last"],
            records: [
                Assembly.module("Module", name: "Drawing"),
                Assembly.class("First", name: "First", parent: "Module"),
                Assembly.class("Last", name: "Last", parent: "Module"),
            ],
            names: [Assembly.string("Truncated_name", "Truncated")]
        ).adding(Self.segment(endingWith: """
        "_Truncated":
        .long 0x40050
        \(Assembly.reference(to: "Module"))
        \(Assembly.reference(to: "Truncated_name"))
        \(Assembly.reference(to: "legacy_fixture_function"))
        .long 0
        .long 2
        """, size: truncatedSize)))
        try Self.requireRecord("_Truncated", ofSize: truncatedSize, endsSegmentOf: library.originalFile)

        #expect(try library.typeNames == ["Drawing.First", "Drawing.Last"])
        #expect(try library.skippedAddresses(of: "__swift4_types") == [library.originalFile.symbolAddress("_Truncated")])
    }

    /// The zero word is all there is behind the last step: less than a step.
    @Test("The path to an associated type may end with its segment")
    func associatedTypePath() throws {
        let pathSize = 16
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift4_2Library: "AssociatedTypePathAtSegmentEnd",
            types: ["Store"],
            records: [
                Assembly.module("Module", name: "Drawing"),
                Assembly.structure("Store", name: "Store", parent: "Module", genericSignature: .init(parameterCount: 1, requirements: [
                    .anyObject(Assembly.Requirement.associatedType(path: "Item_path")),
                ])),
            ],
            data: [Assembly.protocol("Container", mangledName: "$S7Drawing9ContainerP", requirementKinds: [6], associatedTypeNames: "Item")]
        ).adding(Self.segment(
            endingWith: Assembly.associatedTypePath("Item_path", parameterIndex: 0, protocolReference: Assembly.reference(to: "Container"), requirementIndex: 0),
            size: pathSize
        )))
        try Self.requireRecord("_Item_path", ofSize: pathSize, endsSegmentOf: library.originalFile)

        #expect(library.source.skippedRecords.isEmpty)
        #expect(try library.requirements(of: library.type(named: "Drawing.Store")) == ["A.Drawing.Container.Item: AnyObject"])
    }

    /// The metadata is cut off right behind the pointer to the descriptor,
    /// which is all that is wanted of it.
    @Test("Class metadata cut off behind its descriptor leads to the new one all the same")
    func truncatedClassMetadata() throws {
        let truncatedSize = 72
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift4_2Library: "TruncatedClassMetadata",
            types: ["Canvas"],
            records: [
                Assembly.module("Module", name: "Drawing"),
                Assembly.class("Canvas", name: "Canvas", parent: "Module"),
            ],
            data: ["""
            .p2align 3
            "_Canvas_data":
            .space 24
            .quad "_Canvas_runtime_name"
            "_Canvas_runtime_name":
            .asciz "_TtC7Drawing6Canvas"
            .p2align 3
            """]
        ).adding(Swift3Assembly.classList("Canvas_metadata")).adding(Self.segment(endingWith: """
        "_Canvas_metadata":
        .space 32
        .quad "_Canvas_data" + 1
        .space 24
        .quad "_Canvas"
        """, size: truncatedSize)))
        try Self.requireRecord("_Canvas_metadata", ofSize: truncatedSize, endsSegmentOf: library.originalFile)

        let descriptorSlot = try library.originalFile.symbolAddress("_Canvas_metadata") + 64
        let newDescriptorAddress = try library.machOFile.symbolAddress("_Canvas")
        #expect(try newDescriptorAddress != library.originalFile.symbolAddress("_Canvas"))
        #expect(try LegacyImage(library.machOFile).pointerSlot(at: descriptorSlot) == .address(newDescriptorAddress))
    }

    /// The object ends with the word that tells the two kinds of class apart,
    /// 40 bytes short of a Swift class's metadata.
    @Test("An Objective-C class object may end with its segment")
    func objectiveCClassObject() throws {
        let classObjectSize = 40
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift3Library: "ClassObjectAtSegmentEnd",
            release: .swift3,
            types: [Swift3Assembly.typeRecord(.descriptor("Canvas"))],
            records: [Swift3Assembly.type("Canvas", kind: .class, mangledName: "C7Drawing6Canvas")],
            data: [
                Swift3Assembly.classObject("Canvas_object", descriptor: "Canvas", superclass: "View_object", runtimeName: "_TtC7Drawing6Canvas"),
                """
                .p2align 3
                "_View_data":
                .space 24
                .quad "_View_runtime_name"
                "_View_runtime_name":
                .asciz "CKView"
                .p2align 3
                """,
            ]
        ).adding(Swift3Assembly.classList("Canvas_object")).adding(Self.segment(endingWith: """
        "_View_object":
        .space 32
        .quad "_View_data"
        """, size: classObjectSize)))
        try Self.requireRecord("_View_object", ofSize: classObjectSize, endsSegmentOf: library.originalFile)

        #expect(library.source.skippedRecords.isEmpty)
        #expect(try library.superclassName(of: library.class(named: "Drawing.Canvas")) == "__C.CKView")
    }
}
