# SwiftSectionKit — everything `swift-section` does, as a library

`SwiftSectionKit` is the library behind the `swift-section` command-line tool. Every subcommand is one request type; you build the request, run it, and receive the product and the diagnostics through an output you supply. The command-line tool is a thin wrapper around it, so a request run from your own code produces exactly what the matching command line prints.

中文版：[SwiftSectionKit_zh.md](SwiftSectionKit_zh.md)

## Adding it

```swift
.product(name: "SwiftSectionKit", package: "MachOSwiftSection"),
```

Declare the products of every other module whose types you name as well — `SwiftOutputTransformer` for `Transformer.SwiftConfiguration`, `SwiftDiffing` for `ABIDiff` and `ABISnapshotDocument`, `SwiftDeclaration` for `SwiftIndexEvents.Handler`, and so on.

## Quick start

```swift
import SwiftSectionKit

final class CollectingOutput: SwiftSectionOutput, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var text = ""

    func write(_ product: SwiftSectionProduct) {
        lock.withLock {
            if case .text(let line) = product {
                text += line + "\n"
            }
        }
    }

    func report(_ diagnostic: SwiftSectionDiagnostic) {}
}

let output = CollectingOutput()
let outcome = try await ABIDiffRequest(
    old: .path("Old.framework/Old"),
    new: .path("New.framework/New"),
    report: .changeList
).run(
    output: output,
    environment: SwiftSectionEnvironment(generator: GeneratorIdentity(name: "MyTool", version: "1.0"))
)
if outcome.hasBreakingChange == true {
    // fail the build
}
```

## The requests

| Request | Command line | Returns |
|---|---|---|
| `DumpRequest` | `swift-section dump` | — |
| `InterfaceRequest` | `swift-section interface` | — |
| `ABISnapshotRequest` | `swift-section snapshot` | the `ABISnapshotDocument` |
| `ABIDiffRequest` | `swift-section diff` | `ABIDiffOutcome` (the diff, `hasBreakingChange`) |
| `ABIEvolutionRequest` | `swift-section evolution` | `ABIEvolutionOutcome` (the evolution, `hasBreakingChange`) |
| `TypeHierarchyRequest` | `swift-section hierarchy` | — |
| `TypeRelationshipsRequest` | `swift-section relationships` | — |
| `MembersRequest` | `swift-section members` | — |
| `TransformerTokensRequest`, `TransformerTemplatesRequest`, `TransformerConfigurationRequest` | `swift-section transformer tokens / templates / config` | — |
| `ObjCDumpRequest` | `swift-section objc dump` | `ObjCDumpRequest.Outcome` (what was found) |
| `ObjCInterfaceRequest` | `swift-section objc interface` | — |
| `ObjCAPISnapshotRequest`, `ObjCAPIDiffRequest`, `ObjCAPIEvolutionRequest` | `swift-section objc snapshot / diff / evolution` | the document / an outcome |

Options that exclude each other are one enum rather than several flags: an `ABIDiffRequest.Report` is a change list, a summary, JSON or an annotated interface, never two at once. Where the command line has a flag that implies another (`--emit-expanded-field-offsets` implies field offsets), the request has one value covering both (`FieldOffsetComments.expanded`).

`DumpRequest` and `InterfaceRequest` take `multilineTypeFormatting: MultilineTypeFormatting?` (`--multiline-types` and `--maximum-line-width`). With it, a type that runs past the line width — a SwiftUI view's `Body` above all — is broken over several lines at its brackets before the product is handed over: the whole interface at once, the dump one declaration at a time. `MultilineTypeFormatting` lives in `SwiftDeclarationRendering`; import that module to make one. A host that prints declarations itself formats them the same way, by calling `format(_:)` on a finished print:

```swift
import SwiftDeclarationRendering

let formatting = MultilineTypeFormatting(maximumLineWidth: 100)
let interface = formatting.format(try await printer.printTypeDefinition(definition))
```

Formatting only adds line breaks and indentation; text, semantic types, identifiers and every visibility, definition and annotation region stay as printed, and a nested definition taken out of a formatted parent reads as that definition printed and formatted on its own.

`DumpRequest` takes `witnessImplementationProviderFactory`, the seam through which a host adds, under every function-kind protocol witness, lines saying where its witness table slot or resilient record leads. The factory receives the request's `MachOSource` and the loaded `MachOFile` and is called once, before the first declaration prints; the provider it returns is asked once per witness, so it should have read the whole image by then. This package ships no factory and the command line sets none; with none, no slot is read and the dump is unchanged. A factory that throws leaves a warning and a dump without witness lines, except that a `CancellationError` it throws stops the dump.

