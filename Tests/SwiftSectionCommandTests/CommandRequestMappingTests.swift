import Foundation
import Testing
import ArgumentParser
import MachOFoundation
import SwiftSectionKit
@testable import swift_section
import SwiftOutputTransformer
import Demangling
import SwiftPrinting

/// The wrapper's one job besides wording and streams: turning flags into the
/// library request. A flag that stops reaching its field produces a
/// plausible-looking but wrong product, so each mapping is pinned from the
/// parsed command to the request it makes.
@Suite
struct CommandRequestMappingTests {
    // MARK: - Input options

    @Test("A path alone is a file, with the architecture for a fat binary's slice")
    func fileInput() throws {
        let request = try DumpCommand.parse(["/tmp/Sample", "-a", "arm64e"]).makeRequest()
        #expect(request.source == .file(path: "/tmp/Sample", architecture: .arm64e))
    }

    @Test("--dyld-shared-cache extracts the named image from the cache at the path")
    func cacheInput() throws {
        let request = try DumpCommand.parse(["/tmp/dyld_shared_cache_arm64e", "--dyld-shared-cache", "-n", "SwiftUICore"]).makeRequest()
        #expect(request.source == .dyldSharedCache(cachePath: "/tmp/dyld_shared_cache_arm64e", image: .name("SwiftUICore")))
    }

    @Test("--uses-system-dyld-shared-cache needs no path")
    func systemCacheInput() throws {
        let request = try InterfaceCommand.parse(["--uses-system-dyld-shared-cache", "-p", "/usr/lib/libobjc.A.dylib"]).makeRequest()
        #expect(request.source == .systemDyldSharedCache(image: .path("/usr/lib/libobjc.A.dylib")))
    }

