import Foundation
import ArgumentParser
import SwiftSectionKit
import SwiftPrinting

struct InterfaceCommand: AsyncParsableCommand {
    static let configuration: CommandConfiguration = .init(
        commandName: "interface",
        abstract: "Generate Swift interface from a Mach-O file."
    )

    @OptionGroup
    var machOOptions: MachOOptionGroup

    @OptionGroup
    var objcMemberOptions: ObjCMemberOptionGroup

    @OptionGroup(title: "Comment Templates")
    var transformerOptions: TransformerOptionGroup

    @OptionGroup(title: "Long Types")
    var multilineTypeOptions: MultilineTypeOptionGroup

    @Option(name: .shortAndLong, help: "The output path for the dump. If not specified, the output will be printed to the console.", completion: .file())
    var outputPath: String?

    @Option(name: .customLong("type"), help: "Print only what the image declares of this type or protocol: its declaration, then the image's extensions and conformances of it, without the imports and the image's globals. Takes a type's own name (NSHostingView), its qualified name (SwiftUI.NSHostingView), an Objective-C runtime name (NSView) or a mangled name; every type it names is printed. Of another image's type, only the extensions this image adds. The whole image is indexed either way.")
    var typeName: String?

    @Flag(help: "Show imported C types in the generated Swift interface.")
    var showCImportedTypes: Bool = false

    @Flag(help: "Parse opaque return value, this option is an experimental feature and may result in parsing errors for complex return types.")
    var parseOpaqueReturnType: Bool = false

    @Flag(help: "Resolve __C/__ObjC type module names to their real modules (__C.NSString -> Foundation.NSString) by indexing the SDK modules the binary links, its APINotes, its dependencies' ObjC metadata, and, for a CF class the binary's own metadata names, the image among the binary and its dependencies that exports its GetTypeID function (a private CF type: __C.CGSVGDocumentRef -> CoreSVG.CGSVGDocument). Requires Xcode; the first run per SDK generates module interfaces through sourcekitd and caches the extraction.")
    var resolveCModuleNames: Bool = false

    @Flag(help: "Print a Swift type the SDK moved to another module (@_originallyDefinedIn) under the module that declares it now (CoreGraphics.CGFloat -> CoreFoundation.CGFloat, SwiftUI.View -> SwiftUICore.View), when the binary was built against an SDK that had already moved it. Reads the SDK's .swiftinterface files: needs Xcode or the Command Line Tools, not sourcekitd. macOS only.")
    var resolveMovedTypeModules: Bool = false

    @Option(name: .customLong("c-imported-type-name-spelling"), help: "How imported C and Objective-C types are spelled. swift-name (the default) prints the name Swift code uses: a type the binary's own descriptors name prints under that name, renamed (__C.AGWeakAttribute -> AnyWeakAttribute) or imported under its C name (__C.AGDescriptionOption -> AGDescriptionOption), under its module when --resolve-c-module-names finds it. Any other keeps __C: a type the binary has no descriptor for, or one whose descriptor may name only the leaf of a member import (__C.NSAttributedStringKey). c-name prints every one as the binary mangles it (__C.AGWeakAttribute), declarations included, and resolves nothing. The expanded field-offset comments follow the same spelling.")
    var cImportedTypeNameSpelling: CImportedTypeNameSpelling = .swiftName

    @Option(name: .customLong("supplementary-apinotes"), help: "A supplementary .apinotes file (or a directory of them) of user-provided type mappings for frameworks with no SDK module (e.g. AttributeGraph), loaded on top of the SDK's own APINotes. Repeatable; later paths override earlier ones. Only used with --resolve-c-module-names.", completion: .file())
    var supplementaryAPINotesPaths: [String] = []

    @Flag(help: "Generate field offset and PWT offset comments, if possible")
    var emitOffsetComments: Bool = false

    @Flag(help: "Generate member address comments for each member symbol")
    var emitMemberAddresses: Bool = false

    @Flag(help: "Generate vtable offset comments for class methods, computed properties, and non-final stored properties' accessors")
    var emitVtableOffsets: Bool = false

    @Flag(help: "Expand nested struct fields with their absolute offsets (implies --emit-offset-comments)")
    var emitExpandedFieldOffsets: Bool = false

    @Flag(help: "Generate type layout (size/stride/alignment) comments, computed statically via SwiftLayout")
    var emitTypeLayout: Bool = false

    @Flag(help: "Generate enum layout (strategy/per-case/spare-bit) comments, computed statically via SwiftLayout")
    var emitEnumLayout: Bool = false

    @Flag(help: "Sort members by binary layout offset instead of grouping by category")
    var sortMembersByOffset: Bool = false

    @Flag(help: "Emit a leading header comment block (generator, image path, UUID, architecture, library-evolution detection, unrecoverable-facts notes)")
    var emitHeader: Bool = false

    @Flag(help: "Annotate members none of whose symbols have an export-trie entry with a `not exported` comment")
    var emitExportStatus: Bool = false

    @Flag(help: "Write the access level recovered for each declaration in front of it (public, internal or fileprivate), or in a comment where no keyword can: the binary tells only that it is not public or that a property's setter is not, the private or local declaration around it limits it, or nothing tells (`access: unknown`). A declaration without either takes no level, as a protocol requirement, an enum case or an extension; it is not `internal`. `public` is an upper bound: package, @usableFromInline and @_spi declarations read the same, and so does every internal declaration of a module built with -enable-testing (a Debug build, by default). `internal` can also be a public function that is only compiled into its callers (@_alwaysEmitIntoClient). `fileprivate` includes private, which reads the same")
    var emitAccessLevels: Bool = false