`TypeHierarchyRequest` reports what a type derives from: a class's superclasses (with the protocols each adopts, given `includesAdoptedProtocols`), the protocols a protocol refines, or the ones a struct or enum conforms to. It indexes the image it is given, then only those dependencies that declare a level, found by their export tries; a level whose image is not found stays in the report without one, and a warning names it. `RelationshipReport` picks the form. The JSON is one object with `formatVersion`, `searchedImagePaths` (every image that was indexed) and `results`, whose `type` and `nodes` decode as `RelatedType` and `RelationshipNode` of the `TypeRelationships` product:

```swift
import TypeRelationships

struct RelationshipDocument: Decodable {
    struct Result: Decodable {
        let type: RelatedType
        let nodes: [RelationshipNode]
    }

    let formatVersion: Int
    let searchedImagePaths: [String]
    let results: [Result]
}
```

`TypeRelationshipsRequest` asks the opposite question: the direct subclasses of a class or the types conforming to a protocol, and with `isRecursive` the whole tree below — for a protocol the ones refining it, each with its own conforming types. Any image can add to that answer, so `searchScope` says which are searched: the request's own, plus the ones in `.images(additional:)`. Finding nothing means nothing in those; their dependencies are not looked in, and the report names every image searched. The type itself may be declared elsewhere, as `NSObject` is when AppKit is searched. A conformance to a refining protocol does not count as one to the protocol it refines. An additional image that cannot be read is an error, thrown before anything is indexed; one of which only a part can be read is searched all the same, and at most a warning says so, not the report. The report is the same `RelationshipReport`, and its JSON decodes with the declaration above:

```swift
let request = TypeRelationshipsRequest(
    typeName: "NSView",
    source: .systemDyldSharedCache(image: .name("AppKit")),
    searchScope: .images(additional: [.systemDyldSharedCache(image: .name("SwiftUI"))]),
    isRecursive: true
)
try await request.run(output: output)
```

`.entireDyldSharedCache` searches every image of the cache `source` comes from; for a file, the file and every image of the running system's cache. The images are read one at a time, and an index is released before the next image is opened, so what stays in memory of an image is the names of its types and what they derive from. The per-image caches built for the images other images link stay as well, until a host calls `SharedCacheRegistry.shared.evictImagesWithoutLiveOwners()` (`@_spi(Internals) import MachOCaches`). It takes 7 to 9 minutes and 600 MB of memory for the 4,115 images of macOS 27.2 on an M3 Ultra. Progress arrives as a diagnostic every hundred images; cancelling the task ends the search with a `CancellationError`. An image that cannot be read, or not all of it, is no error in this scope, and neither is a `source` file of which only a part can be read: a warning names it, the first line of the text report counts it, and the JSON lists it. That JSON has one more key, `searchedDyldSharedCache`, with the `path` of the cache and the `incompletelyReadImagePaths`; what is listed there is not in `searchedImagePaths`. An indexing-event handler hears only what goes wrong in this scope, not the summary of every image.

`InterfaceRequest.typeName` prints one type instead of the whole image: its declaration, then the image's extensions and conformances of it, without the imports and the image's globals. `MembersRequest` lists the functions behind a type's members with their addresses, by the declaration holding them. Both look the name up as `TypeHierarchyRequest` does, in the image alone, and of another image's type they give what this image adds to it. An `InterfaceRequest` for a type the image declares nothing of in Swift throws `InterfaceRequestError.noSwiftDeclaration(typeName:imagePath:objcDeclarationNames:)`, whose names an `ObjCInterfaceRequest` takes. A `MembersRequest` for a type without a member to list is no error: the report has the type alone, and a warning says so. Its JSON decodes as `MembersReportDocument`; a class both languages know is two results there, the Swift side first.

```swift
let request = MembersRequest(
    typeName: "SwiftUI.NSHostingView",
    source: .systemDyldSharedCache(image: .name("SwiftUI")),
    memberName: "layout",
    report: .json
)
try await request.run(output: output)
```

A host that keeps an indexed image open does not need a request per type: `SwiftInterfaceEntryCatalog` and `SwiftInterfaceDefinition.members(in:)` of the `SwiftInterface` product answer from the index it has.

A binary is named by a `MachOSource` — a thin or fat file, an image inside a dyld shared cache file, or an image of the running system's cache. `snapshot`, `diff` and `evolution` take `SnapshotSource.path`, which may name a binary or a snapshot document; the file's first non-whitespace byte tells them apart, as on the command line.

## The output contract

These are the rules an implementation of `SwiftSectionOutput` must honour. None of them is visible in the protocol's signature.

