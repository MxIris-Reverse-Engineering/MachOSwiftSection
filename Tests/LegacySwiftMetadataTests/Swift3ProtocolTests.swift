import Foundation
@testable import LegacySwiftMetadata
import MachOBase
import MachOKit
import MachOSwiftSection
import SwiftSectionFixtureSupport
import Testing

private typealias Assembly = Swift3Assembly

extension Swift3Release {
    /// The one of two spellings this compiler has.
    fileprivate func spelling(_ swift3Spelling: String, _ swift4Spelling: String) -> String {
        switch self {
        case .swift3: swift3Spelling
        case .swift4: swift4Spelling
        }
    }

    /// The symbol of the descriptor of a protocol outside any type.
    fileprivate func descriptorSymbol(of protocolName: String, in moduleName: String = "Drawing") -> String {
        let name = "\(moduleName.utf8.count)\(moduleName)\(protocolName.utf8.count)\(protocolName)"
        return spelling("_TMp\(name)", "_T0\(name)Mp")
    }

    /// The type a value has of which nothing is known but that it conforms to
    /// the protocol.
    fileprivate func existentialType(of protocolName: String, in moduleName: String = "Drawing") -> String {
        let name = "\(moduleName.utf8.count)\(moduleName)\(protocolName.utf8.count)\(protocolName)"
        return spelling("_TtP\(name)_", "_T0\(name)_pD")
    }

    /// A protocol of the module `Drawing`, under the symbol a compiler gives
    /// it, which is what leads to it.
    fileprivate func swiftProtocol(_ name: String, flags: Int = Swift3Assembly.anyProtocolFlags, refining inheritedProtocols: [String?] = []) -> String {
        Swift3Assembly.protocol(descriptorSymbol(of: name), mangledName: existentialType(of: name), flags: flags, inheritedProtocols: inheritedProtocols)
    }
}

@Suite
struct Swift3ProtocolTests {
    private static let discriminator = "_0123456789ABCDEF0123456789ABCDEF"

    /// The type nothing here is about: with a list of types, there is a
    /// section header left for the list of protocols.
    private static func pointRecord(release: Swift3Release) -> String {
        Assembly.type("Point", kind: .structure, mangledName: release.spelling("V7Drawing5Point", "7Drawing5PointV"))
    }

    private static func fixture(_ name: String, release: Swift3Release, conformances: [String] = [], data: [String], undefinedSymbols: [String] = []) -> LegacyMetadataFixture {
        LegacyMetadataFixture(
            swift3Library: name,
            release: release,
            types: [Assembly.typeRecord(.descriptor("Point"))],
            conformances: conformances,
            records: [pointRecord(release: release)],
            data: data,
            undefinedSymbols: undefinedSymbols
        )
    }

    // MARK: - Names and flags

