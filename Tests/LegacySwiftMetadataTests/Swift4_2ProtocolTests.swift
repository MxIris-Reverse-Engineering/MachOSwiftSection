import Foundation
@testable import LegacySwiftMetadata
import MachOBase
import MachOKit
import MachOSwiftSection
import SwiftSectionFixtureSupport
import Testing

private typealias Assembly = Swift4_2Assembly

@Suite
struct Swift4_2ProtocolTests {
    @Test("A protocol has its name, its module and its flags, private or not")
    func names() throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift4_2Library: "ProtocolNames",
            types: [".long 0"],
            // The second goes through a slot, and a protocol listed twice is
            // one protocol.
            protocols: ["Container", Assembly.reference(to: "Hidden_slot", flags: 1), "Failure", "Container"],
            records: [Assembly.module("Module", name: "Drawing")],
            data: [
                Assembly.protocol("Container", mangledName: "$S7Drawing9ContainerP", flags: Assembly.classProtocolFlags | Assembly.resilientProtocolFlag, requirements: []),
                Assembly.protocol("Hidden", mangledName: "$S7Drawing6Hidden33_0123456789ABCDEF0123456789ABCDEFLLP"),
                Assembly.protocol("Failure", mangledName: "$Ss5ErrorP", flags: 0x447, requirements: []),
                Assembly.slot("Hidden_slot", target: "Hidden"),
            ]
        ))
        let protocols = try library.protocols
        #expect(try protocols.map { try library.name(of: $0) } == [
            "Drawing.Container",
            "Drawing.(Hidden in _0123456789ABCDEF0123456789ABCDEF)",
            "Swift.Error",
        ])
        #expect(protocols.map(\.name) == ["Container", "Hidden", "Error"])
        #expect(protocols.map(\.protocolFlags.classConstraint) == [.class, .any, .any])
        #expect(protocols.map(\.protocolFlags.isResilient) == [true, false, true])
        #expect(protocols.map(\.protocolFlags.specialProtocolKind) == [SpecialProtocolKind.none, SpecialProtocolKind.none, SpecialProtocolKind.error])
        #expect(try protocols[0].descriptor.parent(in: library.context)?.resolved?.moduleContextDescriptor?.name(in: library.context) == "Drawing")
        #expect(library.source.skippedRecords.isEmpty)
        #expect(library.source.unrecordedFacts == [.methodOverrides, .associatedTypeConstraints])
        let sectionNames = library.machOFile.sections64.map(\.sectionName)
        #expect(sectionNames.contains("__swift5_protos"))
        #expect(!sectionNames.contains("__swift4_protos"))
    }

    @Test("A protocol has its requirements, of the kind Swift 5 has for each")
    func requirements() throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift4_2Library: "ProtocolRequirements",
            types: [".long 0"],
            protocols: ["Container"],
            records: [Assembly.module("Module", name: "Drawing")],
            data: [
                Assembly.protocol("Container", mangledName: "$S7Drawing9ContainerP", requirements: [
                    .init(flags: 0),
                    .init(flags: 0x11, dispatchThunk: "legacy_fixture_function", defaultImplementation: "legacy_fixture_function"),
                    .init(flags: 0x01),
                    .init(flags: 0x02),
                    .init(flags: 0x06),
                    .init(flags: 0x13),
                    .init(flags: 0x14),
                    .init(flags: 0x15),
                    .init(flags: 0x06),
                    .init(flags: 0x07),
                ], associatedTypeNames: "Item Key"),
            ]
        ))
        let container = try library.protocol(named: "Drawing.Container")
        #expect(container.requirements.map(\.flags.kind) == [
            .baseProtocol,
            .method,
            .method,
            .`init`,
            .associatedTypeAccessFunction,
            .getter,
            .setter,
            // What was `materializeForSet`.
            .modifyCoroutine,
            .associatedTypeAccessFunction,
            .associatedConformanceAccessFunction,
        ])
        #expect(container.requirements.map(\.flags.isInstance) == [false, true, false, false, false, true, true, true, false, false])
        #expect(container.requirements.allSatisfy { !$0.flags.isAsync })
        let defaultImplementations = try container.requirements.map { try $0.defaultImplementationAddress(in: library.context) }
        #expect(try defaultImplementations[1] == library.offset(ofSymbol: "_legacy_fixture_function"))
        #expect(defaultImplementations.compactMap { $0 }.count == 1)
        #expect(try container.descriptor.associatedTypes(in: library.context) == ["Item", "Key"])
        #expect(library.source.skippedRecords.isEmpty)
    }

    // MARK: - What a protocol asks of conforming types

    @Test("What a protocol refines is in its signature, and being a class only where nothing implies it", arguments: [
        ("Plain", []),
        ("Ordered", ["A: Drawing.Zebra", "A: _$S5Other7ElementMp", "A: Drawing.Aardvark"]),
        ("ClassOnly", ["A: AnyObject"]),
        ("RefinesAnyInClass", ["A: AnyObject", "A: Drawing.Zebra"]),
        // The protocol it refines already asks for a class.
        ("RefinesObjectiveC", ["A: _OBJC_PROTOCOL_$_NSCopying"]),
        ("RefinesClassOnly", ["A: Drawing.Zebra", "A: Drawing.ClassOnly"]),
        // Nothing here tells what the other image's asks for.
        ("RefinesOtherImage", ["A: AnyObject", "A: _$S5Other7ElementMp"]),
    ] as [(String, [String])])
    func signatures(protocolName: String, constraints: [String]) throws {
        func swiftProtocol(_ name: String, isClassConstrained: Bool = false, refining inheritedProtocols: [String] = []) -> String {
            Assembly.protocol(
                name,
                mangledName: "$S7Drawing\(name.utf8.count)\(name)P",
                flags: isClassConstrained ? Assembly.classProtocolFlags : Assembly.anyProtocolFlags,
                inheritedProtocols: inheritedProtocols,
                requirements: [.init(flags: 0x11)]
            )
        }
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift4_2Library: "ProtocolSignatures",
            types: [".long 0"],
            protocols: ["Plain", "Ordered", "ClassOnly", "RefinesAnyInClass", "RefinesObjectiveC", "RefinesClassOnly", "RefinesOtherImage", "Zebra"],
            records: [Assembly.module("Module", name: "Drawing")],
            data: [
                swiftProtocol("Plain"),
                swiftProtocol("Ordered", refining: ["Zebra", "$S5Other7ElementMp", "Aardvark"]),
                swiftProtocol("ClassOnly", isClassConstrained: true),
                swiftProtocol("RefinesAnyInClass", isClassConstrained: true, refining: ["Zebra"]),
                swiftProtocol("RefinesObjectiveC", isClassConstrained: true, refining: ["OBJC_PROTOCOL_$_NSCopying"]),
                swiftProtocol("RefinesClassOnly", isClassConstrained: true, refining: ["Zebra", "ClassOnly"]),
                swiftProtocol("RefinesOtherImage", isClassConstrained: true, refining: ["$S5Other7ElementMp"]),
                swiftProtocol("Zebra"),
                // Not in the list, and complete all the same.
                swiftProtocol("Aardvark", refining: ["Zebra"]),
            ],
            undefinedSymbols: ["$S5Other7ElementMp", "OBJC_PROTOCOL_$_NSCopying"]
        ))
        let swiftProtocolRead = try library.protocol(named: "Drawing.\(protocolName)")
        #expect(try library.signature(of: swiftProtocolRead) == constraints)
        // They follow the signature, whatever its length.
        #expect(swiftProtocolRead.requirements.map(\.flags.kind) == [.method])
        #expect(library.source.skippedRecords.isEmpty)

        let ordered = try library.protocol(named: "Drawing.Ordered")
        guard case .protocol(.element(.swift(let unlistedDescriptor)))? = ordered.requirementInSignatures.last?.content else {
            Issue.record("no protocol of this image")
            return
        }
        let unlisted = try MachOSwiftSection.`Protocol`(descriptor: unlistedDescriptor, in: library.context)
        #expect(try library.signature(of: unlisted) == ["A: Drawing.Zebra"])
        #expect(unlisted.requirements.count == 1)
    }

    /// No 4.2 compiler wrote the reference, which its runtime declares all the
    /// same.
    @Test("A protocol keeps the class conforming types have to inherit from", arguments: [
        ("Swift_protocol", "Drawing.Base"),
        ("Objective_C_protocol", "__C.LegacyView"),
    ])
    func superclassConstraint(protocolSymbol: String, superclassName: String) throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift4_2Library: "ProtocolSuperclasses\(protocolSymbol)",
            types: ["Canvas"],
            protocols: [protocolSymbol],
            records: [
                Assembly.module("Module", name: "Drawing"),
                Assembly.class("Canvas", name: "Canvas", parent: "Module"),
                // Only the protocol leads to it.
                Assembly.class("Base", name: "Base", parent: "Module"),
            ],
            data: [
                Assembly.protocol("Swift_protocol", mangledName: "$S7Drawing5PaintP", flags: Assembly.classProtocolFlags, superclass: "Base_metadata", requirements: []),
                Assembly.protocol("Objective_C_protocol", mangledName: "$S7Drawing5PaintP", flags: Assembly.classProtocolFlags, superclass: "LegacyView_class", requirements: []),
                """
                .p2align 3
                "_Base_metadata":
                .space 32
                .quad 1
                .space 24
                .quad "_Base"
                .quad 0
                "_LegacyView_class":
                .space 32
                .quad "_LegacyView_data"
                "_LegacyView_data":
                .space 24
                .quad "_LegacyView_name"
                "_LegacyView_name":
                .asciz "LegacyView"
                """,
            ]
        ))
        // It takes in that conforming types are classes.
        #expect(try library.signature(of: library.protocol(named: "Drawing.Paint")) == ["A : \(superclassName)"])
        #expect(library.source.skippedRecords.isEmpty)
    }

    // MARK: - Damaged records

    @Test("A protocol that cannot be read costs that protocol, and those refining it only the refinement")
    func damagedProtocols() throws {
        let library = try UpgradedLibrary(LegacyMetadataFixture(
            swift4_2Library: "DamagedProtocols",
            types: [".long 0"],
            protocols: ["Damaged", ".long 0x40000000", "ObjectiveC", "Refining", "Last"],
            records: [Assembly.module("Module", name: "Drawing")],
            data: [
                // 9 is no kind of requirement.
                Assembly.protocol("Damaged", mangledName: "$S7Drawing7DamagedP", requirementKinds: [1, 9]),
                Assembly.protocol("ObjectiveC", mangledName: "NSLegacy", flags: 0, requirements: []),
                Assembly.protocol("Refining", mangledName: "$S7Drawing8RefiningP", inheritedProtocols: ["Last", "Damaged"], requirements: [.init(flags: 0x11)]),
                Assembly.protocol("Last", mangledName: "$S7Drawing4LastP"),
            ]
        ))
        #expect(try library.protocols.map(\.name) == ["Refining", "Last"])
        let refining = try library.protocol(named: "Drawing.Refining")
        #expect(try library.signature(of: refining) == ["A: Drawing.Last"])
        #expect(refining.requirements.count == 1)

        let listAddress = try library.originalFile.sectionAddress("__swift4_protos")
        let unreadableRecords = try [listAddress + 4] + ["_Damaged", "_ObjectiveC", "_Refining"].map { try library.originalFile.symbolAddress($0) }
        #expect(Set(library.skippedAddresses(of: "__swift4_protos")) == Set(unreadableRecords))
        #expect(library.source.skippedRecords.count == unreadableRecords.count)
    }
}

extension MachOFile {
    /// The unslid address of the section `name`.
    func sectionAddress(_ name: String) throws -> UInt64 {
        try #require(try LegacyImage(self).section(named: name), "no section \(name)").address
    }
}
