import Demangling
@testable import LegacySwiftMetadata
import MachOBase
import MachOKit
import MachOSwiftSection
@_spi(Internals) import SwiftInspection
import Testing

@Suite(.enabled(if: ArchivedSystem.isArchiveAvailable, "needs the archived macOS 10.12 to 10.15 files"))
struct ArchivedSwift3TypeTests {
    /// Every image with Swift metadata of the time: some have conformances and
    /// no list of types, and one has a list and no conformances.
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

    /// How many type descriptors the file has, and how many of them something
    /// other than a symbol leads to.
    private static func descriptorCounts(of machOFile: MachOFile) throws -> (all: Int, withoutSymbols: Int) {
        let image = try LegacyImage(machOFile)
        let skippedRecords = SkippedRecordList(imagePath: machOFile.imagePath)
        let finder = try Swift3TypeFinder(
            image: image,
            conformanceRecords: Swift3ConformanceRecord.records(of: image, skippedRecords: skippedRecords),
            symbolTable: SymbolTableRewriter(image: image, skippedRecords: skippedRecords),
            skippedRecords: skippedRecords
        )
        return (finder.descriptors.count, finder.descriptors.count { $0.section != Swift3TypeFinder.symbolTable })
    }

    /// The Core Foundation classes something in the image conforms for. The file
    /// has no descriptor of these, and a rewritten one does.
    private static func coreFoundationClassCount(of library: UpgradedLibrary) throws -> Int {
        try library.types.count { type in
            guard case .class(let classType) = type else { return false }
            return try classType.descriptor.isCImportedContextDescriptor(in: library.context)
        }
    }

    /// The expected numbers are counted in the files by other means: the types
    /// of all images, and those among them that no symbol is needed for.
    @Test("Every type of macOS 10.12 and 10.13 can be read once rewritten", arguments: [
        // `CFError`, and in 10.13.6 `CGColor` too.
        ("10.12.6", 329, 324, 1),
        ("10.13.6", 725, 703, 2),
    ])
    func everyImage(version: String, expectedTypeCount: Int, expectedCountWithoutSymbols: Int, expectedCoreFoundationClassCount: Int) throws {
        let machOFiles = try Self.machOFiles(of: version)
        #expect(machOFiles.count == 22)
        var report: [String] = []
        var typeCount = 0
        var countWithoutSymbols = 0
        var coreFoundationClassCount = 0
        for (installPath, machOFile) in machOFiles {
            let descriptorCounts = try Self.descriptorCounts(of: machOFile)
            countWithoutSymbols += descriptorCounts.withoutSymbols
            let library = try UpgradedLibrary(machOFile)
            var typeNames: Set<String> = []
            for type in library.types {
                do {
                    // Readers keep the types of an image by name.
                    let typeName = try library.name(of: type)
                    let isNewName = typeNames.insert(typeName).inserted
                    #expect(isNewName, "\(installPath) has two types called \(typeName)")
                    _ = try library.fields(of: type)
                    _ = try type.contextDescriptorWrapper.genericContext(in: library.context).map { _ in try library.genericContext(of: type) }
                    if case .class(let classType) = type {
                        _ = try library.superclassName(of: classType)
                    }
                } catch {
                    Issue.record("\(installPath): the type at \(type.contextDescriptorWrapper.contextDescriptor.offset) cannot be read: \(error)")
                }
            }
            let addedClassCount = try Self.coreFoundationClassCount(of: library)
            coreFoundationClassCount += addedClassCount
            typeCount += library.types.count - addedClassCount
            #expect(library.types.count == descriptorCounts.all + addedClassCount, "\(installPath)")
            #expect(library.source.skippedRecords.isEmpty, "\(installPath)")
            // Swift 4.0 has the superclasses in its field descriptors.
            if version == "10.13.6" {
                #expect(!library.source.unrecordedFacts.contains(.superclasses), "\(installPath)")
            }
            report.append("\(version)\(installPath): \(library.types.count) types, \(descriptorCounts.withoutSymbols) without a symbol, \(library.source.skippedRecords.count) skipped")
            report += library.source.skippedRecords.map { "    \($0)" }
        }
        #expect(typeCount == expectedTypeCount)
        #expect(coreFoundationClassCount == expectedCoreFoundationClassCount)
        #expect(countWithoutSymbols == expectedCountWithoutSymbols)
        Swift.print(report.joined(separator: "\n"))
    }

