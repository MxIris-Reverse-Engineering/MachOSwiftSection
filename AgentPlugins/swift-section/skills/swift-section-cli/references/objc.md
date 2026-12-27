# `swift-section objc`

Reads Objective-C metadata straight out of a Mach-O file or an image inside a dyld shared
cache — any architecture, platform or OS version, nothing loaded into a process — and renders
headers from it. The Objective-C libraries underneath (MachOObjCSection) are the ones
RuntimeViewer renders Objective-C with, so its headers and address comments read like a
RuntimeViewer export.

**It needs `swift-section` 0.20.0 or later.** These commands used to ship as a separate
`objc-section` executable; 0.20.0 moved them into `swift-section` with the same options,
output and exit codes, and the standalone tool is retired. Anything written for
`objc-section <subcommand>` works as `swift-section objc <subcommand>`. An older install has no
`objc` subcommand — `swift-section objc --help` fails — so upgrade it with
`brew upgrade swift-section`.

## The usual commands

```bash
# One class with its method and accessor addresses, from a cache file on disk
swift-section objc interface NSTextInputContext \
  /path/to/dyld_shared_cache_arm64e --dyld-shared-cache -n AppKit \
  --emit-method-imp-addresses --emit-property-accessor-addresses --emit-ivar-offsets

# The same from the running system's cache — no path
swift-section objc interface NSTextInputContext --uses-system-dyld-shared-cache -n AppKit \
  --emit-method-imp-addresses --emit-property-accessor-addresses

# The same class as Swift imports it, like Xcode's Generated Interface (from 0.25.0)
swift-section objc interface NSColor --uses-system-dyld-shared-cache -n AppKit --swift

# A standalone binary; a universal one needs -a, and without it the error lists the slices
swift-section objc interface SomeClass /path/to/Binary -a arm64e --emit-method-imp-addresses

# A whole image into one header. -o does not create directories.
swift-section objc dump /path/to/dyld_shared_cache_arm64e --dyld-shared-cache -n AppKit \
  --emit-method-imp-addresses --emit-property-accessor-addresses \
  --emit-ivar-offsets --emit-property-attributes \
  -o AppKit.h

# Several versions of one image merged into one header, each declaration rendered as
# `dump` renders it and annotated with its lifecycle (`// [○●●] added in 26.5`)
swift-section objc evolution \
  15.5/dyld_shared_cache_arm64e \
  26.5/dyld_shared_cache_arm64e \
  27.0/dyld_shared_cache_arm64e \
  --dyld-shared-cache -n AppKit \
  --labels 15.5,26.5,27.0 \
  --interface --emit-available \
  -o AppKit-evolution.h
```

- The loading options are spelled exactly as in the Swift subcommands: `--dyld-shared-cache`
  (the path is a cache), `--uses-system-dyld-shared-cache` (no path), `-n` /
  `--cache-image-name`, `-p` / `--cache-image-path` (exact install path, when a leaf name is
  ambiguous), `-a` / `--architecture`. Pass a cache's main file, never a `.01` /
  `.dylddata` shard — the shards are found automatically.
- **Every address and offset comment is off by default** — a bare `interface` prints no
  addresses. `--emit-method-imp-addresses` appends `// IMP: 0x…` to each method,
  `--emit-property-accessor-addresses` appends `// getter IMP: … // setter IMP: …` to each
  property.
- IMP addresses are unslid virtual addresses — what a disassembler shows for the same file or
  cache. They are only meaningful in that exact build.
- `interface` looks a name up in classes, protocols, categories, structs and unions, in that
  order, and takes the first hit; `--kind` picks one when a name is both a class and a struct.
  A category is named `ClassName(CategoryName)`.
- `-f` / `--filter <text>` narrows `dump` to names containing the text, case-insensitively.
- stdout carries only declarations; indexing progress goes to stderr, and only with `-v`.
  Unlike the Swift `interface`, redirecting stdout is safe here.
- `swift-section --version` prints the version to record beside a generated header.

## Traps

- **`--sections` is comma-separated here** (`--sections classes,protocols`) — the opposite of
  the Swift `dump` in the same executable, where a comma is an error and the values are
  space-separated.
- **An empty `dump` still exits 0.** The reason goes to stderr only:
  `no Objective-C metadata found in <image>`, `no <kind> found in <image>`, or
  `--filter '<text>' matched none of the <N> declarations in <image>`. Read stderr before
  concluding that a class is not there. `interface` is the opposite: a name it cannot find is
  exit 1 with `Error: No class, protocol, category, struct or union named '<name>' …`.
