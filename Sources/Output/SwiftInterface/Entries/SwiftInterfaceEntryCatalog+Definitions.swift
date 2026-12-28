import MachOSwiftSection
import OrderedCollections
import SwiftDeclaration
@_spi(Support) import SwiftIndexing

extension SwiftInterfaceEntryCatalog {
    /// The blocks of `entry`, in printing order: the declaration first, then
    /// its extensions and conformances, the Objective-C protocols adopted by
    /// categories last. Empty for an entry of another image.
    ///
    /// Indexes a protocol: its list of default implementations is complete
    /// only then. Under library evolution its own pass finds the default of a
    /// requirement the image's symbols do not name. A pass that fails is
    /// reported when the protocol prints.
    public func definitions(of entry: SwiftInterfaceEntry) -> [SwiftInterfaceDefinition] {
        let grouping = SwiftInterfaceEntryGrouping(indexer: indexer)
        switch entry.subject {
        case .type(let typeName):
            guard let typeDefinition = indexer.allTypeDefinitions[typeName] else { return [] }
            return [.type(typeDefinition)]
                + grouping.typeEntryExtensionDefinitions(for: typeDefinition).map(SwiftInterfaceDefinition.extension)
                + objcCategoryConformances(of: typeName.extensionName)
        case .protocol(let protocolName):
            guard let protocolDefinition = indexer.allProtocolDefinitions[protocolName] else { return [] }
            try? protocolDefinition.index(in: indexer.machO)
            return [.protocol(protocolDefinition)]
                + defaultImplementationExtensionsPrintedApart(from: protocolDefinition)
                + unattachedExtensions(of: protocolName)
        case .objcProtocol(let protocolName):
            guard let objcProtocolDefinition = indexer.objcProtocolDefinitions[protocolName] else { return [] }
            return [.objcProtocol(objcProtocolDefinition)]
        case .typeExtension(let extensionName):
            return (indexer.typeExtensionDefinitions[extensionName] ?? []).map(SwiftInterfaceDefinition.extension)
        case .protocolExtension(let extensionName):
            return (indexer.protocolExtensionDefinitions[extensionName] ?? []).map(SwiftInterfaceDefinition.extension)
        case .typeAliasExtension(let extensionName):
            return (indexer.typeAliasExtensionDefinitions[extensionName] ?? []).map(SwiftInterfaceDefinition.extension)
        case .conformance(let extensionName):
            return grouping.conformanceEntryExtensionDefinitions(for: extensionName).map(SwiftInterfaceDefinition.extension)
                + objcCategoryConformances(of: extensionName)
        }
    }

    /// The Objective-C protocols the image's categories adopt for the class
    /// `extensionName` names.
    private func objcCategoryConformances(of extensionName: ExtensionName) -> [SwiftInterfaceDefinition] {
        (objcCategoryConformancesByExtensionName[extensionName] ?? []).map { conformance in
            .objcCategoryConformance(conformance, isNotExported: indexer.isNotExported(conformance))
        }
    }

    /// The protocol's default implementations, unless the printer prints them
    /// after the declaration itself: a protocol nested in a type, or declared
    /// in an extension, prints inside braces no extension can go into, so
    /// they follow it as blocks of their own.
    private func defaultImplementationExtensionsPrintedApart(from protocolDefinition: ProtocolDefinition) -> [SwiftInterfaceDefinition] {
        guard !protocolDefinition.printsDefaultImplementationExtensionsAfterDeclaration else { return [] }
        return protocolDefinition.defaultImplementationExtensions.map(SwiftInterfaceDefinition.extension)
    }

    /// The extensions of a protocol the image declares, less the ones the
    /// indexer attached to it as its default implementations: those stay in
    /// the extension table as well, but print with the protocol.
    private func unattachedExtensions(of protocolName: ProtocolName) -> [SwiftInterfaceDefinition] {
        (indexer.protocolExtensionDefinitions[protocolName.extensionName] ?? [])
            .filter { !$0.isAttachedToProtocolDefinition }
            .map(SwiftInterfaceDefinition.extension)
    }
}

/// Which entry an extension or conformance of a type goes to. The list of
/// entries and the definitions of one both ask here, so they cannot disagree.
struct SwiftInterfaceEntryGrouping<MachO: MachOSwiftSectionRepresentableWithCache> {
    let indexer: SwiftDeclarationIndexer<MachO>

    /// Whether the type's descriptor sits in the Clang importer's `__C` or
    /// `__C_Synthesized` module. A descriptor whose parent chain cannot be
    /// read counts as the image's own.
    func isImportedFromC(_ typeDefinition: TypeDefinition) -> Bool {
        (try? typeDefinition.typeContextDescriptorWrapper.contextDescriptor.isCImportedContextDescriptor(in: indexer.machO.context)) ?? false
    }

    /// The extensions the entry of `typeDefinition` prints after the type:
    /// all of them for a type the image declares, and only the conformances
    /// the Clang importer synthesized for an imported one.
    func typeEntryExtensionDefinitions(for typeDefinition: TypeDefinition) -> [ExtensionDefinition] {
        let extensionName = typeDefinition.typeName.extensionName
        let conformanceDefinitions = indexer.conformanceExtensionDefinitions[extensionName] ?? []
        guard !isImportedFromC(typeDefinition) else {
            return conformanceDefinitions.filter(\.isSynthesizedByClangImporter)
        }
        return (indexer.typeExtensionDefinitions[extensionName] ?? []) + conformanceDefinitions
    }

    /// The conformances the conformance entry of `extensionName` prints:
    /// every one of a type outside the image, only the image's own of an
    /// imported type, and none of a type the image declares, whose entry
    /// prints them.
    func conformanceEntryExtensionDefinitions(for extensionName: ExtensionName) -> [ExtensionDefinition] {
        guard let typeName = extensionName.typeName else { return [] }
        let conformanceDefinitions = indexer.conformanceExtensionDefinitions[extensionName] ?? []
        guard let typeDefinition = indexer.allTypeDefinitions[typeName] else { return conformanceDefinitions }
        guard isImportedFromC(typeDefinition) else { return [] }
        return conformanceDefinitions.filter { !$0.isSynthesizedByClangImporter }
    }
}

extension ExtensionDefinition {
    /// Whether the Clang importer synthesized the conformance — the
    /// `RawRepresentable`, `Equatable` and the like every module that uses an
    /// imported type gets a copy of — rather than the image declaring it.
    /// Swift marks exactly those `isSynthesizedNonUnique`
    /// (`NormalProtocolConformance::isSynthesizedNonUnique()`).
    fileprivate var isSynthesizedByClangImporter: Bool {
        protocolConformanceDescriptor?.layout.flags.isSynthesizedNonUnique ?? false
    }
}

extension SwiftDeclarationIndexer {
    /// Whether the exported-only filter leaves `conformance` out. One on a
    /// class of this image that is not exported goes with the class, and so
    /// does one whose every protocol is a Swift-declared `@objc` protocol of
    /// this image that is not exported (a private one; evolution proposal
    /// `export-verdict-without-local-symbols`), as a Swift type's conformance
    /// to a non-exported protocol does. One that adopts an exported or
    /// unjudged protocol as well is kept whole.
    func isNotExported(_ conformance: ObjCCategoryConformance) -> Bool {
        if allTypeDefinitions[conformance.extendedTypeName]?.exportStatus.isDefinitelyNotExported == true {
            return true
        }
        return !conformance.protocolNames.isEmpty && conformance.protocolNames.allSatisfy { protocolName in
            objcProtocolDefinitions[protocolName]?.exportStatus.isDefinitelyNotExported == true
        }
    }
}
