@testable import LegacySwiftMetadata
import MachOBase
import MachOKit
import MachOSwiftSection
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

    /// Class metadata that is cut off right behind the reference to the
    /// descriptor, which `descriptor` is the directive for.
    private static func truncatedClassMetadata(_ symbol: String, superclass: String? = nil, descriptor: String) -> String {
        """
        "_\(symbol)":
        .quad 0
        .quad \(superclass.map { "\"_\($0)\"" } ?? "0")
        .space 16
        .quad "_\(symbol)_data" + 1
        .space 16
        .long 112
        .long 16
        \(descriptor)
        """
    }

    private static let truncatedClassMetadataSize = 72

    /// What the metadata at the symbol has in front of its descriptor, and
    /// Objective-C has the name in.
    private static func classData(of symbol: String, runtimeName: String) -> String {
        """
        .p2align 3
        "_\(symbol)_data":
        .space 24
        .quad "_\(symbol)_runtime_name"
        "_\(symbol)_runtime_name":
        .asciz "\(runtimeName)"
        .p2align 3
        """
    }

    /// Where the metadata at the symbol leads in the file that was rewritten.
    private static func descriptorOffset(inClassMetadata symbol: String, of library: UpgradedLibrary) throws -> Int {
        let slot = try library.originalFile.symbolAddress(symbol) + 64
        let address: UInt64 = try library.machOFile.readElement(offset: library.machOFile.resolveOffset(at: slot))
        return library.machOFile.resolveOffset(at: address)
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

    /// What is left of it has the witness table, which is not taken from half a
    /// record.
    @Test("A conformance stays without its witness table when the pattern for that is cut off")
    func truncatedWitnessTablePattern() throws {
        let truncatedSize = 12
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift4_2Library: "TruncatedWitnessTablePattern",
            types: ["Point"],
            conformances: ["Truncated"],
            records: [
                Assembly.module("Module", name: "Drawing"),
                Assembly.structure("Point", name: "Point", parent: "Module"),
                Assembly.conformance("Truncated", of: .descriptor("Point"), to: Assembly.reference(to: "Container"), witnessTable: .function("Truncated_function")),
                Assembly.witnessTableFunction("Truncated_function", .instantiating("Truncated_record")),
            ],
            data: [
                Assembly.protocol("Container", mangledName: "$S7Drawing9ContainerP"),
                Assembly.witnessTable("Truncated_table", conformance: "Truncated"),
            ]
        ).adding(Self.segment(endingWith: """
        "_Truncated_record":
        .short 2
        .short 0
        .long 0
        \(Assembly.reference(to: "Truncated_table"))
        """, size: truncatedSize)))
        try Self.requireRecord("_Truncated_record", ofSize: truncatedSize, endsSegmentOf: library.originalFile)

        #expect(try library.conformanceDescriptions == ["Drawing.Point: Drawing.Container"])
        #expect(try library.conformances.map(\.descriptor.layout.witnessTablePattern.isNull) == [true])
        #expect(try library.skippedAddresses(of: "__swift4_proto") == [library.originalFile.symbolAddress("_Truncated")])
        #expect(library.source.unrecordedFacts.contains(.conformanceWitnesses))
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

    /// Two numbers about its witness table are behind them, which nothing here
    /// asks for.
    @Test("A protocol of 3.0 to 4.0 may end with its flags", arguments: Swift3Release.allCases)
    func protocolOfSwift3(release: Swift3Release) throws {
        let protocolSize = 72
        let symbol = release.spelling("_TMp7Drawing5Paint", "_T07Drawing5PaintMp")
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift3Library: "Swift3ProtocolAtSegmentEnd",
            release: release,
            types: [Swift3Assembly.typeRecord(.descriptor("Point"))],
            records: [Swift3Assembly.type("Point", kind: .structure, mangledName: release.spelling("V7Drawing5Point", "7Drawing5PointV"))],
            names: [Assembly.string("Paint_type", release.spelling("_TtP7Drawing5Paint_", "_T07Drawing5Paint_pD"))]
        ).adding(Self.segment(endingWith: """
        "_\(symbol)":
        .quad 0
        .quad "_Paint_type"
        .space 48
        .long 72
        .long \(Swift3Assembly.anyProtocolFlags)
        """, size: protocolSize)))
        try Self.requireRecord("_\(symbol)", ofSize: protocolSize, endsSegmentOf: library.originalFile)

        #expect(library.source.skippedRecords.isEmpty)
        #expect(try library.protocols.map { try library.name(of: $0) } == ["Drawing.Paint"])
    }

    // MARK: - Class metadata

    /// A private class, whose enclosing type only the name in its class object
    /// says, and that is found through the metadata too.
    @Test("Class metadata of 4.2 that is cut off behind its descriptor leads to the new one all the same")
    func truncatedClassMetadataOfSwift4_2() throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift4_2Library: "TruncatedClassMetadata",
            types: ["Canvas", "Layer"],
            records: [
                Assembly.module("Module", name: "Drawing"),
                Assembly.class("Canvas", name: "Canvas", parent: "Module"),
                Assembly.anonymousContext("Layer_context", parent: "Module"),
                Assembly.class("Layer", name: "Layer", parent: "Layer_context"),
            ],
            data: [Self.classData(of: "Layer_metadata", runtimeName: "_TtCC7Drawing6CanvasP33_0123456789ABCDEF0123456789ABCDEF5Layer")]
        ).adding(Swift3Assembly.classList("Layer_metadata")).adding(Self.segment(
            endingWith: Self.truncatedClassMetadata("Layer_metadata", descriptor: ".quad \"_Layer\""),
            size: Self.truncatedClassMetadataSize
        )))
        try Self.requireRecord("_Layer_metadata", ofSize: Self.truncatedClassMetadataSize, endsSegmentOf: library.originalFile)

        #expect(library.source.skippedRecords.isEmpty)
        #expect(try library.typeNames == ["Drawing.Canvas", "Drawing.Canvas.Layer"])
        #expect(try Self.descriptorOffset(inClassMetadata: "_Layer_metadata", of: library) == library.class(named: "Drawing.Canvas.Layer").descriptor.offset)
    }

    @Test("A protocol of 4.2 keeps its superclass when the metadata of that is cut off behind the descriptor")
    func truncatedSuperclassOfProtocol() throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift4_2Library: "TruncatedSuperclassOfProtocol",
            types: ["Canvas"],
            protocols: ["Paint"],
            records: [
                Assembly.module("Module", name: "Drawing"),
                Assembly.class("Canvas", name: "Canvas", parent: "Module"),
                Assembly.class("Base", name: "Base", parent: "Module"),
            ],
            data: [
                Assembly.protocol("Paint", mangledName: "$S7Drawing5PaintP", flags: Assembly.classProtocolFlags, superclass: "Base_metadata", requirements: []),
                Self.classData(of: "Base_metadata", runtimeName: "_TtC7Drawing4Base"),
            ]
        ).adding(Self.segment(
            endingWith: Self.truncatedClassMetadata("Base_metadata", descriptor: ".quad \"_Base\""),
            size: Self.truncatedClassMetadataSize
        )))
        try Self.requireRecord("_Base_metadata", ofSize: Self.truncatedClassMetadataSize, endsSegmentOf: library.originalFile)

        #expect(library.source.skippedRecords.isEmpty)
        #expect(try library.signature(of: library.protocol(named: "Drawing.Paint")) == ["A : Drawing.Base"])
    }

    @Test("Class metadata of 3.0 to 4.0 that is cut off behind its descriptor still says what it has", arguments: Swift3Release.allCases)
    func truncatedClassMetadataOfSwift3(release: Swift3Release) throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift3Library: "Swift3TruncatedClassMetadata",
            release: release,
            types: [Swift3Assembly.typeRecord(.descriptor("Canvas"))],
            records: [Swift3Assembly.type("Canvas", kind: .class, mangledName: release.spelling("C7Drawing6Canvas", "7Drawing6CanvasC"), genericParameters: .init(argumentOffset: 10))],
            data: [Self.classData(of: "Canvas_object", runtimeName: "_TtC7Drawing6Canvas")],
            undefinedSymbols: ["OBJC_CLASS_$_CKView"]
        ).adding(Swift3Assembly.classList("Canvas_object")).adding(Self.segment(
            endingWith: Self.truncatedClassMetadata("Canvas_object", superclass: "OBJC_CLASS_$_CKView", descriptor: ".quad \"_Canvas\" - ."),
            size: Self.truncatedClassMetadataSize
        )))
        try Self.requireRecord("_Canvas_object", ofSize: Self.truncatedClassMetadataSize, endsSegmentOf: library.originalFile)

        #expect(library.source.skippedRecords.isEmpty)
        let canvas = try library.class(named: "Drawing.Canvas")
        #expect(try library.superclassName(of: canvas) == "__C.CKView")
        #expect(canvas.descriptor.metadataPositiveSizeInWordsOrExtraClassFlags == 12)
        #expect(try Self.descriptorOffset(inClassMetadata: "_Canvas_object", of: library) == canvas.descriptor.offset)
    }

    @Test("So does the metadata in the pattern of a generic class", arguments: Swift3Release.allCases)
    func truncatedClassMetadataInPattern(release: Swift3Release) throws {
        let addressPoint = 16
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift3Library: "Swift3TruncatedClassMetadataInPattern",
            release: release,
            types: [Swift3Assembly.typeRecord(.descriptor("Box"))],
            records: [Swift3Assembly.type("Box", kind: .class, mangledName: release.spelling("C7Drawing3Box", "7Drawing3BoxC"), genericParameters: .init(parameterCount: 1, argumentOffset: 10, pattern: "Box_pattern"))],
            data: [Self.classData(of: "Box_metadata", runtimeName: "_TtC7Drawing3Box")]
        ).adding(Self.segment(
            endingWith: Swift3Assembly.genericPattern(
                "Box_pattern",
                addressPoint: addressPoint,
                metadata: Self.truncatedClassMetadata("Box_metadata", descriptor: ".quad \"_Box\" - .")
            ),
            // The header and the private data are in front of the metadata.
            size: 16 + 128 + addressPoint + Self.truncatedClassMetadataSize
        )))
        try Self.requireRecord("_Box_metadata", ofSize: Self.truncatedClassMetadataSize, endsSegmentOf: library.originalFile)

        #expect(library.source.skippedRecords.isEmpty)
        let box = try library.class(named: "Drawing.Box")
        #expect(box.descriptor.metadataPositiveSizeInWordsOrExtraClassFlags == 12)
        #expect(try Self.descriptorOffset(inClassMetadata: "_Box_metadata", of: library) == box.descriptor.offset)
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