- **A standalone file's superclass chain stops at its own boundary.** Outside a shared cache, a
  superclass defined in another binary is not followed, so `--strip-overrides` removes almost
  nothing and inherited members such as `init` stay listed. Inside one cache the chain crosses
  images normally. When you need the full chain, read the image inside its cache.
- **Swift classes that have no class object are listed from their Swift metadata**, each under a comment saying why. A generic class prints under its Swift name with its generic parameters (`@interface Module.Panel<A> : NSPanel`): its `class_ro_t` is the template every instantiation is built from, and has no name of its own. A class registered through `__objc_stublist` (its superclass is in another module, or is a generic class) prints under its `_TtC…` name. A superclass that is a Swift class of another binary keeps its Swift spelling (`SwiftUI.NSHostingView<Module.Label>`), and `--strip-overrides` cannot see past it. A snapshot written by 0.24.0 or earlier lacks these classes, so a `diff` against it reports each of them as added.
- **`interface --swift` infers its names; it does not read them.** It applies the
  ClangImporter's naming rules to what the binary records, and about 81 % of AppKit's public
  members come out with the name the SDK gives them. What only the SDK has is missing: API
  notes and `NS_SWIFT_NAME` renames, enum and option-set type names (such an argument prints as
  its integer type), collection element types, nullability (objects print as `T!`). Imported
  types keep their Objective-C names under `__C`. Where the printed name would not lead the
  compiler back to the selector, `@objc(selector)` pins it — trust the selector over the name.
  What Swift implements prints as Swift declares it: a Swift class as the Swift class, an
  `@objc @implementation` class as its implementation's body (its Swift-only members too) with
  the Objective-C methods no Swift member answers to last, the members of a Swift extension as
  those Swift members. In an OS framework the thunks are stripped and inlined, so members are
  paired by name; a property the header marks `NS_REFINED_FOR_SWIFT` whose Swift implementation
  left no symbol shows as a `// NS_REFINED_FOR_SWIFT: var __name: …` comment, right above the
  Swift property that took its plain name. A
  class shows only its own members: the linker merges a binary's categories on its own classes
  into them, and the categories a dyld cache attached ahead of time are left out, so only a
  category on another binary's class is a category. It indexes the binary's Swift side first,
  so it is slower than the header — about 16 seconds for AppKit. Structs and unions have no
  Swift view.
- **`// offset: unknown` on an ivar of a Swift class** means the binary does not hold the
  offset: the runtime fills it in, behind a field whose size another module may change. Take it
  from the Swift subcommands (`--emit-field-offsets`). Up to 0.29.0 such an ivar read from a
  file printed an unrelated number, and pure Swift classes (`_TtC…` names) still drop some
  ivars in-process.
- **An API diff cannot tell public from private.** Objective-C has no access control, so a
  renamed private selector is reported as API-breaking just like a public one. A pure change
  of an ivar's offset is deliberately not reported at all.
- **Snapshots do not cross format versions.** A snapshot JSON carries a `formatVersion`; any
  other version is rejected with `Unsupported ObjC API snapshot format version …`, and the fix
  is to regenerate the baseline with the current tool.
- **`objc evolution --interface` needs binaries and labels.** It renders live declarations, so a snapshot input is a usage error. With cache inputs every default label is the file name, `dyld_shared_cache_arm64e`, so pass `--labels`. `--platform` takes the availability macros' spelling (`macos`, `ios`, `macCatalyst`, `driverkit`), not the Swift `@available` one (`macOS`); it is not validated, so a Swift spelling silently produces `API_AVAILABLE(macOS(…))`.
- **No macro is not "no lifecycle".** A declaration present from the first version and removed later gets no `API_OBSOLETED`, because the macro needs the version that introduced it; one that disappeared and came back, or was only modified, gets none either. The `// [●●○] removed in …` comment is always there. A class, protocol or category added or removed as a whole is annotated on its `@interface` / `@protocol` line only, and its members carry no annotations of their own.
- **A struct ivar's changes sit on its fields.** Each named field of a struct or union ivar carries its own annotation, and a removed field stays where it last appeared; the ivar's line keeps a bare `modified in …` with no sides unless the struct's first or last line itself changed (`struct _sFlags { … } sFlags; → struct { … } sFlags;`). The field annotations are not lineages — the text and JSON reports do not list them. A struct whose fields are all unnamed, or that some version does not expand, is annotated as a whole.

## Where the details live

`Documentations/ObjCCommandLine.md` in the MachOSwiftSection repository covers all five
subcommands — including the `snapshot` / `diff` / `evolution` trio for comparing the
Objective-C API of two builds — the ten generation switches and the comment templates.
`swift-section objc <subcommand> --help` is generated from the code and cannot drift.
