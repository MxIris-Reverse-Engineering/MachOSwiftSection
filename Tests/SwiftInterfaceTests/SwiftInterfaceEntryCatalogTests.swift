import Foundation
import Testing
import MachOKit
import MachOFoundation
import MachOSwiftSection
import OrderedCollections
import Semantic
import SwiftDeclaration
import SwiftDeclarationRendering
@_spi(Support) import SwiftIndexing
@_spi(Support) import SwiftPrinting
@_spi(Support) import SwiftInterface
@testable import SwiftSectionTestingSupport

/// Which entries an image's Swift side is listed as, and which definitions
/// each one prints (evolution proposal `member-addresses-and-type-interface`).
@Suite(.serialized, ExclusiveImageAccess(InterfaceEntryFixture.moduleName))
struct SwiftInterfaceEntryCatalogTests {
    private static let moduleName = InterfaceEntryFixture.moduleName

    private struct Image {
        let builder: SwiftInterfaceBuilder<MachOFile>
        let catalog: SwiftInterfaceEntryCatalog<MachOFile>
    }

    private static func image(printConfiguration: SwiftDeclarationPrintConfiguration = .init()) async throws -> Image {
        let builder = try SwiftInterfaceBuilder(
            configuration: .init(indexConfiguration: .init(showCImportedTypes: true), printConfiguration: printConfiguration),
            eventHandlers: [],
            in: InterfaceEntryFixture.machOFile()
        )
        try await builder.prepare()
        return Image(builder: builder, catalog: SwiftInterfaceEntryCatalog(indexer: builder.indexer))
    }

    // MARK: - Where a definition goes

