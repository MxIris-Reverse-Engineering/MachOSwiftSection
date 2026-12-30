import Foundation
import MachOKit
import ObjCIndexing
import Semantic
import SwiftDeclaration
@_spi(Support) import SwiftIndexing
@_spi(Support) import SwiftInterface
import SwiftSymbols
@_spi(Support) import SwiftPrinting
import TypeRelationships

/// `swift-section members`: list a type's members and the addresses of the
/// code behind them, those Swift knows and those Objective-C knows, by the
/// declaration that holds them (evolution proposal
/// `member-addresses-and-type-interface`).
///
/// A member without code is left out: a protocol's requirement, a stored
/// property nothing keeps an accessor of.
public struct MembersRequest: Sendable, Equatable {
    /// Looked up as `TypeHierarchyRequest.typeName` is, in the image alone:
    /// of a type the image only extends, it is the extensions' members that
    /// are listed.
    public var typeName: String
    public var source: MachOSource
    /// Only members whose name contains it, ignoring case; `nil` and an empty
    /// string list all.
    public var memberName: String?
    public var report: MembersReport
    public var destination: ProductDestination

    public init(
        typeName: String,
        source: MachOSource,
        memberName: String? = nil,
        report: MembersReport = .text,
        destination: ProductDestination = .output
    ) {
        self.typeName = typeName
        self.source = source
        self.memberName = memberName
        self.report = report
        self.destination = destination
    }

    /// Indexes the image and delivers the report. A type without a member to
    /// list is reported with no groups, and a warning says so.
    ///
    /// Throws `TypeRelationshipsRequestError.typeNotFound` when the image has
    /// no type by the name, and before anything is indexed what writing to
    /// `destination` would.
    public func run(output: some SwiftSectionOutput) async throws {
        try destination.checkCanBeWritten()
        let machOFile = try source.load().upgradingSwiftMetadataIfSupported(reportingTo: output)
        let imagePath = RelationshipGraphLoader.imagePath(of: machOFile)
        output.reportProgress("Indexing \(imagePath.lastPathComponent)…")

        // No search paths: what an index reads from a dependency are facts
        // about how a member is declared, which its address does not depend on.
        let indexer = SwiftDeclarationIndexer(
            configuration: SwiftDeclarationIndexConfiguration(showCImportedTypes: true, dependencySearchPaths: []),
            eventHandlers: output.indexEventHandlers(forInputLabeled: nil),
            in: machOFile
        )
        try await indexer.prepare()
        let lookup = try await ImageTypeLookup(preparedIndexer: indexer, output: output)
        let printer = SwiftDeclarationPrinter(configuration: SwiftDeclarationPrintConfiguration(), eventHandlers: [], in: machOFile)

        var results: [MembersReportDocument.Result] = []
        for foundType in try lookup.types(named: typeName) {
            results += await self.results(for: foundType, in: lookup, printer: printer, machOFile: machOFile, output: output)
        }
        for result in results where result.groups.isEmpty {
            let filterDescription = memberNameFilter.map { " whose name contains '\($0)'" } ?? ""
            output.reportWarning("warning: \(imagePath.lastPathComponent) has no code of a member of \(result.type.qualifiedName)\(filterDescription)")
        }

        let document = MembersReportDocument(searchedImagePaths: [imagePath], results: results)
        try destination.deliver(document.rendered(as: report), to: output, announcingFileWith: { "Report written to \($0)" })
    }

    // MARK: - Results

    /// One per side of the type that has members, and one of no groups when
    /// neither has. A type of one side has everything under that one, a class
    /// written in Objective-C its Swift extensions too.
    private func results(
        for foundType: ImageTypeLookup.FoundType,
        in lookup: ImageTypeLookup,
        printer: SwiftDeclarationPrinter<MachOFile>,
        machOFile: MachOFile,
        output: some SwiftSectionOutput
    ) async -> [MembersReportDocument.Result] {
        var swiftGroups: [MembersReportDocument.Group] = []
        for definition in foundType.entries.flatMap(lookup.catalog.definitions(of:)) {
            do {
                // Its default implementations are complete only once it is
                // indexed, and `members(in:)` is asked about those alone.
                if case .protocol(let protocolDefinition) = definition {
                    try protocolDefinition.index(in: machOFile)
                }
                for block in Self.blocks(of: definition) {
                    let members = try block.members(in: machOFile).filter { !$0.isRequirement }.map(MembersReportDocument.Member.init)
                    if let group = await group(titled: Self.title(of: block, printer: printer), members: members) {
                        swiftGroups.append(group)
                    }
                }
            } catch {
                output.reportWarning("warning: the members of \(definition.printingContext.name) could not be read: \(error)")
            }
        }
        let objcGroups = foundType.objcDeclarations.compactMap { declaration in
            group(titled: Self.title(of: declaration), members: Self.members(of: declaration, in: lookup).map(MembersReportDocument.Member.init))
        }

        guard let swiftSide = foundType.swiftSide, let objcSide = foundType.objcSide else {
            return [foundType.swiftSide ?? foundType.objcSide].compactMap(\.self).map {
                MembersReportDocument.Result(type: $0, groups: swiftGroups + objcGroups)
            }
        }
        let results = [
            MembersReportDocument.Result(type: swiftSide, groups: swiftGroups),
            MembersReportDocument.Result(type: objcSide, groups: objcGroups),
        ]
        let resultsWithMembers = results.filter { !$0.groups.isEmpty }
        return resultsWithMembers.isEmpty ? Array(results.prefix(1)) : resultsWithMembers
    }

