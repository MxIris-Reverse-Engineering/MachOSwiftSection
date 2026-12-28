import Foundation
import MachOKit
import MachOFoundation
import MachOSwiftSection
import SwiftDeclaration
import SwiftIndexing
@_spi(Support) import SwiftPrinting
@_spi(Support) import SwiftInterface
import SwiftDeclarationRendering
import OutputTransformer
import SwiftOutputTransformer
#if os(macOS)
import TypeIndexing
import SwiftTypeNameResolution
import Semantic
#endif

/// `swift-section interface`: generate a `.swiftinterface` from a binary.
public struct InterfaceRequest: Sendable, Equatable {
    /// Whether `__C` / `__ObjC` type module names are resolved to their real
    /// modules (`__C.NSString` → `Foundation.NSString`).
    public enum CModuleNameResolution: Sendable, Hashable {
        case disabled
        /// Index the SDK modules the binary links, their APINotes and the
        /// dependencies' ObjC metadata. Needs Xcode; the first run per SDK
        /// generates module interfaces through sourcekitd and caches the
        /// extraction. `supplementaryAPINotesPaths` adds `.apinotes` files (or
        /// directories of them) for frameworks with no SDK module, loaded on
        /// top of the SDK's own; later paths override earlier ones.
        case enabled(supplementaryAPINotesPaths: [String])
    }

    public var source: MachOSource
    /// Only what the image declares of this type or protocol — its declaration,
    /// extensions and conformances — looked up as
    /// `TypeHierarchyRequest.typeName` is, in the image alone; `nil` prints the
    /// whole image. The imports and the image's globals are left out, and
    /// indexing takes as long as for the whole. Fails with
    /// ``InterfaceRequestError/noSwiftDeclaration(typeName:imagePath:objcDeclarationNames:)``
    /// for a type Swift adds nothing to.
    public var typeName: String?
    /// Where the images a standalone binary links are looked for: by the
    /// accessor-thunk reader, the static layout engine and the indexer's
    /// cross-image facts. Named paths are consulted first.
    public var dependencySearchPaths: [DependencySearchPath]
    public var showsCImportedTypes: Bool
    /// Experimental: may fail to parse complex return types.
    public var parsesOpaqueReturnTypes: Bool
    public var cModuleNameResolution: CModuleNameResolution
    /// Whether a Swift type the SDK moved between modules
    /// (`@_originallyDefinedIn`) prints under the module that declares it
    /// now (`CoreGraphics.CGFloat` → `CoreFoundation.CGFloat`), for the SDK
    /// version the binary was built with. Reads the SDK's textual module
    /// interfaces; needs Xcode or the Command Line Tools, not sourcekitd, and
    /// is macOS only (evolution proposal `moved-swift-type-modules`).
    public var resolvesMovedTypeModules: Bool
    public var fieldOffsetComments: FieldOffsetComments
    public var emitsMemberAddresses: Bool
    /// For class methods, computed properties and non-final stored
    /// properties' accessors.
    public var emitsVTableOffsets: Bool
    public var emitsTypeLayout: Bool
    public var emitsEnumLayout: Bool
    /// A `not exported` comment on members none of whose symbols has an
    /// export-trie entry.
    public var emitsExportStatus: Bool
    /// The access level recovered for each declaration, as the keyword in
    /// front of it, or in a comment where the binary tells only that it is
    /// not public (evolution proposal `access-level-recovery`). `public` is
    /// an upper bound: `package`, `@usableFromInline` and `@_spi`
    /// declarations read the same.
    public var emitsAccessLevels: Bool
    /// A comment above every declaration whose name brings a private
    /// discriminator the declaration it is printed inside does not carry,
    /// naming the source file the discriminator was derived from — or saying
    /// it could not be recovered (evolution proposal
    /// `private-declaration-source-files`). Searches every discriminator the
    /// image declares once, after indexing: seconds to minutes for a
    /// framework the size of SwiftUI.
    public var emitsPrivateDeclarationSourceFiles: Bool
    /// Only the declarations the image exports: types and protocols whose
    /// descriptor symbol has an export-trie entry, extensions targeting them,
    /// and members with at least one exported symbol. A private or local
    /// declaration with no symbol to judge by is dropped too. `override` /
    /// `@objc` members and anything else without export evidence are kept.
    public var printsExportedDeclarationsOnly: Bool
    public var memberSortOrder: SwiftDeclarationMemberSortOrder
    /// Whether an ObjC method tied to its Swift member by the member's name
    /// alone (no symbol behind it) prints as `override`. The tie is recorded
    /// either way.
    public var infersObjCOverridesFromSelectorNames: Bool
    /// Names qualified with SE-0491 module selectors (`Swift::Int`), as a
    /// Swift 6.4 `.swiftinterface` spells them.
    public var usesModuleSelectors: Bool
    /// Existential types spelled with the `any` keyword (`any P`, `(any P)?`,
    /// `any P.Type`), as the compiler writes a `.swiftinterface`. On by
    /// default.
    public var usesExistentialAny: Bool
    /// How the types a mangling places in `__C` spell their names: the name
    /// Swift code uses (`AnyWeakAttribute`, from the image's own descriptors,
    /// under the module `cModuleNameResolution` finds), or the C name every
    /// mangled reference carries (`__C.AGWeakAttribute`). Swift names by
    /// default (evolution proposal `c-imported-type-name-spelling`).
    public var cImportedTypeNameSpelling: CImportedTypeNameSpelling
    /// What an attached macro generated, as the binary has it: an
    /// `@Observable` class's registrar, the storage and computed properties of
    /// its tracked properties, the generated methods and conformance. Off by
    /// default: the class prints with `@Observation.Observable` and the
    /// stored properties its source declared.
    public var expandsMacros: Bool
    /// Where a requirement about one of a protocol's own associated types
    /// prints: in the protocol's `where` clause, or on that `associatedtype`
    /// (`associatedtype Body: SwiftUI.View`). The requirements are the same
    /// either way; the binary does not record where the source wrote them.
    public var protocolRequirementPlacement: ProtocolRequirementPlacement
    /// A leading header comment: generator, image path, UUID, architecture,
    /// library-evolution detection, unrecoverable-facts notes.
    public var emitsHeader: Bool
    /// Lays a type that runs past the line width out over several lines, at
    /// its brackets (evolution proposal `multiline-type-formatting`). `nil`
    /// prints every type on one line.
    public var multilineTypeFormatting: MultilineTypeFormatting?
    public var commentTransformers: Transformer.SwiftConfiguration?
    public var destination: ProductDestination