    @Test("The standard library has all its types", arguments: [("10.12.6", 252), ("10.13.6", 367)])
    func standardLibrary(version: String, expectedTypeCount: Int) throws {
        let library = try UpgradedLibrary(ArchivedSystem(version: version).standardLibrary())
        #expect(library.types.count == expectedTypeCount)
        #expect(library.source.skippedRecords.isEmpty)
        let typeNames = try Set(library.typeNames)
        for typeName in ["Swift.Array", "Swift.Dictionary", "Swift.Optional", "Swift.String", "Swift.ImplicitlyUnwrappedOptional", "Swift.Mirror.DisplayStyle"] {
            #expect(typeNames.contains(typeName), "\(version) has no \(typeName)")
        }
        #expect(library.source.unrecordedFacts.contains(.genericRequirements))
    }

    @Test("A nested type counts the parameters around it, and a class has its superclass", arguments: ["10.13.6"])
    func nestedTypesAndSuperclasses(version: String) throws {
        let library = try UpgradedLibrary(ArchivedSystem(version: version).standardLibrary())
        let keys = try library.genericContext(of: library.type(named: "Swift.Dictionary.Keys"))
        #expect(keys.parameters.count == 2)
        // Two types, and the witness table of `Key: Hashable`.
        #expect(keys.header.numKeyArguments == 3)

        for (className, superclassName) in [
            ("Swift.KeyPath", "Swift.PartialKeyPath<A>"),
            ("Swift.PartialKeyPath", "Swift.AnyKeyPath"),
            ("Swift.AnyKeyPath", nil),
            ("Swift._SwiftDeferredNSArray", "Swift._SwiftNativeNSArrayWithContiguousStorage"),
        ] as [(String, String?)] {
            #expect(try library.superclassName(of: library.class(named: className)) == superclassName, "\(className)")
        }
    }

    @Test("The superclasses Swift 3 has in class objects alone")
    func superclassesOfSwift3() throws {
        let library = try UpgradedLibrary(ArchivedSystem(version: "10.12.6").standardLibrary())
        #expect(try library.superclassName(of: library.class(named: "Swift._SwiftDeferredNSArray")) == "Swift._SwiftNativeNSArrayWithContiguousStorage")
        #expect(try library.superclassName(of: library.class(named: "Swift._stdlib_AtomicInt")) == nil)
        // The runtime fills in those of the generic classes.
        #expect(library.source.unrecordedFacts.contains(.superclasses))
    }

    @Test("Private types and types in extensions are named as in later systems")
    func privateTypes() throws {
        let library = try UpgradedLibrary(ArchivedSystem(version: "10.13.6").machOFile(installedAt: "/System/Library/PrivateFrameworks/Swift/libswiftFoundation.dylib"))
        let typeNames = try Set(library.typeNames)
        #expect(typeNames.contains("Foundation.Calendar.(CodingKeys in _F3BDB2D973DC43C399EBDEAB6295AE62)"))
        #expect(typeNames.contains("(extension in Foundation):__C.NSDecimal.(CodingKeys in _B62FBB8F0D51DBC6FB097A10BD39C53E)"))
        #expect(typeNames.contains("(extension in Foundation):__C.NSDictionary.Iterator"))
        #expect(typeNames.contains("(extension in Foundation):Swift.String.Encoding"))
    }

    /// Printed for a person to look through: the frameworks are three quarters
    /// of a year apart.
    @Test("CoreKnowledge has types in common with the one of macOS 10.14.3")
    func coreKnowledge() throws {
        let installPath = "/System/Library/PrivateFrameworks/CoreKnowledge.framework/Versions/A/CoreKnowledge"
        func typeNames(of version: String) throws -> Set<String> {
            let library = try UpgradedLibrary(ArchivedSystem(version: version).machOFile(installedAt: installPath))
            return try Set(library.types.map { try library.name(of: $0, options: .interfaceBuilderOnly) })
        }
        let oldNames = try typeNames(of: "10.13.6")
        let newNames = try typeNames(of: "10.14.3")
        let commonNames = oldNames.intersection(newNames)
        Swift.print("CoreKnowledge, in 10.13.6 and 10.14.3:\n    \(commonNames.sorted().joined(separator: "\n    "))")
        Swift.print("in 10.13.6 only:\n    \(oldNames.subtracting(newNames).sorted().joined(separator: "\n    "))")
        Swift.print("in 10.14.3 only:\n    \(newNames.subtracting(oldNames).sorted().joined(separator: "\n    "))")
        #expect(!commonNames.isEmpty)
    }
}
