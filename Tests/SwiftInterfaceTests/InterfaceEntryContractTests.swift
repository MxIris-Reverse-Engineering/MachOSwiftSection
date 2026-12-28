import Demangling
import Foundation
import MachOFoundation
import MachOKit
import MachOSwiftSection
import OrderedCollections
import Semantic
import SwiftDeclaration
import SwiftDeclarationRendering
@_spi(Support) import SwiftIndexing
@_spi(Support) import SwiftInterface
@_spi(Support) import SwiftPrinting
import SwiftSectionFixtureSupport
@testable import SwiftSectionTestingSupport
import Testing

/// What holds between an image's interface, its entries and their members,
/// whatever the image (evolution proposal
/// `member-addresses-and-type-interface`):
///
/// - the entries' blocks are the whole interface's below its globals, each
///   once;
/// - every address a block prints is one of its members';
/// - with `SwiftDeclarationPrintConfiguration.marksMembers`, each printed
///   member lies in one region named after its key, the addresses in it are
///   that member's, and a member in no region is one the block does not print;
/// - separating the marks gives back the print without them.
///
/// Checked over compiled fixtures and the frameworks of the running system.
/// AppKit, Foundation, SwiftUICore, SwiftUI and libswiftCore take minutes, so
/// they run only with `SWIFT_SECTION_LARGE_SYSTEM_IMAGES` set.
@Suite(.serialized, ExclusiveImageAccess(InterfaceEntryFixture.moduleName), ExclusiveImageAccess(ObjCImplementationFixture.moduleName))
final class InterfaceEntryContractTests: MachOSwiftSectionFixtureTests, @unchecked Sendable {
    nonisolated static let runsOverLargeSystemImages = ProcessInfo.processInfo.environment["SWIFT_SECTION_LARGE_SYSTEM_IMAGES"] != nil

    enum CompiledFixture: String, CaseIterable, Sendable {
        case interfaceEntry, observableMacro, objcImplementation

        func machOFile() async throws -> MachOFile {
            switch self {
            case .interfaceEntry: try InterfaceEntryFixture.machOFile()
            case .observableMacro: try await ObservableMacroFixture.machOFile(.release)
            case .objcImplementation: try ObjCImplementationFixture.machOFile(.full)
            }
        }
    }

    @Test func swiftFixtureFile() async throws {
        try await Self.expectContract(in: machOFile, minimumMemberCount: 1000)
    }

    @Test func swiftFixtureImage() async throws {
        try await Self.expectContract(in: machOImage, minimumMemberCount: 1000)
    }

    @Test(arguments: CompiledFixture.allCases)
    func compiledFixture(_ fixture: CompiledFixture) async throws {
        try await Self.expectContract(in: fixture.machOFile(), minimumMemberCount: 10)
    }

    @Test(.enabled(if: FullDyldCache.cachedHost != nil, "needs the host's dyld shared cache"))
    func smallSystemImage() async throws {
        try await Self.expectContract(in: Self.systemImage(named: "GroupActivities"), minimumMemberCount: 1000)
    }

    @Test(
        .enabled(if: runsOverLargeSystemImages, "set SWIFT_SECTION_LARGE_SYSTEM_IMAGES to run"),
        arguments: ["libswiftCore", "Foundation", "AppKit", "SwiftUICore", "SwiftUI"]
    )
    func largeSystemImage(named imageName: String) async throws {
        try await Self.expectContract(in: Self.systemImage(named: imageName), minimumMemberCount: 1000)
    }

    private static func systemImage(named imageName: String) throws -> MachOFile {
        let cache = try #require(FullDyldCache.cachedHost)
        return try #require(try cache.mainCache.machOFile(by: .name(imageName)), "no \(imageName) in the dyld cache")
    }

    private static func expectContract<MachO>(
        in machO: MachO,
        minimumMemberCount: Int,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws where MachO: MachOFieldLayoutRenderable & MachOSwiftSectionRepresentableWithCache & Sendable {
        let report = try await InterfaceEntryContract(in: machO).check()
        #expect(report.memberCount >= minimumMemberCount, sourceLocation: sourceLocation)
        #expect(report.regionCount >= minimumMemberCount, sourceLocation: sourceLocation)
        #expect(report.violations.isEmpty, "\(report.violations.count) violations:\n\(report.violations.prefix(20).joined(separator: "\n"))", sourceLocation: sourceLocation)
    }
}

// MARK: - Contract

private struct InterfaceEntryContract<MachO: MachOFieldLayoutRenderable & MachOSwiftSectionRepresentableWithCache & Sendable> {
    struct Report {
        var memberCount = 0
        var regionCount = 0
        var violations: [String] = []
    }

    /// Names every definition the printer starts.
    private final class PrintedDefinitionRecorder: SwiftIndexEvents.Handler, @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [String: Int] = [:]