    public init(
        source: MachOSource,
        typeName: String? = nil,
        dependencySearchPaths: [DependencySearchPath] = [],
        showsCImportedTypes: Bool = false,
        parsesOpaqueReturnTypes: Bool = false,
        cModuleNameResolution: CModuleNameResolution = .disabled,
        resolvesMovedTypeModules: Bool = false,
        fieldOffsetComments: FieldOffsetComments = .none,
        emitsMemberAddresses: Bool = false,
        emitsVTableOffsets: Bool = false,
        emitsTypeLayout: Bool = false,
        emitsEnumLayout: Bool = false,
        emitsExportStatus: Bool = false,
        emitsAccessLevels: Bool = false,
        emitsPrivateDeclarationSourceFiles: Bool = false,
        printsExportedDeclarationsOnly: Bool = false,
        memberSortOrder: SwiftDeclarationMemberSortOrder = .byCategory,
        infersObjCOverridesFromSelectorNames: Bool = false,
        usesModuleSelectors: Bool = false,
        usesExistentialAny: Bool = true,
        cImportedTypeNameSpelling: CImportedTypeNameSpelling = .swiftName,
        expandsMacros: Bool = false,
        protocolRequirementPlacement: ProtocolRequirementPlacement = .protocolWhereClause,
        emitsHeader: Bool = false,
        multilineTypeFormatting: MultilineTypeFormatting? = nil,
        commentTransformers: Transformer.SwiftConfiguration? = nil,
        destination: ProductDestination = .output
    ) {
        self.source = source
        self.typeName = typeName
        self.dependencySearchPaths = dependencySearchPaths
        self.showsCImportedTypes = showsCImportedTypes
        self.parsesOpaqueReturnTypes = parsesOpaqueReturnTypes
        self.cModuleNameResolution = cModuleNameResolution
        self.resolvesMovedTypeModules = resolvesMovedTypeModules
        self.fieldOffsetComments = fieldOffsetComments
        self.emitsMemberAddresses = emitsMemberAddresses
        self.emitsVTableOffsets = emitsVTableOffsets
        self.emitsTypeLayout = emitsTypeLayout
        self.emitsEnumLayout = emitsEnumLayout
        self.emitsExportStatus = emitsExportStatus
        self.emitsAccessLevels = emitsAccessLevels
        self.emitsPrivateDeclarationSourceFiles = emitsPrivateDeclarationSourceFiles
        self.printsExportedDeclarationsOnly = printsExportedDeclarationsOnly
        self.memberSortOrder = memberSortOrder
        self.infersObjCOverridesFromSelectorNames = infersObjCOverridesFromSelectorNames
        self.usesModuleSelectors = usesModuleSelectors
        self.usesExistentialAny = usesExistentialAny
        self.cImportedTypeNameSpelling = cImportedTypeNameSpelling
        self.expandsMacros = expandsMacros
        self.protocolRequirementPlacement = protocolRequirementPlacement
        self.emitsHeader = emitsHeader
        self.multilineTypeFormatting = multilineTypeFormatting
        self.commentTransformers = commentTransformers
        self.destination = destination
    }

