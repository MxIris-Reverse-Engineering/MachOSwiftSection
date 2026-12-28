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
@_spi(Support) @testable import SwiftPrinting
@_spi(Support) import SwiftInterface
@testable import SwiftSectionTestingSupport
import SwiftSymbols

/// The members an entry's blocks declare and the addresses of the code behind
/// them (evolution proposal `member-addresses-and-type-interface`), held to
/// the fixture's own symbol table.
@Suite(.serialized, ExclusiveImageAccess(InterfaceEntryFixture.moduleName))
struct SwiftInterfaceMemberTests {
    private static let moduleName = InterfaceEntryFixture.moduleName

    private struct Image {
        let machO: MachOFile
        let builder: SwiftInterfaceBuilder<MachOFile>
        let catalog: SwiftInterfaceEntryCatalog<MachOFile>

        /// The members of every block of the entry the image lists for the
        /// type or protocol named `name`.
        func members(ofDeclarationNamed name: String) throws -> [SwiftInterfaceMember] {
            let entry = try #require(catalog.entries.first { entry in
                switch entry.subject {
                case .type(let typeName): typeName.name == name
                case .protocol(let protocolName), .objcProtocol(let protocolName): protocolName.name == name
                default: false
                }
            }, "no entry for \(name)")
            return try catalog.definitions(of: entry).flatMap { try $0.members(in: machO) }
        }

        func everyMember() throws -> [SwiftInterfaceMember] {
            func family(of entry: SwiftInterfaceEntry) -> [SwiftInterfaceEntry] { [entry] + entry.children.flatMap(family(of:)) }
            return try catalog.entries.flatMap(family(of:)).flatMap(catalog.definitions(of:)).flatMap { try $0.members(in: machO) }
        }
    }

    private static func image(at machO: MachOFile, printsMemberAddresses: Bool = false) async throws -> Image {
        var printConfiguration = SwiftDeclarationPrintConfiguration()
        printConfiguration.printMemberAddress = printsMemberAddresses
        printConfiguration.expandsMacros = printsMemberAddresses
        let builder = try SwiftInterfaceBuilder(
            configuration: .init(indexConfiguration: .init(showCImportedTypes: true), printConfiguration: printConfiguration),
            eventHandlers: [],
            in: machO
        )
        try await builder.prepare()
        return Image(machO: machO, builder: builder, catalog: SwiftInterfaceEntryCatalog(indexer: builder.indexer))
    }

    private static func fixture(printsMemberAddresses: Bool = false) async throws -> Image {
        try await image(at: InterfaceEntryFixture.machOFile(), printsMemberAddresses: printsMemberAddresses)
    }

    // MARK: - What is listed

    @Test("overloads are members of their own, with keys of their own")
    func overloadsAreToldApart() async throws {
        let overloads = try await Self.fixture().members(ofDeclarationNamed: "\(Self.moduleName).Container").filter { $0.name == "overloaded" }
        #expect(overloads.count == 2)
        #expect(Set(overloads.map(\.identifier)).count == 2)
        #expect(overloads.allSatisfy { $0.kind == .function && !$0.isStatic && $0.identifier == $0.implementations.first?.symbolName })
    }

    @Test("a function's full name has its parameter labels, a property's is its name")
    func fullNames() async throws {
        let image = try await Self.fixture()
        let containerMembers = try image.members(ofDeclarationNamed: "\(Self.moduleName).Container")
        let containerNames = Set(containerMembers.map(\.fullName))
        #expect(containerNames.isSuperset(of: ["init(value:)", "overloaded(_:)", "make(_:)", "extensionMember()", "greet()", "shared", "tone"]), "\(containerNames)")
        #expect(containerMembers.first { $0.kind == .subscript }?.fullName == "subscript(_:)")

        let ownerMembers = try image.members(ofDeclarationNamed: "\(Self.moduleName).Owner")
        let allocator = try #require(ownerMembers.first { $0.kind == .allocator })
        #expect(allocator.name == "init" && allocator.fullName == "init(name:)")
        #expect(ownerMembers.last?.fullName == "deinit")
    }

    @Test("a getter and a setter are two implementations of one member")
    func accessorsBelongToOneMember() async throws {
        let members = try await Self.fixture().members(ofDeclarationNamed: "\(Self.moduleName).Container")
        let shared = try #require(members.first { $0.name == "shared" })
        #expect(shared.kind == .variable && shared.isStatic)
        #expect(Set(shared.implementations.map(\.role)).isSuperset(of: [.accessor(.getter), .accessor(.setter)]))
        #expect(members.filter { $0.name == "shared" }.count == 1)

        let subscriptMember = try #require(members.first { $0.kind == .subscript })
        #expect(subscriptMember.name == "subscript" && !subscriptMember.isStatic)
        #expect(Set(subscriptMember.implementations.map(\.role)).isSuperset(of: [.accessor(.getter), .accessor(.setter)]))
    }

    @Test("a type's entry has the members of its extensions and conformances, and not those of a type nested in it")
    func extensionsAndConformancesAreIncluded() async throws {
        let image = try await Self.fixture()
        let containerNames = try Set(image.members(ofDeclarationNamed: "\(Self.moduleName).Container").map(\.name))
        #expect(containerNames.isSuperset(of: ["make", "extensionMember", "greet", "tone"]), "\(containerNames)")
        let namespaceMembers = try image.members(ofDeclarationNamed: "\(Self.moduleName).Namespace")
        #expect(!namespaceMembers.contains { $0.name == "nestedMember" })
    }

    @Test("a protocol's entry has its default implementations beside its requirements")
    func defaultImplementationsAreIncluded() async throws {
        let members = try await Self.fixture().members(ofDeclarationNamed: "\(Self.moduleName).Greeting")
        #expect(Set(members.filter(\.isRequirement).map(\.name)) == ["greet", "tone"], "\(members)")
        #expect(Set(members.filter { !$0.isRequirement }.map(\.name)) == ["greet", "loudness"], "\(members)")
    }

    @Test("an @objc protocol's entry has the members of its extension")
    func objcProtocolHasItsExtensionMembers() async throws {
        let members = try await Self.fixture().members(ofDeclarationNamed: "\(Self.moduleName).ObjCGreeting")
        #expect(members.map(\.name) == ["objcGreetTwice"])
    }

    @Test("a class's deinit has two implementations, a noncopyable struct's one")
    func deinitializers() async throws {
        let image = try await Self.fixture()
        let classDeinitializer = try #require(image.members(ofDeclarationNamed: "\(Self.moduleName).Owner").last)
        #expect(classDeinitializer.kind == .deinitializer && classDeinitializer.identifier == "deinit")
        #expect(classDeinitializer.implementations.map(\.role) == [.body, .destructor])
        let structDeinitializer = try #require(image.members(ofDeclarationNamed: "\(Self.moduleName).Token").last)
        #expect(structDeinitializer.kind == .deinitializer)
        #expect(structDeinitializer.implementations.map(\.role) == [.body])
    }

    @Test("a class's stored property is a member through its accessors")
    func classMembers() async throws {
        let members = try await Self.fixture().members(ofDeclarationNamed: "\(Self.moduleName).Owner")
        let storedProperty = try #require(members.first { $0.name == "name" && $0.kind == .variable })
        #expect(storedProperty.identifier == "field:name")
        #expect(storedProperty.implementations.map(\.role).contains(.accessor(.getter)))
        // A stored `static` property has its storage besides, and is listed by
        // its first accessor.
        let staticProperty = try #require(members.first { $0.name == "ownerCount" })
        #expect(staticProperty.isStatic)
        #expect(Set(staticProperty.implementations.map(\.role)).isSuperset(of: [.storage, .accessor(.getter), .accessor(.setter)]))
        #expect(staticProperty.implementations.contains { $0.role != .storage && $0.symbolName == staticProperty.identifier })
        #expect(members.filter { $0.kind == .allocator }.count == 1)
    }

    @Test("what a folded macro attribute stands for is listed")
    func macroMembersAreIncluded() async throws {
        let image = try await Self.image(at: ObservableMacroFixture.machOFile(.release))
        let observableDefinitions = image.builder.indexer.allTypeDefinitions.values.filter { $0.attachedMacros.contains(.observable) }
        #expect(!observableDefinitions.isEmpty)
        let names = try Set(observableDefinitions.flatMap { try SwiftInterfaceDefinition.type($0).members(in: image.machO) }.map(\.name))
        #expect(names.contains("access") && names.contains("withMutation"), "\(names)")
    }

    @Test("keys are unique within a block")
    func identifiersAreUniqueWithinABlock() async throws {
        let image = try await Self.fixture()
        for entry in image.catalog.entries {
            for definition in image.catalog.definitions(of: entry) {
                let identifiers = try definition.members(in: image.machO).map(\.identifier)
                #expect(Set(identifiers).count == identifiers.count, "\(definition)")
            }
        }
    }

    // MARK: - Addresses

    @Test("every address is the one the symbol table gives the symbol")
    func addressesMatchTheSymbolTable() async throws {
        let image = try await Self.fixture()
        var addressesByName: [String: Set<UInt64>] = [:]
        // A file's symbol has its value for an offset. An undefined symbol's is
        // zero, and so is a debugging entry's for a global.
        for symbol in image.machO.symbols where symbol.offset != 0 {
            addressesByName[symbol.name, default: []].insert(UInt64(symbol.offset))
        }
        let implementations = try image.everyMember().flatMap(\.implementations)
        #expect(implementations.count > 40)
        for implementation in implementations {
            #expect(addressesByName[implementation.symbolName]?.contains(implementation.address) == true, "\(implementation.symbolName) at \(String(implementation.address, radix: 16))")
        }
    }

    /// In a dyld shared cache an address counts from nothing but zero: the
    /// shared region's start is part of it, as the export trie of the image
    /// says.
    @Test("an address in a dyld shared cache includes the shared region's start")
    func addressesInADyldCache() async throws {
        let cache = try #require(FullDyldCache.cachedHost)
        let machO = try #require(try cache.mainCache.machOFile(by: .name("GroupActivities")))
        let image = try await Self.image(at: machO)
        let textAddress = UInt64(try #require(machO.loadCommands.text64).vmaddr)
        var exportedAddresses: [String: UInt64] = [:]
        for exportedSymbol in machO.exportedSymbols {
            guard let offset = exportedSymbol.offset else { continue }
            exportedAddresses[exportedSymbol.name] = textAddress + UInt64(offset)
        }
        let exportedImplementations = try image.everyMember().flatMap(\.implementations).filter { exportedAddresses[$0.symbolName] != nil }
        #expect(exportedImplementations.count > 200)
        #expect(exportedImplementations.allSatisfy { $0.address >= cache.mainCacheHeader.sharedRegionStart })
        let mismatches = exportedImplementations.filter { exportedAddresses[$0.symbolName] != $0.address }
        #expect(mismatches.isEmpty, "\(mismatches.prefix(5))")

        // The linker folds functions that came out alike into one, and every
        // member it did that to is listed, with the one address.
        let symbolNamesByAddress = try Dictionary(grouping: image.everyMember().flatMap(\.implementations), by: \.address).mapValues { Set($0.map(\.symbolName)) }
        #expect(symbolNamesByAddress.values.contains { $0.count > 1 })
    }

    @Test("every address the interface prints is a member's")
    func printedAddressesAreListed() async throws {
        let image = try await Self.fixture(printsMemberAddresses: true)
        let interface = try await image.builder.printRoot().string
        let globalAddresses = Set((image.builder.indexer.globalVariableDefinitions.flatMap(\.accessors).map(\.symbol.offset) + image.builder.indexer.globalFunctionDefinitions.map(\.symbol.offset)).map { image.machO.address(forOffset: $0) })
        let memberAddresses = try Set(image.everyMember().flatMap(\.implementations).map(\.address))
        let printedAddresses = interface.split(separator: "\n").compactMap { line -> UInt64? in
            guard let comment = line.range(of: #"// Address( \([a-z]+\))?: 0x[0-9A-F]+"#, options: .regularExpression) else { return nil }
            return line[comment].split(separator: "x").last.flatMap { UInt64($0, radix: 16) }
        }
        #expect(printedAddresses.count > 40)
        let missing = Set(printedAddresses).subtracting(memberAddresses).subtracting(globalAddresses)
        #expect(missing.isEmpty, "\(missing.map { String($0, radix: 16) })")
    }

    // MARK: - Regions

    /// The printer `marksMembers` configures, folding macros or not.
    private static func markingPrinter(for machO: MachOFile, expandsMacros: Bool = false) -> SwiftDeclarationPrinter<MachOFile> {
        var configuration = SwiftDeclarationPrintConfiguration()
        configuration.marksMembers = true
        configuration.expandsMacros = expandsMacros
        return SwiftDeclarationPrinter(configuration: configuration, in: machO)
    }

    @Test("what a macro generated has a region only when expanded, and a tracked property its computed property's key either way")
    func macroMemberRegions() async throws {
        let image = try await Self.image(at: ObservableMacroFixture.machOFile(.debug))
        let typeDefinition = try #require(image.builder.indexer.allTypeDefinitions.first { $0.key.name == "\(ObservableMacroFixture.moduleName).OpenModel" }?.value)
        let definition = SwiftInterfaceDefinition.type(typeDefinition)
        let members = try definition.members(in: image.machO)
        func markedIdentifiers(expandsMacros: Bool) async throws -> Set<String> {
            let print = try await Self.markingPrinter(for: image.machO, expandsMacros: expandsMacros).printDefinition(definition).frozen()
            let (_, annotations) = print.separatingAnnotationRegions()
            return Set(annotations.regions.compactMap(\.kind.memberIdentifier))
        }
        let foldedIdentifiers = try await markedIdentifiers(expandsMacros: false)
        let expandedIdentifiers = try await markedIdentifiers(expandsMacros: true)

        let generatedNames: Set = ["access", "withMutation", "shouldNotifyObservers"]
        let generatedIdentifiers = Set(members.filter { generatedNames.contains($0.name) }.map(\.identifier))
        #expect(generatedIdentifiers.count >= 2, "\(members.map(\.name))")
        #expect(foldedIdentifiers.isDisjoint(with: generatedIdentifiers))
        #expect(expandedIdentifiers.isSuperset(of: generatedIdentifiers))

        let trackedProperty = try #require(members.first { $0.name == "title" && $0.implementations.contains { $0.role == .accessor(.getter) } })
        #expect(foldedIdentifiers.contains(trackedProperty.identifier))
        #expect(expandedIdentifiers.contains(trackedProperty.identifier))
        #expect(foldedIdentifiers.isDisjoint(with: ["field:title", "field:_title"]))
    }

    /// Hosts store these strings, and MachOObjCSection pins its own prefix.
    @Test("a member's kind is its key behind a prefix, which no other kind has")
    func regionKind() {
        let kind = AnnotationRegion.Kind.member("$s4Demo3BoxV")
        #expect(kind.rawValue == "member.$s4Demo3BoxV")
        #expect(kind.memberIdentifier == "$s4Demo3BoxV")
        #expect(AnnotationRegion.Kind.attachedMacro(.observable).memberIdentifier == nil)
    }

    @Test("a key a region cannot carry leaves its member unmarked")
    func controlCharactersInAKey() async throws {
        let printer = try Self.markingPrinter(for: InterfaceEntryFixture.machOFile())
        func regionCount(ofMemberKeyed identifier: String) -> Int {
            let marked = printer.memberRegion(identifier, content: SemanticString { Standard("var x: Int") }).frozen()
            return marked.separatingAnnotationRegions().1.regions.count
        }
        #expect(regionCount(ofMemberKeyed: "field:x") == 1)
        #expect(regionCount(ofMemberKeyed: "field:\u{1}x") == 0)
    }
}
