import MachOSwiftSection
import OrderedCollections
import SwiftDeclaration
@_spi(Support) import SwiftIndexing
@_spi(Internals) import SwiftSymbols

/// Which entries an image's Swift side has, and which definitions each one
/// prints (evolution proposal `member-addresses-and-type-interface`).
///
/// A type or protocol the image declares holds everything the image says about
/// it: its declaration, its extensions, its conformances. What the image adds
/// to another image's type is an entry of its own. A type imported from C is
/// both: the image carries only a copy of its descriptor, so the type's entry
/// holds the conformances the Clang importer synthesized with that copy, and
/// the image's own extensions and conformances are entries beside it.
///
/// Whatever a whole interface of the image prints below its globals belongs to
/// exactly one entry.
///
/// Made from an indexer whose `prepare()` has returned. The specializations a
/// host makes of a generic type are the host's: no entry lists them.
public struct SwiftInterfaceEntryCatalog<MachO: MachOSwiftSectionRepresentableWithCache>: Sendable {
    /// The image's top-level entries: its types, its protocols, its `@objc`
    /// protocols, then what it adds to types and protocols without an entry to
    /// hold it, each kind in the order the image declares them.
    public let entries: [SwiftInterfaceEntry]

    let indexer: SwiftDeclarationIndexer<MachO>

    /// The Objective-C protocols the image's extensions of other modules'
    /// classes adopt, filed under the extended class's extension name: the key
    /// its conformance extensions are filed under too, so an entry prints
    /// both.
    let objcCategoryConformancesByExtensionName: OrderedDictionary<ExtensionName, [ObjCCategoryConformance]>

    @_spi(Support)
    public init(indexer: SwiftDeclarationIndexer<MachO>) {
        var objcCategoryConformancesByExtensionName: OrderedDictionary<ExtensionName, [ObjCCategoryConformance]> = [:]
        for conformance in indexer.objcCategoryConformances {
            objcCategoryConformancesByExtensionName[conformance.extendedTypeName.extensionName, default: []].append(conformance)
        }
        self.indexer = indexer
        self.objcCategoryConformancesByExtensionName = objcCategoryConformancesByExtensionName
        self.entries = Self.makeEntries(indexer: indexer, objcCategoryConformancesByExtensionName: objcCategoryConformancesByExtensionName)
    }

    // MARK: - Lookup

    /// The entries about the type `name`: its own, nested or not, then the
    /// ones for what the image adds to it. An extension constrained to certain
    /// generic arguments counts, whatever arguments `name` has.
    public func entries(for name: TypeName) -> [SwiftInterfaceEntry] {
        entries(about: name.extensionName) { subject in
            if case .type = subject { true } else { false }
        }
    }

    /// The entries about the protocol `name`, as ``entries(for:)-(TypeName)``
    /// gives a type's.
    public func entries(for name: ProtocolName) -> [SwiftInterfaceEntry] {
        entries(about: name.extensionName) { subject in
            switch subject {
            case .protocol, .objcProtocol: true
            default: false
            }
        }
    }

    private func entries(about name: ExtensionName, whereDeclaresSubject declaresSubject: (SwiftInterfaceEntry.Subject) -> Bool) -> [SwiftInterfaceEntry] {
        var declaringEntries: [SwiftInterfaceEntry] = []
        var addingEntries: [SwiftInterfaceEntry] = []
        func visit(_ entry: SwiftInterfaceEntry) {
            let entryName = entry.subject.extensionName
            if entryName == name || entryName.node.namesSameDeclaration(as: name.node) {
                if declaresSubject(entry.subject) {
                    declaringEntries.append(entry)
                } else {
                    addingEntries.append(entry)
                }
            }
            entry.children.forEach(visit)
        }
        entries.forEach(visit)
        return declaringEntries + addingEntries
    }
}

// MARK: - Entries