    public func run(output: some SwiftSectionOutput, environment: SwiftSectionEnvironment) async throws {
        try await withAccessorThunkResolver(searchPaths: dependencySearchPaths) {
            try await buildInterface(output: output, environment: environment)
        }
    }

    private func buildInterface(output: some SwiftSectionOutput, environment: SwiftSectionEnvironment) async throws {
        let machOFile = try source.load()

        var printConfiguration = SwiftDeclarationPrintConfiguration(
            printStrippedSymbolicItem: true,
            printFieldOffset: fieldOffsetComments != .none,
            printExpandedFieldOffsets: fieldOffsetComments == .expanded,
            printMemberAddress: emitsMemberAddresses,
            printVTableOffset: emitsVTableOffsets,
            printExportStatus: emitsExportStatus,
            printAccessLevel: emitsAccessLevels,
            printExportedDeclarationsOnly: printsExportedDeclarationsOnly,
            memberSortOrder: memberSortOrder,
            printTypeLayout: emitsTypeLayout,
            printEnumLayout: emitsEnumLayout
        )
        // Without a configuration the transformer slots stay empty, keeping
        // the built-in rendering byte-for-byte identical.
        if let commentTransformers {
            printConfiguration.applyTransformersEnablingCommentKinds(commentTransformers)
        }
        printConfiguration.staticLayoutDependencyResolution = dependencySearchPaths.staticLayoutDependencyResolution
        // The index records the name-only ObjC tie either way; this decides
        // whether it prints as `@objc override`.
        printConfiguration.infersObjCOverridesFromSelectorNames = infersObjCOverridesFromSelectorNames
        printConfiguration.usesModuleSelectors = usesModuleSelectors
        printConfiguration.usesExistentialAny = usesExistentialAny
        printConfiguration.cImportedTypeNameSpelling = cImportedTypeNameSpelling
        printConfiguration.expandsMacros = expandsMacros
        printConfiguration.protocolRequirementPlacement = protocolRequirementPlacement

        var configuration = SwiftInterfaceBuilderConfiguration(
            indexConfiguration: .init(
                showCImportedTypes: showsCImportedTypes,
                dependencySearchPaths: dependencySearchPaths.indexingSearchPaths
            ),
            printConfiguration: printConfiguration
        )

        if emitsHeader {
            // The header's dispatch-thunk count triggers the symbol-index
            // build (which `prepare()` below then reuses), so progress is
            // announced BEFORE it — otherwise nothing is heard for the whole
            // index build.
            output.reportProgress("Preparing to build Swift interface...")
            configuration.interfaceHeaderInfo = InterfaceHeaderInfo(
                machO: machOFile,
                generatorName: environment.generator.name,
                generatorVersion: environment.generator.version,
                explainsAccessLevels: emitsAccessLevels
            )
        }

        let builder = try SwiftInterfaceBuilder(
            configuration: configuration,
            eventHandlers: output.indexEventHandlers(forInputLabeled: nil),
            in: machOFile
        )

        if parsesOpaqueReturnTypes {
            builder.addExtraDataProvider(SwiftInterfaceBuilderOpaqueTypeProvider(machO: machOFile))
        }

        let cImportedSupplementaryAPINotesPaths: [String]? = if case .enabled(let supplementaryAPINotesPaths) = cModuleNameResolution {
            supplementaryAPINotesPaths
        } else {
            nil
        }
        if cImportedSupplementaryAPINotesPaths != nil || resolvesMovedTypeModules {
            addTypeNameProvider(to: builder, machOFile: machOFile, cImportedSupplementaryAPINotesPaths: cImportedSupplementaryAPINotesPaths, output: output)
        }

        if !emitsHeader {
            output.reportProgress("Preparing to build Swift interface...")
        }

        try await builder.prepare()

        // Before the search for source files, which can take minutes.
        let selection: EntrySelection? = if let typeName {
            try await EntrySelection(ofTypeNamed: typeName, in: builder, output: output)
        } else {
            nil
        }

        if emitsPrivateDeclarationSourceFiles {
            output.reportProgress(PrivateDeclarationSourceFileRecovery.progressMessage)
            builder.printer.setPrivateDeclarationSourceFileProvider(PrivateDeclarationSourceFileRecovery.index(searchingEveryDeclarationOf: builder.indexer))
        }

        output.reportProgress("Building Swift interface...")

        let printedInterface = if let selection {
            await builder.printEntries(selection.entries, of: selection.catalog)
        } else {
            try await builder.printRoot()
        }
        let interfaceString = multilineTypeFormatting?.format(printedInterface) ?? printedInterface

        output.reportProgress("Swift interface built successfully.")
        if let typeName, Self.hasNoDeclaration(interfaceString.string) {
            output.reportWarning("warning: \(RelationshipGraphLoader.imagePath(of: machOFile).lastPathComponent) has nothing to print of \(typeName)\(printsExportedDeclarationsOnly ? " that is exported" : "")")
        }

        switch destination {
        case .file(let path):
            output.reportProgress("Writing Swift interface to \(path)...")
            try interfaceString.string.write(to: URL(fileURLWithPath: path), atomically: true, encoding: .utf8)
        case .output:
            output.write(.declarations(interfaceString))
        }
    }

