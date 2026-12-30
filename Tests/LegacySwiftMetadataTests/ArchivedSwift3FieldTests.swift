import Foundation
import LegacySwiftMetadata
import MachOBase
import MachOKit
import MachOSwiftSection
import Testing

@Suite(.enabled(if: ArchivedSystem.isArchiveAvailable, "needs the archived macOS 10.12 to 10.15 files"))
struct ArchivedSwift3FieldTests {
    private struct Counts {
        var storedPropertyCount = 0
        var untypedStoredPropertyCount = 0
        var caseCount = 0
        var payloadCaseCount = 0
        var untypedPayloadCaseCount = 0

        var description: String {
            "\(storedPropertyCount) stored properties, \(Self.share(of: untypedStoredPropertyCount, in: storedPropertyCount)) without a type; "
                + "\(caseCount) cases, \(payloadCaseCount) with a payload, \(Self.share(of: untypedPayloadCaseCount, in: payloadCaseCount)) of them without its type"
        }

        private static func share(of part: Int, in whole: Int) -> String {
            "\(part) (\(whole == 0 ? 0 : part * 1000 / whole) per mille)"
        }

        static func + (left: Self, right: Self) -> Self {
            Self(
                storedPropertyCount: left.storedPropertyCount + right.storedPropertyCount,
                untypedStoredPropertyCount: left.untypedStoredPropertyCount + right.untypedStoredPropertyCount,
                caseCount: left.caseCount + right.caseCount,
                payloadCaseCount: left.payloadCaseCount + right.payloadCaseCount,
                untypedPayloadCaseCount: left.untypedPayloadCaseCount + right.untypedPayloadCaseCount
            )
        }
    }

    /// Every image with Swift metadata of the time.
    private static func machOFiles(of version: String) throws -> [(installPath: String, machOFile: MachOFile)] {
        let system = ArchivedSystem(version: version)
        var machOFiles: [(installPath: String, machOFile: MachOFile)] = []
        var knownPaths: Set<String> = []
        for sectionName in ["__swift2_proto", "__swift2_types"] {
            for machOFile in try system.machOFiles(withSection: sectionName) where knownPaths.insert(machOFile.installPath).inserted {
                machOFiles.append(machOFile)
            }
        }
        return machOFiles.sorted { $0.installPath < $1.installPath }
    }

    /// Also checks that a type has as many records as it says it has fields.
    private static func counts(of library: UpgradedLibrary, installPath: String) throws -> Counts {
        var counts = Counts()
        for type in library.types {
            let records = try type.typeContextDescriptorWrapper.typeContextDescriptor.fieldDescriptor(in: library.context).records(in: library.context)
            let isTyped = try records.map { try !$0.mangledTypeName(in: library.context).isEmpty }
            let hasEveryName = try records.allSatisfy { try !$0.fieldName(in: library.context).isEmpty }
            let typeName = try library.name(of: type)
            #expect(hasEveryName, "\(installPath): \(typeName)")
            switch type {
            case .enum(let enumType):
                // One of C or for Objective-C has no names.
                #expect(records.isEmpty || records.count == enumType.descriptor.numberOfCases, "\(installPath): \(typeName)")
                counts.caseCount += records.count
                let payloadCases = isTyped.prefix(enumType.descriptor.numberOfPayloadCases)
                counts.payloadCaseCount += payloadCases.count
                counts.untypedPayloadCaseCount += payloadCases.count { !$0 }
            case .struct(let structType):
                #expect(records.count == Int(structType.descriptor.numFields), "\(installPath): \(typeName)")
                counts.storedPropertyCount += records.count
                counts.untypedStoredPropertyCount += isTyped.count { !$0 }
            case .class(let classType):
                #expect(records.count == Int(classType.descriptor.numFields), "\(installPath): \(typeName)")
                counts.storedPropertyCount += records.count
                counts.untypedStoredPropertyCount += isTyped.count { !$0 }
            }
        }
        return counts
    }