    /// No string contains the empty one to `range(of:)`.
    private var memberNameFilter: String? {
        memberName.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// `nil` when nothing of the declaration is to be listed.
    private func group(titled title: String?, members: [MembersReportDocument.Member]) -> MembersReportDocument.Group? {
        let listedMembers = members.filter { member in
            !member.implementations.isEmpty && (memberNameFilter.map { member.name.range(of: $0, options: .caseInsensitive) != nil } ?? true)
        }
        return listedMembers.isEmpty ? nil : MembersReportDocument.Group(title: title, members: listedMembers)
    }

    // MARK: - Declarations

    /// The definition and, apart from it, the default implementations that
    /// print with it.
    private static func blocks(of definition: SwiftInterfaceDefinition) -> [SwiftInterfaceDefinition] {
        switch definition {
        case .protocol(let protocolDefinition) where protocolDefinition.printsDefaultImplementationExtensionsAfterDeclaration:
            // The requirements have no code, so the protocol's own block has
            // nothing else to list.
            protocolDefinition.defaultImplementationExtensions.map { .extension($0) }
        case .objcProtocol(let protocolDefinition):
            protocolDefinition.defaultImplementationExtensions.map { .extension($0) }
        case .type, .protocol, .extension, .objcCategoryConformance:
            [definition]
        }
    }

    /// An extension's header; `nil` for the type's own declaration.
    private static func title(of definition: SwiftInterfaceDefinition, printer: SwiftDeclarationPrinter<MachOFile>) async -> String? {
        guard case .extension(let extensionDefinition) = definition else { return nil }
        let header = await LargeStackTaskExecution.run {
            try? await printer.printExtensionHeader(extensionDefinition, level: 1).string
        }
        // Without the brace, and on one line whatever attributes precede it.
        let headerWords = header?.split(whereSeparator: \.isWhitespace).filter { $0 != "{" }.joined(separator: " ")
        return headerWords ?? "extension \(extensionDefinition.extensionName.name)"
    }

    private static func title(of declaration: ImageTypeLookup.ObjCDeclaration) -> String? {
        switch declaration {
        case .class, .protocol: nil
        case .category(let uniqueName): "@interface \(uniqueName)"
        }
    }

    private static func members(of declaration: ImageTypeLookup.ObjCDeclaration, in lookup: ImageTypeLookup) -> [ObjCInterfaceMember] {
        let members: [ObjCInterfaceMember]? = switch declaration {
        case .class(let name): lookup.objcIndexer?.members(ofClassNamed: name)
        case .protocol(let name): lookup.objcIndexer?.members(ofProtocolNamed: name)
        case .category(let uniqueName): lookup.objcIndexer?.members(ofCategoryNamed: uniqueName)
        }
        return members ?? []
    }
}

// MARK: - Members

extension MembersReportDocument.Member {
    fileprivate init(_ member: SwiftInterfaceMember) {
        self.init(
            name: member.fullName,
            kind: member.kind.rawValue,
            isStatic: member.isStatic,
            implementations: member.implementations.map { implementation in
                let role = switch implementation.role {
                case .body: "body"
                case .accessor(let accessorKind): accessorKind.addressLabel ?? "storage"
                case .storage: "storage"
                case .destructor: "destructor"
                }
                return MembersReportDocument.Implementation(role: role, symbolName: implementation.symbolName, address: Self.description(ofAddress: implementation.address))
            }
        )
    }

    fileprivate init(_ member: ObjCInterfaceMember) {
        self.init(
            name: member.name,
            kind: member.kind.rawValue,
            isStatic: member.isClassMember,
            implementations: member.implementations.map { implementation in
                MembersReportDocument.Implementation(
                    role: implementation.role.rawValue,
                    symbolName: implementation.symbolName,
                    address: Self.description(ofAddress: implementation.address)
                )
            }
        )
    }

    private static func description(ofAddress address: UInt64) -> String {
        "0x" + String(address, radix: 16, uppercase: true)
    }
}