    @Test("the extensions and conformances of a type the image declares are in its entry")
    func ownTypeHoldsItsExtensions() async throws {
        let catalog = try await Self.image().catalog
        let entry = try #require(catalog.entries.first { $0.description == "type \(Self.moduleName).Container" })
        #expect(catalog.definitions(of: entry).map(\.description) == [
            "type \(Self.moduleName).Container",
            "extension \(Self.moduleName).Container",
            "extension \(Self.moduleName).Container: \(Self.moduleName).Greeting",
        ])
        #expect(!catalog.entries.contains { $0.description == "typeExtension \(Self.moduleName).Container" })
        #expect(!catalog.entries.contains { $0.description == "conformance \(Self.moduleName).Container" })
    }

    @Test("what the image adds to another image's type is an entry of its own")
    func otherImagesTypeGetsItsOwnEntries() async throws {
        let catalog = try await Self.image().catalog
        let extensionEntry = try #require(catalog.entries.first { $0.description == "typeExtension Swift.String" })
        #expect(catalog.definitions(of: extensionEntry).map(\.description) == ["extension Swift.String"])
        let conformanceEntry = try #require(catalog.entries.first { $0.description == "conformance Foundation.Date" })
        #expect(catalog.definitions(of: conformanceEntry).map(\.description) == ["extension Foundation.Date: \(Self.moduleName).Greeting"])
    }

    @Test("an imported type keeps the importer's conformances, and the image's own are entries beside it")
    func importedTypeIsSplit() async throws {
        let catalog = try await Self.image().catalog
        let entries = catalog.entries.filter { $0.description.hasSuffix("__C.NSComparisonResult") || $0.description.hasSuffix("__C.ComparisonResult") }
        #expect(Set(entries.map(\.subjectKind)) == ["type", "typeExtension", "conformance"], "\(entries.map(\.description))")

        let typeEntry = try #require(entries.first { $0.subjectKind == "type" })
        let importedConformances = catalog.definitions(of: typeEntry).dropFirst()
        #expect(!importedConformances.isEmpty)
        #expect(importedConformances.allSatisfy { !$0.description.contains(Self.moduleName) }, "\(importedConformances.map(\.description))")
        #expect(typeEntry.children.isEmpty)

        let extensionEntry = try #require(entries.first { $0.subjectKind == "typeExtension" })
        #expect(extensionEntry.children.map(\.lastName) == ["DeclaredInImportedType"])

        let conformanceEntry = try #require(entries.first { $0.subjectKind == "conformance" })
        #expect(catalog.definitions(of: conformanceEntry).count == 1)
        #expect(catalog.definitions(of: conformanceEntry).allSatisfy { $0.description.hasSuffix(": \(Self.moduleName).Greeting") })
    }

    @Test("an @objc protocol holds its extensions, which are no entry of their own")
    func objcProtocolHoldsItsExtensions() async throws {
        let catalog = try await Self.image().catalog
        let entry = try #require(catalog.entries.first { $0.description == "objcProtocol \(Self.moduleName).ObjCGreeting" })
        #expect(catalog.definitions(of: entry).map(\.description) == ["objcProtocol \(Self.moduleName).ObjCGreeting"])
        #expect(!catalog.entries.contains { $0.description == "protocolExtension \(Self.moduleName).ObjCGreeting" })
    }

    @Test("an extension of a C type imported under a typedef is an entry")
    func typeAliasExtensionIsAnEntry() async throws {
        let catalog = try await Self.image().catalog
        let entry = try #require(catalog.entries.first { $0.subjectKind == "typeAliasExtension" }, "\(catalog.entries.map(\.description))")
        #expect(entry.lastName == "NSNotificationName")
        #expect(catalog.definitions(of: entry).map(\.description) == ["extension __C.NSNotificationName"])
    }

    @Test("a class of another image that only adopts Objective-C protocols has an entry")
    func categoryConformanceAloneIsAnEntry() async throws {
        let catalog = try await Self.image().catalog
        let entry = try #require(catalog.entries.first { $0.subjectKind == "conformance" && $0.lastName == "NSByteCountFormatter" }, "\(catalog.entries.map(\.description))")
        #expect(catalog.definitions(of: entry).map(\.description) == ["categoryConformance __C.NSByteCountFormatter: \(Self.moduleName).ObjCGreeting"])
    }

    @Test("a class with both kinds of conformance has one entry holding both")
    func bothKindsOfConformanceShareAnEntry() async throws {
        let catalog = try await Self.image().catalog
        // The members are in extensions of their own, whose entry is another.
        let entries = catalog.entries.filter { $0.subjectKind == "conformance" && $0.lastName == "NSDateComponentsFormatter" }
        #expect(entries.count == 1)
        #expect(try catalog.definitions(of: #require(entries.first)).map(\.description) == [
            "extension __C.NSDateComponentsFormatter: \(Self.moduleName).Greeting",
            "categoryConformance __C.NSDateComponentsFormatter: \(Self.moduleName).ObjCGreeting",
        ])
    }

    @Test("a category conformance to a private protocol is marked not exported, and one to a public protocol is not")
    func categoryConformanceCarriesTheExportVerdict() async throws {
        let catalog = try await Self.image().catalog
        func isNotExported(className: String) throws -> Bool {
            let entry = try #require(catalog.entries.first { $0.subjectKind == "conformance" && $0.lastName == className })
            for case .objcCategoryConformance(_, let isNotExported) in catalog.definitions(of: entry) { return isNotExported }
            throw FixtureShapeError.noCategoryConformance(className: className)
        }
        #expect(try isNotExported(className: "NSPersonNameComponentsFormatter"))
        #expect(try !isNotExported(className: "NSByteCountFormatter"))
    }

    // MARK: - Nesting

    @Test("nested types and protocols are children, the ones declared in an extension included")
    func nestedDefinitionsAreChildren() async throws {
        let catalog = try await Self.image().catalog
        func childNames(ofEntryDescribedAs description: String) throws -> [String] {
            try #require(catalog.entries.first { $0.description == description }).children.map { "\($0.subjectKind) \($0.lastName)" }
        }
        #expect(try childNames(ofEntryDescribedAs: "type \(Self.moduleName).Namespace") == ["type NestedValue", "protocol NestedGreeting"])
        #expect(try childNames(ofEntryDescribedAs: "type \(Self.moduleName).Container") == ["type DeclaredInExtension"])
        #expect(try childNames(ofEntryDescribedAs: "typeExtension Swift.String") == ["type ValueInExtension", "protocol GreetingInExtension"])
        // Their parent is the extension, and the type is this image's all the same.
        #expect(try childNames(ofEntryDescribedAs: "type \(Self.moduleName)Origin.Moved") == ["type MovedValue", "protocol MovedGreeting"])
        #expect(!catalog.entries.contains { $0.lastName == "NestedValue" || $0.lastName == "ValueInExtension" })
    }

    // MARK: - Default implementations

    @Test("a top-level protocol's default implementations are left to the printer, a nested one's follow it")
    func defaultImplementationsAppearOnce() async throws {
        let catalog = try await Self.image().catalog
        let topLevel = try #require(catalog.entries.first { $0.description == "protocol \(Self.moduleName).Greeting" })
        #expect(catalog.definitions(of: topLevel).map(\.description) == ["protocol \(Self.moduleName).Greeting"])
        let namespace = try #require(catalog.entries.first { $0.description == "type \(Self.moduleName).Namespace" })
        let nested = try #require(namespace.children.first { $0.lastName == "NestedGreeting" })
        #expect(catalog.definitions(of: nested).map(\.description) == [
            "protocol \(Self.moduleName).Namespace.NestedGreeting",
            "extension \(Self.moduleName).Namespace.NestedGreeting",
        ])

        let printedImplementations = catalog.allEntries.flatMap(catalog.definitions(of:)).flatMap(\.printedExtensions)
        #expect(Set(printedImplementations.map(ObjectIdentifier.init)).count == printedImplementations.count)
    }

    @Test("the default implementation only a protocol's own indexing finds is there before anything prints", arguments: ["protocol \(moduleName).Describing", "protocol Swift.String.GreetingInExtension"])
    func lateDefaultImplementations(entryDescription: String) async throws {
        let catalog = try await Self.image().catalog
        let entry = try #require(catalog.allEntries.first { $0.description == entryDescription }, "\(catalog.allEntries.map(\.description))")
        #expect(catalog.definitions(of: entry).flatMap(\.printedExtensions).count == 1)
    }

    // MARK: - Lookup

    @Test("the entries about a type are its own, then what the image adds to it, constrained extensions included")
    func entriesAboutAType() async throws {
        let image = try await Self.image()
        let catalog = image.catalog
        let container = try #require(image.builder.indexer.allTypeDefinitions.keys.first { $0.name == "\(Self.moduleName).Container" })
        let containerEntries = catalog.entries(for: container)
        #expect(containerEntries.map(\.subjectKind) == ["type"])
        // `extension Container where Element == Int`; the members of an
        // unconstrained one are the type's own.
        #expect(containerEntries.flatMap(catalog.definitions(of:)).filter { $0.description == "extension \(Self.moduleName).Container" }.count == 1)

        let importedType = try #require(image.builder.indexer.allTypeDefinitions.keys.first { $0.name == "__C.ComparisonResult" || $0.name == "__C.NSComparisonResult" })
        #expect(catalog.entries(for: importedType).map(\.subjectKind) == ["type", "typeExtension", "conformance"])

        let nestedValue = try #require(image.builder.indexer.allTypeDefinitions.keys.first { $0.name == "\(Self.moduleName).Namespace.NestedValue" })
        #expect(catalog.entries(for: nestedValue).map(\.lastName) == ["NestedValue"])
    }

    @Test("the entries about a protocol are its own")
    func entriesAboutAProtocol() async throws {
        let image = try await Self.image()
        let catalog = image.catalog
        let greeting = try #require(image.builder.indexer.allProtocolDefinitions.keys.first { $0.name == "\(Self.moduleName).Greeting" })
        #expect(catalog.entries(for: greeting).map(\.description) == ["protocol \(Self.moduleName).Greeting"])
        let objcGreeting = try #require(image.builder.indexer.objcProtocolDefinitions.keys.first { $0.name == "\(Self.moduleName).ObjCGreeting" })
        #expect(catalog.entries(for: objcGreeting).map(\.description) == ["objcProtocol \(Self.moduleName).ObjCGreeting"])
    }

    @Test("an entry of another image has no definitions", ExclusiveImageAccess(SwiftDeclaredObjCProtocolsFixture.moduleName))
    func entryOfAnotherImageIsEmpty() async throws {
        let catalog = try await Self.image().catalog
        let otherIndexer = try SwiftDeclarationIndexer(configuration: .init(showCImportedTypes: true), in: SwiftDeclaredObjCProtocolsFixture.machOFile(.full))
        try await otherIndexer.prepare()
        let otherEntries = SwiftInterfaceEntryCatalog(indexer: otherIndexer).entries.filter { ["type", "protocol", "objcProtocol"].contains($0.subjectKind) && $0.description.contains(SwiftDeclaredObjCProtocolsFixture.moduleName) }
        #expect(!otherEntries.isEmpty)
        #expect(otherEntries.allSatisfy { catalog.definitions(of: $0).isEmpty })
    }

    // MARK: - Printing

    @Test("a block the exported-only filter leaves out takes no blank line")
    func emptyBlockTakesNoBlankLine() async throws {
        var printConfiguration = SwiftDeclarationPrintConfiguration()
        printConfiguration.printExportedDeclarationsOnly = true
        let image = try await Self.image(printConfiguration: printConfiguration)
        let conformances = image.catalog.entries.filter { $0.subjectKind == "conformance" }
        let exported = try #require(conformances.first { $0.lastName == "NSByteCountFormatter" })
        let notExported = try #require(conformances.first { $0.lastName == "NSPersonNameComponentsFormatter" })
        let printer = image.builder.printer

        #expect(try await printer.printDefinitions(image.catalog.definitions(of: notExported)).string.isEmpty)
        let exportedPrint = try await printer.printDefinitions(image.catalog.definitions(of: exported)).string
        #expect(!exportedPrint.isEmpty)
        let around = image.catalog.definitions(of: exported) + image.catalog.definitions(of: notExported) + image.catalog.definitions(of: exported)
        #expect(try await printer.printDefinitions(around).string == exportedPrint + "\n\n" + exportedPrint)
    }

    @Test("a marked print keeps what the exported-only filter leaves out, visible only while it is off")
    func markedPrintKeepsTheConditionOfACategoryConformance() async throws {
        var printConfiguration = SwiftDeclarationPrintConfiguration()
        printConfiguration.marksOptionalContent = true
        let image = try await Self.image(printConfiguration: printConfiguration)
        let entry = try #require(image.catalog.entries.first { $0.subjectKind == "conformance" && $0.lastName == "NSPersonNameComponentsFormatter" })

        let print = try await image.builder.printer.printDefinitions(image.catalog.definitions(of: entry)).frozen()

        #expect(print.string.contains("PrivateObjCGreeting"))
        let (_, regions) = print.separatingVisibilityRegions()
        #expect(regions.regions.contains { region in
            regions.conditions[Int(region.conditionIndex)] == .disabled(SwiftVisibilityOption.printExportedDeclarationsOnly.rawValue) && Int(region.utf8Length) == print.string.utf8.count
        }, "\(regions)")
    }
}