extension SwiftInterfaceEntryCatalog {
    private static func makeEntries(
        indexer: SwiftDeclarationIndexer<MachO>,
        objcCategoryConformancesByExtensionName: OrderedDictionary<ExtensionName, [ObjCCategoryConformance]>
    ) -> [SwiftInterfaceEntry] {
        let typeDefinitions = indexer.allTypeDefinitions
        let protocolDefinitions = indexer.allProtocolDefinitions
        let objcProtocolDefinitions = indexer.objcProtocolDefinitions
        let typeExtensionDefinitions = indexer.typeExtensionDefinitions
        let conformanceExtensionDefinitions = indexer.conformanceExtensionDefinitions
        let grouping = SwiftInterfaceEntryGrouping(indexer: indexer)

        func entry(for typeDefinition: TypeDefinition) -> SwiftInterfaceEntry {
            // Types and protocols the image declares in an extension of the
            // type have an extension context for a parent, so the indexer
            // files them under the extension. The type's entry prints that
            // extension, so they are listed under the type. An imported type's
            // extensions are entries of their own, which list them.
            let extensionDefinitions = grouping.isImportedFromC(typeDefinition) ? [] : typeExtensionDefinitions[typeDefinition.typeName.extensionName] ?? []
            let childTypeNames = Set(typeDefinition.typeChildren.map(\.typeName))
            let extensionTypeChildren = extensionDefinitions.flatMap(\.types).filter { !childTypeNames.contains($0.typeName) }
            return SwiftInterfaceEntry(
                subject: .type(typeDefinition.typeName),
                children: (typeDefinition.typeChildren + extensionTypeChildren).map(entry(for:))
                    + (typeDefinition.protocolChildren + extensionDefinitions.flatMap(\.protocols)).map(entry(for:))
            )
        }
        func entry(for protocolDefinition: ProtocolDefinition) -> SwiftInterfaceEntry {
            SwiftInterfaceEntry(subject: .protocol(protocolDefinition.protocolName))
        }
        func entry(for subject: SwiftInterfaceEntry.Subject, holding extensionDefinitions: [ExtensionDefinition]) -> SwiftInterfaceEntry {
            SwiftInterfaceEntry(
                subject: subject,
                children: extensionDefinitions.flatMap(\.types).map(entry(for:)) + extensionDefinitions.flatMap(\.protocols).map(entry(for:))
            )
        }

        var entries = indexer.rootTypeDefinitions.values.map(entry(for:))
        entries += indexer.rootProtocolDefinitions.values.map(entry(for:))
        entries += objcProtocolDefinitions.keys.map { SwiftInterfaceEntry(subject: .objcProtocol($0)) }
        for (extensionName, extensionDefinitions) in typeExtensionDefinitions {
            guard let typeName = extensionName.typeName, typeDefinitions[typeName].map(grouping.isImportedFromC) ?? true else { continue }
            entries.append(entry(for: .typeExtension(extensionName), holding: extensionDefinitions))
        }
        for (extensionName, extensionDefinitions) in indexer.protocolExtensionDefinitions {
            // An `@objc` protocol's extensions print with it, as a Swift
            // protocol's do.
            guard let protocolName = extensionName.protocolName, protocolDefinitions[protocolName] == nil, objcProtocolDefinitions[protocolName] == nil else { continue }
            entries.append(entry(for: .protocolExtension(extensionName), holding: extensionDefinitions))
        }
        for (extensionName, extensionDefinitions) in indexer.typeAliasExtensionDefinitions {
            entries.append(entry(for: .typeAliasExtension(extensionName), holding: extensionDefinitions))
        }
        for extensionName in conformanceExtensionDefinitions.keys {
            let extensionDefinitions = grouping.conformanceEntryExtensionDefinitions(for: extensionName)
            guard !extensionDefinitions.isEmpty else { continue }
            entries.append(entry(for: .conformance(extensionName), holding: extensionDefinitions))
        }
        // A class whose only conformances here are Objective-C ones gets an
        // entry of its own; one with conformance extensions prints them in
        // that entry.
        for extensionName in objcCategoryConformancesByExtensionName.keys {
            guard conformanceExtensionDefinitions[extensionName] == nil, extensionName.typeName.map({ typeDefinitions[$0] == nil }) ?? true else { continue }
            entries.append(SwiftInterfaceEntry(subject: .conformance(extensionName)))
        }
        return entries
    }
}

// MARK: - Names

extension SwiftInterfaceEntry.Subject {
    /// The name an extension of the subject has.
    var extensionName: ExtensionName {
        switch self {
        case .type(let typeName): typeName.extensionName
        case .protocol(let protocolName), .objcProtocol(let protocolName): protocolName.extensionName
        case .typeExtension(let extensionName), .protocolExtension(let extensionName), .typeAliasExtension(let extensionName), .conformance(let extensionName): extensionName
        }
    }
}

extension ExtensionName {
    /// The type an extension of this name extends; `nil` for a protocol's or
    /// a type alias's.
    var typeName: TypeName? {
        if case .type(let typeKind) = kind { TypeName(node: node, kind: typeKind) } else { nil }
    }

    /// The protocol an extension of this name extends; `nil` for any other.
    var protocolName: ProtocolName? {
        if case .protocol = kind { ProtocolName(node: node) } else { nil }
    }
}