    /// These combinations have no `MachOSource`; they keep the wording the
    /// command line has always printed for them.
    @Test("Input combinations a source cannot express keep their historical errors", arguments: [
        (["--dyld-shared-cache", "-n", "Foundation"], "The filePath is required"),
        (["/tmp/cache", "--dyld-shared-cache", "-n", "Foundation", "-p", "/usr/lib/libobjc.A.dylib"], "Both cacheImageName and cacheImagePath are provided"),
        (["/tmp/cache", "--dyld-shared-cache"], "Either cacheImageName or cacheImagePath must be provided"),
        ([], "The filePath is required"),
    ])
    func impossibleInputCombinations(arguments: [String], messagePrefix: String) throws {
        let command = try DumpCommand.parse(arguments)
        #expect(performing: { _ = try command.makeRequest() }, throws: { error in
            (error as? SwiftSectionCommandError)?.errorDescription?.hasPrefix(messagePrefix) == true
        })
    }

    @Test("--dependency-search-path is classified into search paths")
    func dependencySearchPaths() throws {
        let directoryPath = FileManager.default.temporaryDirectory.path
        let request = try DumpCommand.parse(["/tmp/Sample", "--dependency-search-path", directoryPath]).makeRequest()
        #expect(request.dependencySearchPaths == [DependencySearchPath(classifyingPath: directoryPath)])
    }

    // MARK: - dump

    @Test("dump defaults: every section, section order, no comments, to the output")
    func dumpDefaults() throws {
        let request = try DumpCommand.parse(["/tmp/Sample"]).makeRequest()
        #expect(request == DumpRequest(source: .file(path: "/tmp/Sample", architecture: nil)))
    }

    @Test("dump flags reach their fields")
    func dumpFlags() throws {
        let request = try DumpCommand.parse([
            "/tmp/Sample",
            "--sections", "protocols", "types",
            "--preferred-binary-order",
            "--emit-expanded-field-offsets",
            "--emit-member-addresses", "--emit-vtable-offsets", "--emit-pwt-addresses",
            "--emit-type-layout", "--emit-enum-layout", "--emit-export-status", "--emit-header",
            "--emit-private-source-files",
            "--output-path", "out.txt",
        ]).makeRequest()
        #expect(request.sections == .only([.protocols, .types]))
        #expect(request.ordering == .binaryOrder)
        #expect(request.fieldOffsetComments == .expanded)
        #expect(request.emitsMemberAddresses)
        #expect(request.emitsVTableOffsets)
        #expect(request.emitsProtocolWitnessTableAddresses)
        #expect(request.emitsTypeLayout)
        #expect(request.emitsEnumLayout)
        #expect(request.emitsExportStatus)
        #expect(request.emitsPrivateDeclarationSourceFiles)
        #expect(request.emitsHeader)
        #expect(request.destination == .file(path: "out.txt"))
    }

    @Test("--enable-module-selectors reaches the demangle options, off by default")
    func dumpModuleSelectors() throws {
        var expectedOptions = try DumpCommand.parse(["/tmp/Sample"]).makeRequest().demangleOptions
        #expect(expectedOptions.contains(.useModuleSelectors) == false)
        expectedOptions.insert(.useModuleSelectors)
        let request = try DumpCommand.parse(["/tmp/Sample", "--enable-module-selectors"]).makeRequest()
        #expect(request.demangleOptions == expectedOptions)
    }

    @Test("the dump spells existentials with any under every preset unless --disable-existential-any")
    func dumpExistentialAny() throws {
        let defaultRequest = try DumpCommand.parse(["/tmp/Sample"]).makeRequest()
        #expect(defaultRequest.demangleOptions.contains(.useExistentialAny))
        // The library's own default is what the CLI prints by default.
        #expect(DumpRequest(source: defaultRequest.source).demangleOptions == defaultRequest.demangleOptions)
        for preset in ["default", "simplified", "interface"] {
            let presetRequest = try DumpCommand.parse(["/tmp/Sample", "--demangle-options", preset]).makeRequest()
            #expect(presetRequest.demangleOptions.contains(.useExistentialAny), "\(preset)")
        }
        var expectedOptions = defaultRequest.demangleOptions
        expectedOptions.remove(.useExistentialAny)
        let request = try DumpCommand.parse(["/tmp/Sample", "--disable-existential-any"]).makeRequest()
        #expect(request.demangleOptions == expectedOptions)
    }

    @Test("--emit-field-offsets alone is the flat form")
    func dumpFlatFieldOffsets() throws {
        #expect(try DumpCommand.parse(["/tmp/Sample", "--emit-field-offsets"]).makeRequest().fieldOffsetComments == .flat)
    }

    @Test("A comment template reaches the request as a configuration")
    func dumpCommentTemplates() throws {
        let request = try DumpCommand.parse(["/tmp/Sample", "--member-address-template", "${offset}"]).makeRequest()
        #expect(request.commentTransformers?.swiftMemberAddress.isEnabled == true)
        #expect(request.commentTransformers?.swiftMemberAddress.template == "${offset}")
    }

    // MARK: - interface

    @Test("interface flags reach their fields")
    func interfaceFlags() throws {
        let request = try InterfaceCommand.parse([
            "/tmp/Sample",
            "--show-c-imported-types", "--parse-opaque-return-type",
            "--resolve-c-module-names", "--supplementary-apinotes", "/tmp/Extra.apinotes",
            "--emit-offset-comments", "--sort-members-by-offset", "--exported-only",
            "--infer-objc-overrides", "--module-selectors", "--requirements-on-associated-types", "--emit-header",
            "--emit-private-source-files", "--expand-macros",
        ]).makeRequest()
        #expect(request.showsCImportedTypes)
        #expect(request.parsesOpaqueReturnTypes)
        #expect(request.cModuleNameResolution == .enabled(supplementaryAPINotesPaths: ["/tmp/Extra.apinotes"]))
        #expect(request.fieldOffsetComments == .flat)
        #expect(request.memberSortOrder == .byOffset)
        #expect(request.printsExportedDeclarationsOnly)
        #expect(request.infersObjCOverridesFromSelectorNames)
        #expect(request.usesModuleSelectors)
        #expect(request.protocolRequirementPlacement == .associatedTypes)
        #expect(request.emitsHeader)
        #expect(request.emitsPrivateDeclarationSourceFiles)
        #expect(request.expandsMacros)
    }

    @Test("interface resolves moved Swift types' modules only with --resolve-moved-type-modules")
    func resolveMovedTypeModulesFlagMapsOntoTheRequest() throws {
        let defaultRequest = try InterfaceCommand.parse(["/tmp/Sample"]).makeRequest()
        #expect(defaultRequest.resolvesMovedTypeModules == false)
        #expect(InterfaceRequest(source: defaultRequest.source).resolvesMovedTypeModules == false)
        let request = try InterfaceCommand.parse(["/tmp/Sample", "--resolve-moved-type-modules"]).makeRequest()
        #expect(request.resolvesMovedTypeModules)
        #expect(request.cModuleNameResolution == .disabled)
    }

    @Test("--resolve-c-module-names and --resolve-moved-type-modules combine")
    func bothResolutionFlagsCombine() throws {
        let request = try InterfaceCommand.parse(["/tmp/Sample", "--resolve-c-module-names", "--resolve-moved-type-modules"]).makeRequest()
        #expect(request.resolvesMovedTypeModules)
        #expect(request.cModuleNameResolution == .enabled(supplementaryAPINotesPaths: []))
    }

    @Test("interface prints without module selectors unless asked")
    func interfaceModuleSelectorsDefaultOff() throws {
        #expect(try InterfaceCommand.parse(["/tmp/Sample"]).makeRequest().usesModuleSelectors == false)
    }

    @Test("interface spells existentials with any unless --no-existential-any")
    func interfaceExistentialAny() throws {
        let defaultRequest = try InterfaceCommand.parse(["/tmp/Sample"]).makeRequest()
        #expect(defaultRequest.usesExistentialAny)
        #expect(InterfaceRequest(source: defaultRequest.source).usesExistentialAny)
        #expect(try InterfaceCommand.parse(["/tmp/Sample", "--no-existential-any"]).makeRequest().usesExistentialAny == false)
    }

    @Test("interface spells C-imported types by their Swift names unless --c-imported-type-name-spelling c-name")
    func interfaceCImportedTypeNameSpelling() throws {
        let defaultRequest = try InterfaceCommand.parse(["/tmp/Sample"]).makeRequest()
        #expect(defaultRequest.cImportedTypeNameSpelling == .swiftName)
        #expect(InterfaceRequest(source: defaultRequest.source).cImportedTypeNameSpelling == .swiftName)
        #expect(try InterfaceCommand.parse(["/tmp/Sample", "--c-imported-type-name-spelling", "c-name"]).makeRequest().cImportedTypeNameSpelling == .cName)
        #expect(try InterfaceCommand.parse(["/tmp/Sample", "--c-imported-type-name-spelling", "swift-name"]).makeRequest().cImportedTypeNameSpelling == .swiftName)
        #expect(throws: (any Error).self) { try InterfaceCommand.parse(["/tmp/Sample", "--c-imported-type-name-spelling", "cName"]) }
    }

    @Test("interface folds what an attached macro generated unless --expand-macros")
    func interfaceExpandMacros() throws {
        let defaultRequest = try InterfaceCommand.parse(["/tmp/Sample"]).makeRequest()
        #expect(defaultRequest.expandsMacros == false)
        #expect(InterfaceRequest(source: defaultRequest.source).expandsMacros == false)
        #expect(try InterfaceCommand.parse(["/tmp/Sample", "--expand-macros"]).makeRequest().expandsMacros)
    }

    @Test("interface keeps protocol requirements in the protocol's where clause unless asked")
    func interfaceRequirementPlacementDefault() throws {
        #expect(try InterfaceCommand.parse(["/tmp/Sample"]).makeRequest().protocolRequirementPlacement == .protocolWhereClause)
    }

    @Test("--emit-expanded-field-offsets implies the offset comments")
    func interfaceExpandedFieldOffsets() throws {
        #expect(try InterfaceCommand.parse(["/tmp/Sample", "--emit-expanded-field-offsets"]).makeRequest().fieldOffsetComments == .expanded)
    }

    // MARK: - snapshot / diff / evolution

    @Test("snapshot without a path is a usage error")
    func snapshotRequiresAPath() throws {
        let command = try SnapshotCommand.parse([])
        #expect(throws: ValidationError.self) { try command.makeRequest() }
    }

    @Test("snapshot with --dyld-shared-cache extracts the named image from each binary input")
    func snapshotCacheInput() throws {
        let request = try SnapshotCommand.parse(["/tmp/cache", "--dyld-shared-cache", "-p", "/usr/lib/libobjc.A.dylib", "--label", "26.0"]).makeRequest()
        #expect(request == ABISnapshotRequest(
            source: .path("/tmp/cache"),
            binaryLoading: BinaryLoadingOptions(dyldSharedCacheImage: .path("/usr/lib/libobjc.A.dylib")),
            label: "26.0"
        ))
    }

    @Test("diff's output flags become one report", arguments: [
        ([String](), ABIDiffRequest.Report.changeList),
        (["--summary-only"], .summary),
        (["--json"], .json),
        (["--interface"], .annotatedInterface(format: .inline, includesBreakingChangeVerdict: false)),
        (["--interface", "--format", "unified", "--fail-on-breaking"], .annotatedInterface(format: .unified, includesBreakingChangeVerdict: true)),
        (["--interface", "--format", "markdown"], .annotatedInterface(format: .markdownFenced, includesBreakingChangeVerdict: false)),
    ])
    func diffReport(flags: [String], expectedReport: ABIDiffRequest.Report) throws {
        #expect(try DiffCommand.parse(flags + ["old.dylib", "new.dylib"]).makeRequest().report == expectedReport)
    }

    @Test("diff over two caches extracts the same image from each")
    func diffCacheInputs() throws {
        let request = try DiffCommand.parse(["--dyld-shared-cache", "-n", "SwiftUICore", "--jobs", "1", "old", "new"]).makeRequest()
        #expect(request == ABIDiffRequest(
            old: .path("old"),
            new: .path("new"),
            binaryLoading: BinaryLoadingOptions(dyldSharedCacheImage: .name("SwiftUICore")),
            maximumConcurrentPreparations: 1
        ))
    }

    /// Empty labels are kept, so that a stray comma fails the one-label-per-
    /// input check instead of shifting every later label.
    @Test("evolution's --labels splits on commas, trims, and keeps empty labels")
    func evolutionLabels() throws {
        let request = try EvolutionCommand.parse(["--labels", " 17.0 ,,26.0", "a", "b", "c"]).makeRequest()
        #expect(request.labels == ["17.0", "", "26.0"])
        #expect(request.inputs == [.path("a"), .path("b"), .path("c")])
        #expect(request.report == .lineage)
    }

    @Test("evolution's output flags become one report", arguments: [
        ([String](), ABIEvolutionRequest.Report.lineage),
        (["--summary-only"], .summary),
        (["--json"], .json),
        (["--interface"], .annotatedInterface(availabilityAttributes: .none)),
        (["--interface", "--emit-available"], .annotatedInterface(availabilityAttributes: .inferredPlatform)),
        (["--interface", "--emit-available", "--platform", "iOS"], .annotatedInterface(availabilityAttributes: .platform("iOS"))),
    ])
    func evolutionReport(flags: [String], expectedReport: ABIEvolutionRequest.Report) throws {
        #expect(try EvolutionCommand.parse(flags + ["old.dylib", "new.dylib"]).makeRequest().report == expectedReport)
    }

    // MARK: - hierarchy

    @Test("hierarchy takes the type name, then the image, and defaults to text on the output")
    func hierarchyDefaults() throws {
        let request = try HierarchyCommand.parse(["NSButton", "--uses-system-dyld-shared-cache", "-n", "AppKit"]).makeRequest()
        #expect(request == TypeHierarchyRequest(typeName: "NSButton", source: .systemDyldSharedCache(image: .name("AppKit"))))
        #expect(!request.includesAdoptedProtocols)
    }

    @Test("hierarchy flags reach their fields")
    func hierarchyFlags() throws {
        let directoryPath = FileManager.default.temporaryDirectory.path
        let request = try HierarchyCommand.parse([
            "SwiftUI.View", "/tmp/Sample", "-a", "arm64e", "--dependency-search-path", directoryPath,
            "--protocols", "--json", "--output-path", "out.json",
        ]).makeRequest()
        #expect(request == TypeHierarchyRequest(
            typeName: "SwiftUI.View",
            source: .file(path: "/tmp/Sample", architecture: .arm64e),
            dependencySearchPaths: [DependencySearchPath(classifyingPath: directoryPath)],
            includesAdoptedProtocols: true,
            report: .json,
            destination: .file(path: "out.json")
        ))
    }

    @Test("hierarchy without a type name is a usage error, without an image the usual one")
    func hierarchyRequiredArguments() throws {
        #expect(throws: (any Error).self) { try HierarchyCommand.parse([]) }
        let command = try HierarchyCommand.parse(["NSButton"])
        #expect(performing: { _ = try command.makeRequest() }, throws: { error in
            (error as? SwiftSectionCommandError)?.errorDescription?.hasPrefix("The filePath is required") == true
        })
    }

    @Test("hierarchy rejects a search path that does not exist")
    func hierarchyMissingSearchPath() throws {
        #expect(throws: (any Error).self) {
            try HierarchyCommand.parse(["NSButton", "/tmp/Sample", "--dependency-search-path", "/nonexistent/\(UUID().uuidString)"])
        }
    }

    // MARK: - members

    @Test("members takes the type name, then the image, and lists every member as text")
    func membersDefaults() throws {
        let request = try MembersCommand.parse(["NSView", "--uses-system-dyld-shared-cache", "-n", "AppKit"]).makeRequest()
        #expect(request == MembersRequest(typeName: "NSView", source: .systemDyldSharedCache(image: .name("AppKit"))))
        #expect(request.memberName == nil && request.report == .text)
    }

    @Test("members flags reach their fields")
    func membersFlags() throws {
        let request = try MembersCommand.parse([
            "SwiftUI.View", "/tmp/Sample", "-a", "arm64e", "--member", "frame", "--json", "--output-path", "out.json",
        ]).makeRequest()
        #expect(request == MembersRequest(
            typeName: "SwiftUI.View",
            source: .file(path: "/tmp/Sample", architecture: .arm64e),
            memberName: "frame",
            report: .json,
            destination: .file(path: "out.json")
        ))
    }

    @Test("interface prints the whole image unless --type names a type")
    func interfaceTypeName() throws {
        #expect(try InterfaceCommand.parse(["/tmp/Sample"]).makeRequest().typeName == nil)
        #expect(try InterfaceCommand.parse(["/tmp/Sample", "--type", "NSHostingView"]).makeRequest().typeName == "NSHostingView")
    }

    // MARK: - relationships

    @Test("relationships takes the type name, then the image, and searches that image alone")
    func relationshipsDefaults() throws {
        let request = try RelationshipsCommand.parse(["NSView", "--uses-system-dyld-shared-cache", "-n", "AppKit"]).makeRequest()
        #expect(request == TypeRelationshipsRequest(typeName: "NSView", source: .systemDyldSharedCache(image: .name("AppKit"))))
        #expect(request.searchScope == .images(additional: []))
        #expect(!request.isRecursive)
    }

    @Test("relationships flags reach their fields, --architecture the files to search as well")
    func relationshipsFlags() throws {
        let request = try RelationshipsCommand.parse([
            "SwiftUI.View", "/tmp/Sample", "-a", "arm64e", "--search-image", "./Kit", "--search-image", "/tmp/Other",
            "--recursive", "--json", "--output-path", "out.json",
        ]).makeRequest()
        #expect(request == TypeRelationshipsRequest(
            typeName: "SwiftUI.View",
            source: .file(path: "/tmp/Sample", architecture: .arm64e),
            searchScope: .images(additional: [.file(path: "./Kit", architecture: .arm64e), .file(path: "/tmp/Other", architecture: .arm64e)]),
            isRecursive: true,
            report: .json,
            destination: .file(path: "out.json")
        ))
    }

    @Test("--search-image without a slash names an image of the cache searched")
    func relationshipsSearchImageNames() throws {
        let systemCacheRequest = try RelationshipsCommand.parse([
            "NSView", "--uses-system-dyld-shared-cache", "-n", "AppKit", "--search-image", "SwiftUI", "--search-image", "/usr/lib/libobjc.A.dylib",
        ]).makeRequest()
        #expect(systemCacheRequest.searchScope == .images(additional: [
            .systemDyldSharedCache(image: .name("SwiftUI")),
            .file(path: "/usr/lib/libobjc.A.dylib", architecture: nil),
        ]))

        let cacheFileRequest = try RelationshipsCommand.parse([
            "NSView", "/tmp/dyld_shared_cache_arm64e", "--dyld-shared-cache", "-n", "AppKit", "--search-image", "SwiftUI",
        ]).makeRequest()
        #expect(cacheFileRequest.searchScope == .images(additional: [
            .dyldSharedCache(cachePath: "/tmp/dyld_shared_cache_arm64e", image: .name("SwiftUI")),
        ]))
    }

    @Test("--search-image by name beside a file is a usage error that says to pass a path")
    func relationshipsSearchImageNameBesideAFile() {
        #expect(performing: { try RelationshipsCommand.parse(["NSView", "/tmp/Sample", "--search-image", "Kit"]) }, throws: { error in
            RelationshipsCommand.exitCode(for: error) == .validationFailure
                && RelationshipsCommand.message(for: error).contains("--search-image Kit")
                && RelationshipsCommand.message(for: error).contains("./Kit")
        })
    }

    @Test("--search-entire-cache searches the cache the image comes from, or a file and the system's")
    func relationshipsSearchEntireCache() throws {
        for arguments in [
            ["NSView", "--uses-system-dyld-shared-cache", "-n", "AppKit", "--search-entire-cache"],
            ["NSView", "/tmp/dyld_shared_cache_arm64e", "--dyld-shared-cache", "-n", "AppKit", "--search-entire-cache"],
            ["NSView", "/tmp/Sample", "--search-entire-cache"],
        ] {
            #expect(try RelationshipsCommand.parse(arguments).makeRequest().searchScope == .entireDyldSharedCache)
        }
    }

    @Test("--search-image beside --search-entire-cache is a usage error that says what each searches", arguments: ["SwiftUI", "/tmp/Kit"])
    func relationshipsSearchImageBesideTheEntireCache(searchImage: String) {
        let arguments = ["NSView", "--uses-system-dyld-shared-cache", "-n", "AppKit", "--search-entire-cache", "--search-image", searchImage]
        #expect(performing: { try RelationshipsCommand.parse(arguments) }, throws: { error in
            RelationshipsCommand.exitCode(for: error) == .validationFailure
                && RelationshipsCommand.message(for: error).contains("--search-image cannot be used with --search-entire-cache: one adds single images")
        })
    }

    @Test("relationships without a type name is a usage error, without an image the usual one")
    func relationshipsRequiredArguments() throws {
        #expect(throws: (any Error).self) { try RelationshipsCommand.parse([]) }
        let command = try RelationshipsCommand.parse(["NSView", "--search-image", "Kit"])
        #expect(performing: { _ = try command.makeRequest() }, throws: { error in
            (error as? SwiftSectionCommandError)?.errorDescription?.hasPrefix("The filePath is required") == true
        })
    }

    /// It reads no dependency, so the option would be accepted and do nothing.
    @Test("relationships has no --dependency-search-path")
    func relationshipsHasNoDependencySearchPath() {
        #expect(throws: (any Error).self) {
            try RelationshipsCommand.parse(["NSView", "/tmp/Sample", "--dependency-search-path", FileManager.default.temporaryDirectory.path])
        }
    }

    // MARK: - objc

    @Test("objc dump passes the image description the caller typed")
    func objcDumpImageDescription() throws {
        let request = try ObjCDumpCommand.parse(["/tmp/cache", "--dyld-shared-cache", "-n", "AppKit", "--sections", "classes,protocols", "--verbose"]).makeRequest()
        #expect(request.source == .dyldSharedCache(cachePath: "/tmp/cache", image: .name("AppKit")))
        #expect(request.imageDescription == "AppKit")
        #expect(request.kinds == [.classes, .protocols])
        #expect(request.reportsIndexingProgress)
    }

    @Test("objc diff's output flags become one report", arguments: [
        ([String](), ObjCAPIDiffRequest.Report.changeList),
        (["--summary-only"], .summary),
        (["--json"], .json),
    ])
    func objcDiffReport(flags: [String], expectedReport: ObjCAPIDiffRequest.Report) throws {
        #expect(try ObjCDiffCommand.parse(flags + ["old.dylib", "new.dylib"]).makeRequest().report == expectedReport)
    }

    @Test("objc evolution splits --labels the way evolution does")
    func objcEvolutionLabels() throws {
        let request = try ObjCEvolutionCommand.parse(["--labels", "a, b", "--json", "one", "two"]).makeRequest()
        #expect(request.labels == ["a", "b"])
        #expect(request.report == .json)
    }

    @Test("objc evolution's output flags become one report", arguments: [
        ([String](), ObjCAPIEvolutionRequest.Report.lineage),
        (["--summary-only"], .summary),
        (["--json"], .json),
        (["--interface"], .annotatedInterface(availabilityAttributes: .none)),
        (["--interface", "--emit-available"], .annotatedInterface(availabilityAttributes: .inferredPlatform)),
        (["--interface", "--emit-available", "--platform", "ios"], .annotatedInterface(availabilityAttributes: .platform("ios"))),
    ])
    func objcEvolutionReport(flags: [String], expectedReport: ObjCAPIEvolutionRequest.Report) throws {
        #expect(try ObjCEvolutionCommand.parse(flags + ["old.dylib", "new.dylib"]).makeRequest().report == expectedReport)
    }
}