    @Flag(help: "Comment each declaration whose name carries a private discriminator with the source file the discriminator was derived from (recovered by hashing candidate file names), or say it could not be recovered, with the discriminator. Searches every discriminator of the image once after indexing, which takes a while for a framework the size of SwiftUI")
    var emitPrivateSourceFiles: Bool = false

    @Flag(name: .customLong("exported-only"), help: "Print only the declarations the image exports: types and protocols whose descriptor symbol has an export-trie entry, extensions targeting them, and members with at least one exported symbol (dispatch-thunk and other derived forms included). A private or local declaration with no symbol to judge by (a Swift-declared `@objc` protocol, a type in an image without local symbols) is dropped too. `override` / `@objc` members and anything else without export evidence are kept.")
    var exportedOnly: Bool = false

    @Flag(name: .customLong("module-selectors"), help: "Qualify names with SE-0491 module selectors (Swift::Int instead of Swift.Int), the way the Swift 6.4 compiler writes a .swiftinterface. Every type level carries the module that declared it (Swift::Duration.Foundation::TimeFormatStyle).")
    var moduleSelectors: Bool = false

    @Flag(name: .customLong("existential-any"), inversion: .prefixedNo, help: "Spell existential types with the any keyword (any P, (any P)?, any P.Type, (any P).Type), the way the compiler writes a .swiftinterface; a lone Any or AnyObject stays bare. On by default; --no-existential-any prints them bare (P, P?, P.Type, P.Protocol).")
    var existentialAny: Bool = true

    @Flag(name: .customLong("expand-macros"), help: "Print what an attached macro generated, as the binary has it, instead of folding it into the macro attribute. A class @Observable expanded prints by default with @Observation.Observable, each tracked property as the stored var it was declared as, and a stored var the macro left alone with @Observation.ObservationIgnored; with this flag it prints the registrar, the _x storage and computed x of each tracked property, access(keyPath:), withMutation(keyPath:_:), the shouldNotifyObservers overloads and the generated Observation.Observable conformance instead.")
    var expandMacros: Bool = false

    @Flag(name: .customLong("requirements-on-associated-types"), help: "Print each protocol requirement about one of the protocol's own associated types on that associatedtype (associatedtype Element: Hashable, associatedtype Nested: Sequence where Self.Nested.Element: Hashable) instead of in the protocol's where clause, the way the compiler writes a .swiftinterface. The requirements are the same either way: the binary records the canonical requirement signature, not where the source wrote each one.")
    var requirementsOnAssociatedTypes: Bool = false

    @Option(name: .shortAndLong, help: "The color scheme for the output.")
    var colorScheme: SemanticColorScheme = .none

    /// The library request these flags describe.
    func makeRequest() throws -> InterfaceRequest {
        InterfaceRequest(
            source: try machOOptions.machOSource(),
            typeName: typeName,
            dependencySearchPaths: machOOptions.dependencySearchPathValues,
            showsCImportedTypes: showCImportedTypes,
            parsesOpaqueReturnTypes: parseOpaqueReturnType,
            cModuleNameResolution: resolveCModuleNames ? .enabled(supplementaryAPINotesPaths: supplementaryAPINotesPaths) : .disabled,
            resolvesMovedTypeModules: resolveMovedTypeModules,
            fieldOffsetComments: emitExpandedFieldOffsets ? .expanded : (emitOffsetComments ? .flat : .none),
            emitsMemberAddresses: emitMemberAddresses,
            emitsVTableOffsets: emitVtableOffsets,
            emitsTypeLayout: emitTypeLayout,
            emitsEnumLayout: emitEnumLayout,
            emitsExportStatus: emitExportStatus,
            emitsAccessLevels: emitAccessLevels,
            emitsPrivateDeclarationSourceFiles: emitPrivateSourceFiles,
            printsExportedDeclarationsOnly: exportedOnly,
            memberSortOrder: sortMembersByOffset ? .byOffset : .byCategory,
            infersObjCOverridesFromSelectorNames: objcMemberOptions.infersOverridesFromSelectorNames,
            usesModuleSelectors: moduleSelectors,
            usesExistentialAny: existentialAny,
            cImportedTypeNameSpelling: cImportedTypeNameSpelling,
            expandsMacros: expandMacros,
            protocolRequirementPlacement: requirementsOnAssociatedTypes ? .associatedTypes : .protocolWhereClause,
            emitsHeader: emitHeader,
            multilineTypeFormatting: multilineTypeOptions.multilineTypeFormatting,
            commentTransformers: try transformerOptions.buildTransformerConfiguration(),
            destination: outputPath.map { .file(path: $0) } ?? .output
        )
    }

    func run() async throws {
        let request = try makeRequest()
        // Progress lines have always gone to stdout here, mixed into the
        // product unless `-o` is given.
        let output = StandardStreamOutput(colorScheme: colorScheme, standardOutputSeverities: [.progress])
        if resolveCModuleNames, cImportedTypeNameSpelling == .cName {
            output.report(SwiftSectionDiagnostic(severity: .warning, message: "warning: --resolve-c-module-names has no effect with --c-imported-type-name-spelling c-name"))
        }
        if !resolveCModuleNames, !supplementaryAPINotesPaths.isEmpty {
            output.report(SwiftSectionDiagnostic(severity: .warning, message: "warning: --supplementary-apinotes has no effect without --resolve-c-module-names"))
        }
        do {
            try await request.run(output: output, environment: .commandLine)
        } catch {
            throw CommandLineErrorTranslation.translated(error)
        }
    }
}