    @Test("A protocol has its name, its module and its flags, private or not", arguments: Swift3Release.allCases)
    func names(release: Swift3Release) throws {
        let hiddenSymbol = release.spelling("_TMp7DrawingP33\(Self.discriminator)6Hidden", "_T07Drawing6Hidden33\(Self.discriminator)LLMp")
        let failureSymbol = release.spelling("_TMps5Error", "_T0s5ErrorMp")
        let library = try UpgradedLibrary(Self.fixture("Swift3ProtocolNames", release: release, data: [
            release.swiftProtocol("Container", flags: Assembly.classProtocolFlags),
            Assembly.protocol(hiddenSymbol, mangledName: release.spelling("_TtP7DrawingP33\(Self.discriminator)6Hidden_", "_T07Drawing6Hidden33\(Self.discriminator)LL_pD")),
            // The number of a special protocol is not the same in both.
            Assembly.protocol(failureSymbol, mangledName: release.spelling("_TtPs5Error_", "_T0s5Error_pD"), flags: release == .swift3 ? 0x87 : 0x47),
        ]))
        let protocols = try library.protocols
        #expect(try protocols.map { try library.name(of: $0) } == [
            "Drawing.Container",
            "Drawing.(Hidden in \(Self.discriminator))",
            "Swift.Error",
        ])
        #expect(protocols.map(\.name) == ["Container", "Hidden", "Error"])
        #expect(protocols.map(\.protocolFlags.classConstraint) == [.class, .any, .any])
        #expect(protocols.map(\.protocolFlags.isResilient) == [false, false, false])
        #expect(protocols.map(\.protocolFlags.specialProtocolKind) == [SpecialProtocolKind.none, SpecialProtocolKind.none, SpecialProtocolKind.error])
        #expect(try protocols[0].descriptor.parent(in: library.context)?.resolved?.moduleContextDescriptor?.name(in: library.context) == "Drawing")
        #expect(library.source.skippedRecords.isEmpty)

        // What they require is not recorded.
        #expect(protocols.allSatisfy { $0.requirements.isEmpty })
        #expect(library.source.unrecordedFacts == .everySwift3File)

        // The symbols go to the new records, with the names of today.
        #expect(protocols.map { library.symbolNames(at: $0.descriptor.offset) } == [
            ["_$s7Drawing9ContainerMp"],
            ["_$s7Drawing6Hidden33\(Self.discriminator)LLMp"],
            ["_$ss5ErrorMp"],
        ])
        #expect(library.machOFile.sections64.contains { $0.sectionName == "__swift5_protos" })
    }

    @Test("The number Swift 3 had for AnyObject is not taken for the one of Error")
    func numberOfAnyObject() throws {
        let library = try UpgradedLibrary(Self.fixture("Swift3AnyObjectNumber", release: .swift3, data: [
            Swift3Release.swift3.swiftProtocol("Container", flags: 0x47),
        ]))
        #expect(try library.protocols.map(\.protocolFlags.specialProtocolKind) == [SpecialProtocolKind.none])
    }

    // MARK: - What a protocol asks of conforming types

    @Test("What a protocol refines is in its signature, and being a class only where nothing implies it", arguments: Swift3Release.allCases)
    func signatures(release: Swift3Release) throws {
        let elementSymbol = release.descriptorSymbol(of: "Element", in: "Other")
        let zebraSymbol = release.descriptorSymbol(of: "Zebra")
        let library = try UpgradedLibrary(Self.fixture(
            "Swift3ProtocolSignatures",
            release: release,
            data: [
                release.swiftProtocol("Plain"),
                release.swiftProtocol("Ordered", refining: [zebraSymbol, elementSymbol, release.descriptorSymbol(of: "Aardvark")]),
                release.swiftProtocol("ClassOnly", flags: Assembly.classProtocolFlags),
                release.swiftProtocol("RefinesAnyInClass", flags: Assembly.classProtocolFlags, refining: [zebraSymbol]),
                release.swiftProtocol("RefinesObjectiveC", flags: Assembly.classProtocolFlags, refining: ["NSCopying_protocol"]),
                release.swiftProtocol("RefinesOtherObjectiveC", flags: Assembly.classProtocolFlags, refining: ["OBJC_PROTOCOL_$_NSCoding"]),
                release.swiftProtocol("RefinesClassOnly", flags: Assembly.classProtocolFlags, refining: [zebraSymbol, release.descriptorSymbol(of: "ClassOnly")]),
                release.swiftProtocol("RefinesOtherImage", flags: Assembly.classProtocolFlags, refining: [elementSymbol]),
                // What `protocol RefinesAnyObject: AnyObject, Zebra` was in Swift 3.
                release.swiftProtocol("RefinesAnyObject", refining: ["AnyObject_protocol", zebraSymbol]),
                release.swiftProtocol("Zebra"),
                release.swiftProtocol("Aardvark"),
                Assembly.protocol("NSCopying_protocol", mangledName: "NSCopying", flags: 0),
                Assembly.protocol("AnyObject_protocol", mangledName: "_TtPs9AnyObject_", flags: 0),
            ],
            undefinedSymbols: [elementSymbol, "OBJC_PROTOCOL_$_NSCoding"]
        ))
        #expect(library.source.skippedRecords.isEmpty)
        #expect(try library.protocols.count == 11)
        let expectations: [(protocolName: String, constraints: [String])] = [
            ("Plain", []),
            ("Ordered", ["A: Drawing.Zebra", "A: _\(elementSymbol)", "A: Drawing.Aardvark"]),
            ("ClassOnly", ["A: AnyObject"]),
            ("RefinesAnyInClass", ["A: AnyObject", "A: Drawing.Zebra"]),
            // The protocol it refines already asks for a class.
            ("RefinesObjectiveC", ["A: NSCopying"]),
            ("RefinesOtherObjectiveC", ["A: _OBJC_PROTOCOL_$_NSCoding"]),
            ("RefinesClassOnly", ["A: Drawing.Zebra", "A: Drawing.ClassOnly"]),
            // Nothing here tells what the other image's asks for.
            ("RefinesOtherImage", ["A: AnyObject", "A: _\(elementSymbol)"]),
            ("RefinesAnyObject", ["A: AnyObject", "A: Drawing.Zebra"]),
        ]
        for (protocolName, constraints) in expectations {
            let signature = try library.signature(of: library.protocol(named: "Drawing.\(protocolName)"))
            #expect(signature == constraints, "\(protocolName)")
        }
    }

    @Test("Protocols that refine one another are written once each", arguments: Swift3Release.allCases)
    func circularInheritance(release: Swift3Release) throws {
        let library = try UpgradedLibrary(Self.fixture("Swift3CircularProtocols", release: release, data: [
            release.swiftProtocol("First", refining: [release.descriptorSymbol(of: "Second")]),
            release.swiftProtocol("Second", refining: [release.descriptorSymbol(of: "First"), release.descriptorSymbol(of: "Second")]),
        ]))
        #expect(try library.protocols.map(\.name) == ["First", "Second"])
        #expect(try library.signature(of: library.protocol(named: "Drawing.First")) == ["A: Drawing.Second"])
        #expect(try library.signature(of: library.protocol(named: "Drawing.Second")) == ["A: Drawing.First", "A: Drawing.Second"])
        #expect(library.source.skippedRecords.isEmpty)
    }

    // MARK: - Finding the protocols

    /// Only `Named` has a symbol that says what it is.
    @Test("Protocols are found through conformances, through what refines them, and by their symbols", arguments: Swift3Release.allCases)
    func findingProtocols(release: Swift3Release) throws {
        func unnamedProtocol(_ name: String, refining inheritedProtocols: [String?] = []) -> String {
            Assembly.protocol("\(name)_record", mangledName: release.existentialType(of: name), inheritedProtocols: inheritedProtocols)
        }
        let library = try UpgradedLibrary(Self.fixture(
            "Swift3FindingProtocols",
            release: release,
            conformances: [
                Assembly.conformance(of: .descriptor("Point"), to: Swift4_2Assembly.reference(to: "Direct_record")),
                Assembly.conformance(of: .descriptor("Point"), to: Swift4_2Assembly.reference(to: "Slot_record_slot", flags: 1)),
            ],
            data: [
                unnamedProtocol("Direct", refining: ["Refined_record"]),
                unnamedProtocol("Slot"),
                unnamedProtocol("Refined", refining: ["Deepest_record", "Direct_record"]),
                unnamedProtocol("Deepest"),
                release.swiftProtocol("Named"),
                // Nothing leads to it, and nothing can be said of it.
                unnamedProtocol("Lost"),
                Swift4_2Assembly.slot("Slot_record_slot", target: "Slot_record"),
            ]
        ))
        #expect(try library.protocols.map(\.name) == ["Direct", "Slot", "Refined", "Deepest", "Named"])
        #expect(library.source.skippedRecords.isEmpty)
    }

    @Test("Of two protocols with one name, the first is kept, and stands for both")
    func protocolsOfOneName() throws {
        let release = Swift3Release.swift4
        let library = try UpgradedLibrary(Self.fixture(
            "Swift3ProtocolsOfOneName",
            release: release,
            conformances: [
                Assembly.conformance(of: .descriptor("Point"), to: Swift4_2Assembly.reference(to: "Second")),
            ],
            data: [
                release.swiftProtocol("Container"),
                Assembly.protocol("Second", mangledName: release.existentialType(of: "Container")),
            ]
        ))
        #expect(try library.protocols.map(\.name) == ["Container"])
        #expect(try library.conformanceDescriptions == ["Drawing.Point: Drawing.Container"])
        #expect(try library.source.skippedRecords.map(\.address) == [library.originalFile.symbolAddress("_Second")])
    }

    // MARK: - Records that are left out

    @Test("A protocol that cannot be read costs that protocol, and those refining it only the refinement", arguments: Swift3Release.allCases)
    func damagedProtocols(release: Swift3Release) throws {
        let library = try UpgradedLibrary(Self.fixture(
            "Swift3DamagedProtocols",
            release: release,
            conformances: [
                Assembly.conformance(of: .descriptor("Point"), to: Swift4_2Assembly.reference(to: "Garbage")),
                Assembly.conformance(of: .descriptor("Point"), to: Swift4_2Assembly.reference(to: "Crowded")),
                Assembly.conformance(of: .descriptor("Point"), to: Swift4_2Assembly.reference(to: "NotProtocol")),
            ],
            data: [
                Assembly.protocol("Garbage", mangledName: "_T07Draw"),
                Assembly.protocol("Crowded", mangledName: release.existentialType(of: "Crowded"), inheritedProtocols: [release.descriptorSymbol(of: "Last")], claimedInheritedProtocolCount: 0x7FFF_FFFF_FFFF),
                Assembly.protocol("NotProtocol", mangledName: release.spelling("_TtV7Drawing5Point", "_T07Drawing5PointVD")),
                release.swiftProtocol("Refining", refining: [release.descriptorSymbol(of: "Last"), nil, "Garbage"]),
                release.swiftProtocol("Last"),
            ]
        ))
        #expect(try library.protocols.map(\.name) == ["Refining", "Last"])
        #expect(try library.signature(of: library.protocol(named: "Drawing.Refining")) == ["A: Drawing.Last"])

        // The conformances to them are gone as well.
        #expect(try library.conformances.isEmpty)
        let damagedProtocols = try ["Garbage", "Crowded", "NotProtocol"].map { try library.originalFile.symbolAddress("_\($0)") }
        let conformanceList = try library.originalFile.sectionAddress("__swift2_proto")
        let damagedConformances: [UInt64] = [conformanceList, conformanceList + 16, conformanceList + 32]
        #expect(Set(library.skippedAddresses(of: "__swift2_proto")) == Set(damagedProtocols + damagedConformances))
        // One for each protocol it refines that is missing.
        let refiningAddress = try library.originalFile.symbolAddress("_" + release.descriptorSymbol(of: "Refining"))
        #expect(library.skippedAddresses(of: "LC_SYMTAB") == [refiningAddress, refiningAddress])
    }

    @Test("An @objc protocol has no descriptor in Swift 5, and a conformance to it no record", arguments: Swift3Release.allCases)
    func objectiveCProtocols(release: Swift3Release) throws {
        let library = try UpgradedLibrary(Self.fixture(
            "Swift3ObjectiveCProtocols",
            release: release,
            conformances: [
                Assembly.conformance(of: .descriptor("Point"), to: Swift4_2Assembly.reference(to: "Delegate")),
                Assembly.conformance(of: .descriptor("Point"), to: Swift4_2Assembly.reference(to: release.descriptorSymbol(of: "Container"))),
            ],
            data: [
                Assembly.protocol("Delegate", mangledName: release.existentialType(of: "Delegate"), flags: Assembly.objectiveCDispatchProtocolFlags),
                release.swiftProtocol("Container"),
            ]
        ))
        #expect(try library.protocols.map(\.name) == ["Container"])
        #expect(try library.conformanceDescriptions == ["Drawing.Point: Drawing.Container"])
        #expect(try library.skippedAddresses(of: "__swift2_proto") == [library.originalFile.sectionAddress("__swift2_proto")])
    }

    /// Every image of the time has the headers of `__unwind_info` and
    /// `__eh_frame` to spare; this one loses them.
    @Test("Without a section header to spare, the protocols are in no list, and everything else is as it is")
    func noSectionHeaderToSpare() throws {
        let release = Swift3Release.swift4
        let fixture = Self.fixture(
            "Swift3NoHeaderToSpare",
            release: release,
            conformances: [Assembly.conformance(of: .descriptor("Point"), to: Swift4_2Assembly.reference(to: release.descriptorSymbol(of: "Container")))],
            data: [release.swiftProtocol("Container"), release.swiftProtocol("Other")]
        )
        var contents = try Data(contentsOf: fixture.libraryURL())
        for sectionName in ["__unwind_info", "__eh_frame", "__gcc_except_tab"] {
            while let name = contents.range(of: Data(sectionName.utf8)) {
                contents.replaceSubrange(name, with: repeatElement(UInt8(ascii: "x"), count: name.count))
            }
        }
        let library = try UpgradedLibrary(MachOFile(data: contents, imagePath: fixture.libraryURL().path))
        #expect(try library.typeNames == ["Drawing.Point"])
        #expect(!library.machOFile.sections64.contains { $0.sectionName == "__swift5_protos" })
        #expect(try library.conformanceDescriptions == ["Drawing.Point: Drawing.Container"])
        let protocolAddresses = try ["Container", "Other"].map { try library.originalFile.symbolAddress("_" + release.descriptorSymbol(of: $0)) }
        #expect(library.source.skippedRecords.map(\.address) == protocolAddresses)
        #expect(library.source.skippedRecords.allSatisfy { $0.reason.contains("section header") })
    }
}