        func handle(event: SwiftIndexEvents.Payload) {
            guard case .definitionPrintStarted(let context) = event else { return }
            lock.withLock { storage["\(context.kind) \(context.name)", default: 0] += 1 }
        }

        var countByDefinition: [String: Int] {
            lock.withLock { storage }
        }
    }

    private let machO: MachO
    private let builder: SwiftInterfaceBuilder<MachO>
    private let recorder = PrintedDefinitionRecorder()

    init(in machO: MachO) async throws {
        self.machO = machO
        builder = try SwiftInterfaceBuilder(
            configuration: .init(indexConfiguration: .init(showCImportedTypes: true), printConfiguration: Self.configuration()),
            eventHandlers: [recorder],
            in: machO
        )
        try await builder.prepare()
    }

    /// Every address, and everything a macro generated, so that whatever has
    /// an address prints it.
    private static func configuration(marksMembers: Bool = false) -> SwiftDeclarationPrintConfiguration {
        var configuration = SwiftDeclarationPrintConfiguration()
        configuration.printMemberAddress = true
        configuration.expandsMacros = true
        configuration.marksNestedDefinitions = true
        configuration.marksMembers = marksMembers
        return configuration
    }

    func check() async throws -> Report {
        var report = Report()
        let catalog = SwiftInterfaceEntryCatalog(indexer: builder.indexer)

        // Before anything prints: an entry must not lack a definition that
        // printing it, or something else, would have completed.
        var countByDefinition: [String: Int] = [:]
        var definitions: [(entry: SwiftInterfaceEntry, definition: SwiftInterfaceDefinition)] = []
        func visit(_ entry: SwiftInterfaceEntry) {
            for definition in catalog.definitions(of: entry) {
                definitions.append((entry, definition))
                for printedDefinition in Self.printedDefinitions(of: definition) {
                    countByDefinition[printedDefinition, default: 0] += 1
                }
            }
            entry.children.forEach(visit)
        }
        catalog.entries.forEach(visit)
        _ = try await builder.printRoot()
        let wholeInterfaceCountByDefinition = recorder.countByDefinition
        for printedDefinition in Set(countByDefinition.keys).union(wholeInterfaceCountByDefinition.keys) {
            let entryCount = countByDefinition[printedDefinition, default: 0]
            let wholeInterfaceCount = wholeInterfaceCountByDefinition[printedDefinition, default: 0]
            if entryCount != wholeInterfaceCount {
                report.violations.append("the entries print \(printedDefinition) \(entryCount) times, the interface \(wholeInterfaceCount)")
            }
        }
        var definitionIdentifiers: Set<ObjectIdentifier> = []
        for (entry, definition) in definitions {
            guard let identifier = Self.objectIdentifier(of: definition) else { continue }
            if !definitionIdentifiers.insert(identifier).inserted {
                report.violations.append("\(entry.subject): \(definition) belongs to several entries")
            }
        }

        let markedPrinter = SwiftDeclarationPrinter(configuration: Self.configuration(marksMembers: true), in: machO)
        let plainPrinter = SwiftDeclarationPrinter(configuration: Self.configuration(), in: machO)
        for (_, definition) in definitions {
            let marked = try await markedPrinter.printDefinition(definition).frozen()
            let plain = try await plainPrinter.printDefinition(definition).frozen()
            try check(definition, marked: marked, plain: plain, reportingTo: &report)
        }
        return report
    }