    /// Whether `interface` is empty, or the header alone.
    private static func hasNoDeclaration(_ interface: String) -> Bool {
        interface.split(separator: "\n").allSatisfy { $0.hasPrefix("//") }
    }

    /// Attaches the SDK type-name provider: `__C` resolution when
    /// `cImportedSupplementaryAPINotesPaths` is non-nil, moved-type
    /// resolution when `resolvesMovedTypeModules` is set — one provider and
    /// one SDK database for both.
    private func addTypeNameProvider(
        to builder: SwiftInterfaceBuilder<MachOFile>,
        machOFile: MachOFile,
        cImportedSupplementaryAPINotesPaths: [String]?,
        output: some SwiftSectionOutput
    ) {
        let flagNames = [
            cImportedSupplementaryAPINotesPaths != nil ? "--resolve-c-module-names" : nil,
            resolvesMovedTypeModules ? "--resolve-moved-type-modules" : nil,
        ].compactMap(\.self).joined(separator: " and ")
        #if os(macOS)
        guard #available(macOS 13.0, *) else {
            output.reportWarning("warning: \(flagNames) requires macOS 13 or later")
            return
        }
        var resolutions: SDKTypeNameResolutions = []
        if cImportedSupplementaryAPINotesPaths != nil {
            resolutions.insert(.cImportedModules)
        }
        if resolvesMovedTypeModules {
            resolutions.insert(.movedTypeModules)
        }
        let supplementaryAPINotesPaths = cImportedSupplementaryAPINotesPaths ?? []
        // Only `__C` resolution reads the dependency images; moved types come
        // from the SDK alone.
        let providerDependencies = SwiftInterfaceBuilderDependencies(
            machO: machOFile,
            searchPaths: cImportedSupplementaryAPINotesPaths != nil ? [.systemDyldSharedCache] : [],
            eventHandlers: output.indexEventHandlers(forInputLabeled: nil)
        )
        if cImportedSupplementaryAPINotesPaths != nil {
            // Dependency resolution against the HOST dyld cache matches
            // install names exactly, then bare names; a non-macOS binary's
            // paths mostly miss both, which silently guts the SDK-interface
            // source. Said aloud, misses named, instead of degrading quietly.
            if providerDependencies.dependencies.isEmpty {
                output.reportWarning("warning: --resolve-c-module-names resolved no dependency images against this host (non-macOS binary?); attribution will be limited to SDK APINotes and supplementary files")
            } else if !providerDependencies.unresolvedLoadNames.isEmpty {
                output.reportWarning("warning: --resolve-c-module-names could not resolve \(providerDependencies.unresolvedLoadNames.count) dependency image(s) against this host; their types will not be attributed: \(providerDependencies.unresolvedLoadNames.joined(separator: ", "))")
            }
        }
        // A bad supplementary path is otherwise only os_log'd by the library
        // floor; a mistyped path or a broken YAML deserves the same warning
        // the other degradations get. (Files inside a directory argument stay
        // on the library's skip-and-log contract.)
        for supplementaryAPINotesPath in supplementaryAPINotesPaths {
            var pathIsDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: supplementaryAPINotesPath, isDirectory: &pathIsDirectory) else {
                output.reportWarning("warning: --supplementary-apinotes path does not exist: \(supplementaryAPINotesPath)")
                continue
            }
            if !pathIsDirectory.boolValue {
                do {
                    _ = try APINotesFile(path: supplementaryAPINotesPath)
                } catch {
                    output.reportWarning("warning: --supplementary-apinotes file failed to parse and will be skipped: \(supplementaryAPINotesPath): \(error)")
                }
            }
        }
        let supplementaryAPINotesURLs = supplementaryAPINotesPaths.map { URL(fileURLWithPath: $0) }
        if let typeNameProvider = SwiftInterfaceBuilderTypeNameProvider(machO: machOFile, dependencies: providerDependencies, resolutions: resolutions, supplementaryAPINotesURLs: supplementaryAPINotesURLs) {
            builder.addExtraDataProvider(typeNameProvider)
        } else {
            output.reportWarning("warning: \(flagNames) ignored: the binary carries no build-version command mapping to a known SDK platform")
        }
        #else
        output.reportWarning("warning: \(flagNames) is only available on macOS")
        #endif
    }
}

extension InterfaceRequest {
    /// What the image's Swift side has about the types of one name.
    private struct EntrySelection {
        let entries: [SwiftInterfaceEntry]
        let catalog: SwiftInterfaceEntryCatalog<MachOFile>

        /// - Parameter builder: Prepared.
        init(ofTypeNamed typeName: String, in builder: SwiftInterfaceBuilder<MachOFile>, output: some SwiftSectionOutput) async throws {
            let lookup = try await ImageTypeLookup(preparedIndexer: builder.indexer, output: output)
            let foundTypes = try lookup.types(named: typeName)
            entries = foundTypes.flatMap(\.entries)
            catalog = lookup.catalog
            guard !entries.isEmpty else {
                throw InterfaceRequestError.noSwiftDeclaration(
                    typeName: typeName,
                    imagePath: lookup.imagePath,
                    objcDeclarationNames: foundTypes.flatMap(\.objcDeclarations).map(\.name)
                )
            }
        }
    }
}