    /// The expected numbers of stored properties are counted in the files by
    /// other means. How many have no type goes to the output.
    @Test("Every stored property of macOS 10.12 and 10.13 has its name", arguments: [
        ("10.12.6", 422),
        ("10.13.6", 1139),
    ])
    func everyImage(version: String, expectedStoredPropertyCount: Int) throws {
        var report: [String] = []
        var total = Counts()
        for (installPath, machOFile) in try Self.machOFiles(of: version) {
            let library = try UpgradedLibrary(machOFile)
            #expect(library.source.skippedRecords.isEmpty, "\(installPath)")
            let counts = try Self.counts(of: library, installPath: installPath)
            let lacksTypes = counts.untypedStoredPropertyCount + counts.untypedPayloadCaseCount > 0
            #expect(library.source.unrecordedFacts.contains(.fieldTypes) == lacksTypes, "\(installPath)")
            total = total + counts
            report.append("\(version)\(installPath): \(counts.description)")
        }
        #expect(total.storedPropertyCount == expectedStoredPropertyCount)
        // Only what is for reflection has the type of a payload, and the libraries
        // of 10.12.6 were compiled without it.
        if version == "10.12.6" {
            #expect(total.untypedPayloadCaseCount == total.payloadCaseCount)
        } else {
            #expect(total.untypedPayloadCaseCount < total.payloadCaseCount)
        }
        report.append("\(version): \(total.description)")
        Swift.print(report.joined(separator: "\n"))
    }

    /// The two were compiled from the same declaration, `var _range: Range<Int>!`.
    @Test("A property that is unwrapped implicitly has the type it has in macOS 10.14.3")
    func implicitlyUnwrappedProperty() throws {
        func rangeProperty(of version: String) throws -> String {
            let library = try UpgradedLibrary(ArchivedSystem(version: version).machOFile(installedAt: "/System/Library/PrivateFrameworks/Swift/libswiftFoundation.dylib"))
            let fields = try library.fields(of: library.type(named: "Foundation._NSSwiftData"))
            // Behind `let` or `var`, which only the later file records.
            return try #require(fields.first { $0.contains(" _range: ") }, "no _range in \(fields)").split(separator: " ").dropFirst().joined(separator: " ")
        }
        #expect(try rangeProperty(of: "10.13.6") == "_range: Swift.Optional<Swift.Range<Swift.Int>>")
        #expect(try rangeProperty(of: "10.14.3") == "_range: Swift.Optional<Swift.Range<Swift.Int>>")
    }

    @Test("The enum of an implicitly unwrapped type is still in the standard library with its cases and conformances", arguments: [
        ("10.12.6", ["let some", "let none"]),
        ("10.13.6", ["let some: A", "let none"]),
    ] as [(String, [String])])
    func implicitlyUnwrappedOptional(version: String, expectedCases: [String]) throws {
        let library = try UpgradedLibrary(ArchivedSystem(version: version).standardLibrary())
        #expect(try library.fields(of: library.type(named: "Swift.ImplicitlyUnwrappedOptional")) == expectedCases)
        let conformances = try library.conformanceDescriptions.filter { $0.hasPrefix("Swift.ImplicitlyUnwrappedOptional: ") }
        for protocolName in ["CustomStringConvertible", "CustomDebugStringConvertible", "_ObjectiveCBridgeable"] {
            #expect(conformances.contains("Swift.ImplicitlyUnwrappedOptional: Swift.\(protocolName)"), "\(version): \(conformances)")
        }
    }

    @Test("A class of Swift 3 has its stored properties with the types of their offsets' symbols")
    func fastEnumerationIterator() throws {
        let library = try UpgradedLibrary(ArchivedSystem(version: "10.12.6").machOFile(installedAt: "/System/Library/PrivateFrameworks/Swift/libswiftFoundation.dylib"))
        let iterator = try library.type(named: "Foundation.NSFastEnumerationIterator")
        let fields = try library.fields(of: iterator)
        try #require(fields.count == 5)
        #expect(fields[0] == "var enumerable: __C.NSFastEnumeration")
        #expect(fields[1].hasPrefix("var state: ") && fields[1].contains("__C.NSFastEnumerationState"), "\(fields[1])")
        #expect(fields[2] == "var n: Swift.Int")
        #expect(fields[3] == "var count: Swift.Int")
        #expect(fields[4].hasPrefix("var objects: ") && fields[4].contains("Swift.Unmanaged"), "\(fields[4])")
    }
}