- **It is called concurrently.** `diff` and `evolution` index their inputs side by side, and each in-flight input reports through the same output. Protect any state with a lock.
- **Three channels, kept apart.** `write(_:)` receives the product only. `report(_:)` receives progress lines, warnings, notes and per-declaration errors. `indexEventHandlers(forInputLabeled:)` returns the handlers that hear about indexing degradations; the default returns none, which leaves those to `os_log`. The label names the input when a request indexes several (`"old"`, `"new"`, a version label).
- **Every product piece is followed by a newline when printed.** To reproduce `swift-section`'s stdout byte for byte, print each `.declarations(_:)` (its `.string`, or colored by its semantic types), `.text(_:)`, `.annotatedInterface(_:style:)` and `.data(_:)` followed by `"\n"`.
- **A file destination bypasses the output.** With `destination: .file(path:)`, the request writes the file itself, the way the command line writes `-o`, and the output receives diagnostics only. One exception: the verdict line of a `.summary` diff report goes to the output even then, as it always has on the command line. `TypeHierarchyRequest`, `TypeRelationshipsRequest` and `MembersRequest` throw what writing the file would before they index anything.
- **`.annotatedInterface` lines carry their own coloring rule.** `InterfaceAnnotationStyle.lineKinds(of:)` classifies each line as added, removed, modified, header or plain — the rule `swift-section` colors by.
- **`dump` and `objc dump` say what each declaration is.** Every top-level declaration they hand over arrives through `write(_:declaring:)` with a `DumpedDeclaration`: the Swift section or the Objective-C kind it comes from, and its name. A conformance and an associated type are named after the type they extend, spelled as that type's own name is, so the pieces of one type can be filed together; a Swift name that could not be rendered is `nil`. The default implementation forwards to `write(_:)`, so an output that only prints needs nothing more. Everything else — a header, the empty line after each Objective-C declaration, the single piece of an `interface` — comes through `write(_:)`.

## Diagnostics

A `SwiftSectionDiagnostic` is a severity and a message. The message is the line exactly as `swift-section` prints it, so some messages name command-line options (`warning: --supplementary-apinotes path does not exist: …`). Severities let a host filter: show warnings, drop progress.

Where the command line prints a diagnostic is the command line's business: it writes `interface`'s progress lines and `dump`'s per-declaration errors to stdout and everything else to stderr. A host chooses for itself.

## Errors

Thrown errors are worded without naming command-line options: `MachOSourceError` (a fat binary without an architecture, a missing slice, a cache image that is not there), `SnapshotSourceError.binaryRequired(path:)` (a snapshot document handed to an annotated interface), `AvailabilityPlatformInferenceError` (an annotated evolution asked to infer its `@available` platform, when an input's platform has no `@available` name or the inputs' platforms differ), `ObjCDeclarationLookupError`, `TypeRelationshipsRequestError` (`typeNotFound(name:searchedImagePaths:)` when no image searched declares or refers to a type by the name, `searchImageNotReadable(_:reason:)` when an image in `.images(additional:)` cannot be read), `InterfaceRequestError` (above). Errors from the layers below — a missing file, a snapshot document of an unsupported format version, `ABIEvolutionError.labelCountMismatch` — pass through unchanged.

`UnreadableSwiftMetadataError` is about files a compiler from before Swift 5.0 wrote: `path` names the input, and `reason` is the `SwiftMetadataUpgradeError` (module `LegacySwiftMetadata`) that says what is wrong with it. `dump`, `interface`, `snapshot`, `diff` and `evolution` read those of Swift 3.0 to 4.0 and 4.2 in x86_64 files, from a copy rewritten in memory, and say so in a progress diagnostic; records that could not be read arrive as warnings. For any other such file they throw this error. `MembersRequest`, `TypeHierarchyRequest` and `TypeRelationshipsRequest` give a warning instead and answer from the Objective-C side alone. A host that opens files itself gets the same copy from `machOFile.upgradingSwiftMetadata()`.

`swift-section` translates the first group back into the wording it has always printed, and reports a usage mistake as a validation error (exit code 64). A host that wants its own wording does the same.

## The environment

`SwiftSectionEnvironment` holds what a request stamps into its product without computing it: the generator's name and version (interface headers, snapshot provenance) and the current date (snapshot provenance's `createdAt`). Pass your own tool's identity; pass a fixed date in tests to get the same bytes on every run.

## Source compatibility

`SwiftSectionKit` is distributed as source, like the rest of the package. New request fields arrive with default values, so existing calls keep compiling. The enums a caller constructs — `ABIDiffRequest.Report`, `RelationshipReport`, `DumpSection`, `ObjCDeclarationKind` and the like — may gain cases in a later release; build them, but do not rely on switching over them exhaustively. So may `DumpedDeclaration`, which a host only receives.