private enum FixtureShapeError: Swift.Error {
    case noCategoryConformance(className: String)
}

// MARK: - Descriptions

extension SwiftInterfaceEntryCatalog {
    /// Every entry, nested ones after the entry they are nested in.
    fileprivate var allEntries: [SwiftInterfaceEntry] {
        func family(of entry: SwiftInterfaceEntry) -> [SwiftInterfaceEntry] { [entry] + entry.children.flatMap(family(of:)) }
        return entries.flatMap(family(of:))
    }
}

extension SwiftInterfaceEntry {
    fileprivate var subjectKind: String { String(description.prefix { $0 != " " }) }

    fileprivate var lastName: String { description.split(separator: ".").last.map(String.init) ?? description }

    fileprivate var description: String {
        switch subject {
        case .type(let name): "type \(name.name)"
        case .protocol(let name): "protocol \(name.name)"
        case .objcProtocol(let name): "objcProtocol \(name.name)"
        case .typeExtension(let name): "typeExtension \(name.name)"
        case .protocolExtension(let name): "protocolExtension \(name.name)"
        case .typeAliasExtension(let name): "typeAliasExtension \(name.name)"
        case .conformance(let name): "conformance \(name.name)"
        }
    }
}

extension SwiftInterfaceDefinition {
    fileprivate var description: String {
        switch self {
        case .type(let definition): "type \(definition.typeName.name)"
        case .protocol(let definition): "protocol \(definition.protocolName.name)"
        case .extension(let definition): "extension \(definition.extensionName.name)" + (definition.conformingProtocolName.map { ": \($0.name)" } ?? "")
        case .objcProtocol(let definition): "objcProtocol \(definition.protocolName.name)"
        case .objcCategoryConformance(let conformance, _): "categoryConformance \(conformance.extendedTypeName.name): \(conformance.protocolNames.map(\.name).joined(separator: ", "))"
        }
    }

    /// The extensions printing the block prints at the top level.
    fileprivate var printedExtensions: [ExtensionDefinition] {
        switch self {
        case .extension(let definition): [definition]
        case .protocol(let definition): definition.printsDefaultImplementationExtensionsAfterDeclaration ? definition.defaultImplementationExtensions : []
        case .objcProtocol(let definition): definition.defaultImplementationExtensions
        case .type, .objcCategoryConformance: []
        }
    }
}