    private func check(_ definition: SwiftInterfaceDefinition, marked: FrozenSemanticString, plain: FrozenSemanticString, reportingTo report: inout Report) throws {
        let label = Self.printedDefinitions(of: definition).first ?? "\(definition)"
        let (unmarked, annotations) = marked.separatingAnnotationRegions()
        if unmarked != plain {
            report.violations.append("\(label): the marked print separates to something else")
        }

        let members = try definition.members(in: machO)
        report.memberCount += members.count
        // Two blocks of one entry may list one default implementation; within
        // a block a key names one member.
        let memberByIdentifier = Dictionary(members.map { ($0.identifier, $0) }) { first, _ in
            report.violations.append("\(label): \(first.identifier) names two members")
            return first
        }

        // A nested type's members belong to its own entry.
        let nestedRanges = unmarked.separatingDefinitionRegions().definitions.regions.map { Int($0.utf8Offset) ..< Int($0.utf8Offset + $0.utf8Length) }
        let text = Array(unmarked.string.utf8)
        var printedIdentifiers: Set<String> = []
        var addressesInRegions = 0
        for region in annotations.regions {
            let range = Int(region.utf8Offset) ..< Int(region.utf8Offset + region.utf8Length)
            guard !nestedRanges.contains(where: { $0.contains(range.lowerBound) }) else { continue }
            guard let identifier = region.kind.memberIdentifier else {
                report.violations.append("\(label): a region of kind \(region.kind.rawValue)")
                continue
            }
            report.regionCount += 1
            if !printedIdentifiers.insert(identifier).inserted {
                report.violations.append("\(label): \(identifier) has several regions")
            }
            let addresses = Self.addresses(in: text[range])
            addressesInRegions += addresses.count
            if let member = memberByIdentifier[identifier] {
                let missing = Set(addresses).subtracting(member.implementations.map(\.address))
                if !missing.isEmpty {
                    report.violations.append("\(label): \(identifier) prints \(missing.map { String($0, radix: 16) }), not its own")
                }
            } else if !["field:", "associatedtype:", "requirement:"].contains(where: identifier.hasPrefix) {
                report.violations.append("\(label): \(identifier) is no member")
            } else if !addresses.isEmpty {
                report.violations.append("\(label): \(identifier) prints addresses and is no member")
            }
        }

        let hiddenIdentifiers = Self.identifiersPrintedNowhere(in: definition)
        for member in members where !printedIdentifiers.contains(member.identifier) && member.kind != .initializer && !hiddenIdentifiers(member) {
            report.violations.append("\(label): \(member.kind) \(member.name) (\(member.identifier)) has no region")
        }

        let ownText = nestedRanges.isEmpty ? text[...] : text.indices.filter { index in !nestedRanges.contains { $0.contains(index) } }.map { text[$0] }[...]
        if Self.addresses(in: ownText).count != addressesInRegions {
            report.violations.append("\(label): \(Self.addresses(in: ownText).count) addresses, \(addressesInRegions) of them in regions")
        }
    }

    /// Whether the interface leaves out a member with code: the storage and
    /// projection of a wrapped property, which its declaration stands for.
    private static func identifiersPrintedNowhere(in definition: SwiftInterfaceDefinition) -> (SwiftInterfaceMember) -> Bool {
        guard case .type(let typeDefinition) = definition, !typeDefinition.wrappedProperties.isEmpty else { return { _ in false } }
        let hiddenNames = Set(typeDefinition.wrappedProperties.flatMap { [$0.backingFieldName, "$" + $0.name] })
        return { hiddenNames.contains($0.name) }
    }

    // MARK: Definitions

    /// What the printer reports starting when it prints `definition`, nested
    /// definitions left out; nothing for a category conformance, which it
    /// reports nothing of.
    private static func printedDefinitions(of definition: SwiftInterfaceDefinition) -> [String] {
        func trailing(_ extensionDefinitions: [ExtensionDefinition]) -> [String] {
            extensionDefinitions.map { "\(SwiftIndexEvents.PrintingDefinitionKind.extension) \($0.extensionName.name)" }
        }
        switch definition {
        case .type(let typeDefinition):
            return ["\(SwiftIndexEvents.PrintingDefinitionKind.type) \(typeDefinition.typeName.name)"]
        case .protocol(let protocolDefinition):
            return ["\(SwiftIndexEvents.PrintingDefinitionKind.protocol) \(protocolDefinition.protocolName.name)"]
                + (protocolDefinition.printsDefaultImplementationExtensionsAfterDeclaration ? trailing(protocolDefinition.defaultImplementationExtensions) : [])
        case .extension(let extensionDefinition):
            return trailing([extensionDefinition])
        case .objcProtocol(let objcProtocolDefinition):
            return ["\(SwiftIndexEvents.PrintingDefinitionKind.protocol) \(objcProtocolDefinition.protocolName.name)"]
                + trailing(objcProtocolDefinition.defaultImplementationExtensions)
        case .objcCategoryConformance:
            return []
        }
    }

    private static func objectIdentifier(of definition: SwiftInterfaceDefinition) -> ObjectIdentifier? {
        switch definition {
        case .type(let typeDefinition): ObjectIdentifier(typeDefinition)
        case .protocol(let protocolDefinition): ObjectIdentifier(protocolDefinition)
        case .extension(let extensionDefinition): ObjectIdentifier(extensionDefinition)
        case .objcProtocol(let objcProtocolDefinition): ObjectIdentifier(objcProtocolDefinition)
        case .objcCategoryConformance: nil
        }
    }

    // MARK: Text

    /// The addresses the `// Address…: 0x…` comments of `text` give.
    private static func addresses(in text: ArraySlice<UInt8>) -> [UInt64] {
        String(decoding: text, as: UTF8.self).split(separator: "\n").compactMap { line in
            guard let comment = line.range(of: "// Address"), let digits = line[comment.upperBound...].range(of: ": 0x") else { return nil }
            return UInt64(line[digits.upperBound...].prefix(while: \.isHexDigit), radix: 16)
        }
    }
}
