# Objective-C Command Line — `swift-section objc`

> 中文版：[ObjCCommandLine_zh.md](ObjCCommandLine_zh.md)

`swift-section objc` reads the Objective-C side of a binary from disk: its declarations as
headers, and its API compared across versions. The binary is never loaded into a process, so
you can:

- analyze an arm64e binary on an x86_64 machine;
- analyze iOS or watchOS binaries on macOS;
- analyze samples whose signature does not match, whose dependencies are missing, or that are
  deliberately damaged;
- diff interfaces and export headers in CI without loading anything.

These commands used to ship as a separate `objc-section` executable from
[MachOObjCSection](https://github.com/MxIris-Reverse-Engineering/MachOObjCSection), last released
as 0.8.106. Options, output and exit codes are unchanged; replace `objc-section <subcommand>`
with `swift-section objc <subcommand>`. The Objective-C libraries underneath still live in
MachOObjCSection.

**Everything that neither the signatures nor `--help` will tell you is in
[Things you must know](#things-you-must-know).** The rest of this page is ordinary usage.

## Five subcommands

```bash
# Every Objective-C declaration in a binary
swift-section objc dump <file>

# One class, protocol, category, struct or union
swift-section objc interface <name> <file>

# The same class, protocol or category as Swift imports it
swift-section objc interface <name> <file> --swift

# The header with the NS_SWIFT_NAME / NS_REFINED_FOR_SWIFT the SDK's API notes give it
swift-section objc interface <name> <file> --mark-sdk-swift-names

# Freeze a binary's Objective-C API as a baseline snapshot (JSON)
swift-section objc snapshot <file> --label 26.0 -o baseline.json

# Compare the Objective-C API of two binaries (or snapshots)
swift-section objc diff <old> <new>

# Follow every declaration across N ≥ 2 versions
swift-section objc evolution <v1> <v2> <v3> --labels 17.0,18.0,26.0

# The same versions merged into one header, each declaration annotated with its lifecycle
swift-section objc evolution <v1> <v2> <v3> --labels 17.0,18.0,26.0 --interface -o evolution.h
```

`dump` is the default, so `swift-section objc <file>` is `swift-section objc dump <file>`.

## Input: files, cache images, fat binaries

The same spelling as the Swift commands, so one set of arguments works on both sides of the
tool:

| Option | Meaning |
|---|---|
| `<file>` | A Mach-O file, or a dyld shared cache file |
| `--dyld-shared-cache` | `<file>` is a cache, not a single Mach-O |
| `--uses-system-dyld-shared-cache` | Use the running system's cache; no `<file>` needed |
| `-n, --cache-image-name <name>` | Pick a cache image by name, e.g. `Foundation` |
| `-p, --cache-image-path <path>` | Pick a cache image by its full path |
| `-a, --architecture <arch>` | Which slice of a fat binary (`x86_64` / `arm64` / `arm64e`) |

A fat binary without `-a` is an error that lists the available architectures. The Swift
commands' `--dependency-search-path` is not available here: nothing on the Objective-C side
reads other images yet (see the first item under [Things you must know](#things-you-must-know)).

## Filtering and output (`dump`, `interface`)

| Option | Meaning |
|---|---|
| `-s, --sections <kinds>` | Only these kinds, **comma-separated**: `--sections classes,protocols`. Values: `classes` `protocols` `categories` `structs` `unions` |
| `-f, --filter <text>` | Only declarations whose name contains this text, case-insensitively |
| `-o, --output-path <path>` | Write to a file instead of stdout |
| `-c, --color-scheme <scheme>` | Terminal colors: `none` (default) / `light` / `dark` |
| `-v, --verbose` | Report indexing progress on stderr; stdout keeps only the declarations |

`interface` also takes `--kind` to disambiguate a name that is, say, both a class and a struct.
Without it the first match wins, in the order classes → protocols → categories → structs →
unions.

## The Swift view (`interface --swift`)

`interface --swift` prints a class, category or protocol the way Swift imports it, the
declaration Xcode shows as its Generated Interface, instead of as an Objective-C header:

```text
$ swift-section objc interface NSColor --uses-system-dyld-shared-cache -n AppKit --swift
class NSColor: __C.NSObject, __C.NSAccessibilityColor, __C.CAAnimatableValue, __C.NSCopying, … {
    // Swift names follow the ClangImporter's rules for these selectors; the binary records no Swift names for them.
    @objc(encodeWithCoder:) func encode(with: __C.NSCoder!)
    init!(coder: __C.NSCoder!)
    …
```

- **The names are inferred.** They are the ClangImporter's naming rules applied to what the
  binary records. On macOS 27.2's AppKit about 81 % of the public members get the name the SDK
  gives them. The rest need what only the SDK has: API notes and `NS_SWIFT_NAME` renames, enum
  and option-set type names, collection element types, nullability. Where the printed name would
  not lead the compiler back to the selector, `@objc(selector)` pins it.
- **The types are what the binary records.** An object whose nullability is unknown prints as
  `T!`, as Swift imports a header without nullability annotations; an enum or option-set
  argument prints as its integer type; imported types keep their Objective-C names under `__C`.
- **What Swift implements prints as Swift declares it.** A Swift class prints as the Swift class.
  An `@objc @implementation` class prints as its Swift side: the implementation's body under the
  class's own declaration, its Swift-only members included, then the Objective-C methods no Swift
  member answers to. A member of a Swift extension prints as that Swift member. An OS framework
  strips the thunks and inlines the bodies into them, so a member the symbols do not tie is paired
  with the Swift member the importer's rules name after its selector, when that is the only one
  and its type fits. A property the header marks `NS_REFINED_FOR_SWIFT` is implemented under a
  `__` name; when that implementation left no symbol, the property shows as a comment,
  `// NS_REFINED_FOR_SWIFT: var __settings: …`, right above the Swift property that took its plain
  name. A stored property whose type the binary does not
  record prints as the Objective-C property synthesized on it. The binary's Swift declarations are
  indexed first for this, so `--swift` takes longer than the header: about 16 seconds for AppKit.
- **A class shows its own members.** The linker merges a binary's categories on its own classes
  into the classes, so they print as members of the class; in a dyld shared cache, the categories
  the cache attached to a class ahead of time are left out. Only a category on a class of
  another binary is a category; name it by its unique name, such as `CIColor(NSAppKitAdditions)`.
- A Swift class goes by its runtime name (`_TtC6AppKit11SliderModel`), as for the header. Structs
  and unions have no Swift view.

## SDK Swift names (`interface --mark-sdk-swift-names`)

A binary keeps no trace of `NS_SWIFT_NAME(...)` or `NS_REFINED_FOR_SWIFT`. With
`--mark-sdk-swift-names`, `interface` reads them back from the API notes of the binary's SDK in the
active developer directory and prints them as the header did:

```
$ swift-section objc interface PKDrawing --uses-system-dyld-shared-cache -n PencilKit --mark-sdk-swift-names
NS_SWIFT_NAME(PKDrawingReference)
@interface PKDrawing : NSObject <NSCopying, NSSecureCoding>
…
```

- The class's or protocol's own macros go on a line above `@interface` / `@protocol`; a member's go
  ahead of its `;`, `NS_SWIFT_NAME(...)` first. A category prints its members' macros only, taken
  from the API notes of the class it extends.
- Only these two macros: nullability and the other API notes attributes are not printed.
- The SDK is the one the binary's `LC_BUILD_VERSION` names: macOS and Mac Catalyst binaries need
  Xcode or the Command Line Tools, others the matching SDK in Xcode. A binary no installed SDK covers
  prints a warning and its plain interface. Needs macOS 13; ignored with `--swift`.
- Reads API notes only (about two seconds); no module interface is generated.

## Ten generation switches

All of them default to off: with none given, the output is the metadata as it stands, nothing
removed and nothing annotated.

| Switch | Effect |
|---|---|
| `--strip-protocol-conformance` | Drop every property and method the adopted protocols declare — required and optional, along the whole protocol chain — as a hand-written header leaves them out; the `<Protocol, …>` list stays |
| `--strip-overrides` | Drop members that merely override a superclass member (**strips less on files — see below**) |
| `--strip-synthesized-ivars` | Drop ivars synthesized by `@property` |
| `--strip-synthesized-methods` | Drop getters and setters synthesized by `@property` |
| `--strip-ctor-method` | Drop `.cxx_construct` |
| `--strip-dtor-method` | Drop `.cxx_destruct` |
| `--emit-ivar-offsets` | An offset comment after each ivar |
| `--emit-property-attributes` | The raw attribute string after each property |
| `--emit-method-imp-addresses` | `// IMP: 0x…` after each method |
| `--emit-property-accessor-addresses` | Getter and setter IMP addresses after each property |

## Comment templates

```bash
# Respell C primitive types; repeatable
swift-section objc dump Foo --c-type-replacement "long long=NSInteger" --c-type-replacement double=CGFloat

# A whole set at once; individual replacements still override it
swift-section objc dump Foo --c-type-preset foundation

# The wording and radix of the ivar offset comment (both imply --emit-ivar-offsets)
swift-section objc dump Foo --ivar-offset-template 'ivar @ ${offset}' --ivar-offset-decimal
```

C types are accepted in both spellings: as in source (`unsigned long long`, quoted in a shell)
and in camel case (`ulongLong`). A misspelled type name is an error that lists every supported
name; it is never silently ignored. `--c-type-preset` has three sets: `stdint` (`uint32_t` and
friends), `foundation` (`NSInteger` / `CGFloat`) and `mixed` (stdint for integers, Foundation for
long integers and floating point).

These templates are separate from the Swift commands' `--transformer-config`, which ignores the
Objective-C keys of a configuration file.

## snapshot / diff / evolution

The inputs are interchangeable. Every input of `diff` and `evolution` can be a Mach-O / fat
binary, a dyld shared cache, or a JSON produced by `snapshot`; a file whose first non-blank byte
is `{` is read as a snapshot, and anything else is indexed on the spot. Following a system
framework across OS versions typically looks like this:

```bash
# One baseline per OS version (indexing is the slow part; comparing takes milliseconds)
swift-section objc snapshot 15.5/dyld_shared_cache_arm64e --dyld-shared-cache -n CoreLocation \
    --label 15.5 -o CoreLocation-15.5.json

# From then on, comparisons need no cache
swift-section objc diff CoreLocation-15.5.json CoreLocation-26.5.json
swift-section objc evolution CoreLocation-*.json --summary-only
```

| Option (`diff` and `evolution`) | Meaning |
|---|---|
| `--summary-only` | Only the verdict (`diff`: the breaking line; `evolution`: the transition summary) |
| `--json` | Structured JSON instead of the text report (not together with `--summary-only` or `--interface`) |
| `--fail-on-breaking` | Exit nonzero when there is an API-breaking change, for CI gating |
| `-o, --output-path <path>` | Write to a file instead of stdout (progress and logs always go to stderr) |
| `--labels a,b,c` | `evolution` only: the version axis, one label per input; defaults to each snapshot's stored label or the file name |
| `--interface` | `evolution` only: one header merging every version, each declaration annotated with its lifecycle (see below); every input must be a binary or a cache |
| `--emit-available` | With `--interface`: also spell each lifecycle one availability macro expresses (`API_AVAILABLE` / `API_OBSOLETED`) |
| `--platform <name>` | With `--emit-available`: the macros' platform name, instead of the one inferred from the inputs |

The input options (`--dyld-shared-cache` / `-n` / `-p` / `-a`) are the same as `dump`'s; for
`diff` and `evolution` they mean "every input is a cache, extract the same image from each".
`snapshot` rejects `--uses-system-dyld-shared-cache`: the running system's cache has no stable
path to record in the baseline.

### The annotated header (`evolution --interface`)

`--interface` replaces the lineage report with one header that merges every version. Each declaration is rendered the way `objc dump` renders it, and the ones that changed carry their lifecycle at the end of the line — `// [○●●] added in 18.0`, `removed in …`, or `modified in …: old → new` — where the bitmap has one position per version and the header's second line says which. A removed declaration stays where it last was. A class, protocol or category that was added or removed is annotated on its `@interface` / `@protocol` line alone, not member by member, and a changed superclass or protocol adoption is a comment line above it. The annotations are the lineages the text and JSON reports print, read from the same snapshots. A struct or union ivar is the one place that goes further: each named field carries its own annotation and a removed field stays where it last was, while the ivar's own line keeps a bare `modified in …` and spells out both sides only when the struct's first or last line itself changed (`struct _sFlags { … } sFlags; → struct { … } sFlags;`). Those field annotations are not lineages, so the reports do not list them. A struct whose fields are all unnamed, or that some version does not expand, is annotated as a whole.

`--emit-available` also spells each lifecycle one availability macro can express: `API_AVAILABLE(macos(13.0))` for a declaration added inside the axis, and `API_OBSOLETED("Removed", macos(12.0, 13.0, 13.0))` for one added and later removed. The versions are axis points, not necessarily the releases that really introduced or removed a declaration. A declaration present from the first version and removed later gets no macro, because `API_OBSOLETED` needs the version that introduced it; neither does one that disappeared and came back, one that was only modified, or one whose labels are not version numbers. The platform comes from every input's load commands (`LC_BUILD_VERSION`, or an older file's `LC_VERSION_MIN_*`), a simulator counting as its device. When the inputs name none or different ones, name it with `--platform` in the macros' own spelling: `macos`, `ios`, `tvos`, `watchos`, `visionos`, `macCatalyst` or `driverkit`.

```bash
swift-section objc evolution \
    15.5/dyld_shared_cache_arm64e \
    26.5/dyld_shared_cache_arm64e \
    27.0/dyld_shared_cache_arm64e \
    --dyld-shared-cache -n AppKit \
    --labels 15.5,26.5,27.0 \
    --interface --emit-available \
    -o AppKit-evolution.h
```

Every input must be a binary or a cache: a snapshot does not carry rendered declarations, so a snapshot input is a usage error. Pass `--labels` when the inputs are caches, since each label otherwise defaults to the file name, which is `dyld_shared_cache_arm64e` for all of them. The versions are indexed one at a time and only what was rendered is kept: in a release build, AppKit across 52 macOS caches (11.0.1 to 27.2) takes about three minutes and peaks at 2 GB.

## Things you must know

Each of these lets a normal-looking output lead to a wrong conclusion, and none of them shows
in a signature or in `--help`.

### 1. On a file, the superclass chain stops at the image boundary — so `--strip-overrides` strips less

`--strip-overrides` works off the superclass chain: it collects what every superclass declares
and subtracts it from the class. How far that chain reaches depends on what you read:

- **A standalone Mach-O file** — the chain stops at the first superclass defined in another
  binary. A class that inherits from `NSObject` has a chain of length 1 (itself), so nothing
  inherited can be stripped and `init`, `dealloc` and the like stay in the output.
- **An image inside a dyld shared cache** — the chain crosses binaries within that cache.
- **An image loaded into a process** (the library's `MachOImage` path, as used by RuntimeViewer)
  — every dependency is mapped, and the chain reaches the root class.

This is not a bug; resolving superclasses across binaries needs image search and dependency
resolution that the Objective-C side does not do. When you need the full chain, analyze the
image inside its cache.

### 2. Pure-Swift classes' ivar records are not reliable

For a pure-Swift class (a name like `_TtC8ModuleName9TypeName`) the compiler emits an
Objective-C compatibility record. Some ivars can drop out in-process when their offset cannot
be read, so the ivar counts may differ depending on how the binary is read.

`// offset: unknown` marks an offset the binary does not hold: behind a field whose size another
module may change (a `UUID`, say), the Swift compiler leaves the offset to the runtime. A Swift
class with an `@objc(ExplicitName)` has such ivars too. Take these offsets from the Swift
subcommands (`--emit-field-offsets`). Up to 0.29.0, a file read unrelated bytes there and
printed them as the offset.

### 3. Baselines do not cross format versions

A `snapshot` JSON carries a `formatVersion` header (currently 1). Its key scheme (namespace
strings such as `method:-…`, `attr:…`, `adopts:…`) is the de facto persistence format, and a key
scheme change would make an old baseline compare **silently wrong** against a new tool. So the
version is checked strictly on decode: any other value is an error
(`Unsupported ObjC API snapshot format version …`) asking you to regenerate the baseline with
the current tool. That trades a class of silent misreports for one explicit error; regenerating
costs one indexing pass, so keep the OS version in the baseline's file name or directory when
storing it in git. Baselines written by `objc-section` 0.8.106 are format version 1 and read
unchanged.

Two more things to know when reading a diff:

- **A pure layout change of an ivar is invisible.** Offsets are deliberately left out of the
  comparison: the non-fragile ABI slides them at run time, and one inserted ivar would report
  every ivar after it. A change of an ivar's type is still reported.
- **The verdict cannot tell public API from private implementation.** Objective-C has no access
  control, so renaming a private selector is reported as API-breaking just the same; judge the
  meaning yourself.

### 4. An empty `dump` says why on stderr — and still exits 0

When `dump` emits no declaration at all, it writes one line to **stderr** naming the kind of
"empty", and the **exit code stays 0**:

| stderr | Meaning |
|---|---|
| `no Objective-C metadata found in <image>` | The whole index is empty: the binary carries no Objective-C |
| `no <kind> found in <image>` | A kind you named with `--sections` is empty in this binary (one line per kind) |
| `--filter '<text>' matched none of the <N> declarations in <image>` | The index has N declarations, and none matches `--filter` |

The first and the second are exclusive: an entirely empty index gets only the first line. The
second is never printed for kinds you did not name, or every dump of a pure-Swift binary would
complain about four kinds nobody asked for.

**Keeping exit code 0 is deliberate**: these are diagnostics, not failures, and no existing
script or CI job should turn red over them. For gating, use `diff --fail-on-breaking`.

### 5. Swift classes without a class object are read from Swift metadata

`__objc_classlist` holds a class object for every Swift class whose metadata the compiler can emit complete. Three kinds of class have none. They are listed from their Swift metadata instead, each under a comment line naming the kind:

| Comment | Class | Listed as |
|---|---|---|
| `// Generic Swift class, instantiated at runtime` | A generic class. Its `class_ro_t` is the template its generic metadata pattern carries, and every instantiation gets a copy with a name of its own | Its Swift name with its generic parameters: `Module.Panel<A>` |
| `// Swift class with resilient ancestry, registered through __objc_stublist` | A class whose superclass is in another module built with library evolution, such as SwiftUI | Its runtime name: `_TtC6Module5Label` |
| `// Swift class with generic ancestry, registered through __objc_stublist` | A class whose superclass is a generic class of the same module | Its runtime name |

The last two kinds are listed only when an Objective-C class is among their ancestors, since only then does the compiler register them in `__objc_stublist`. A superclass that is a Swift class of another binary keeps its Swift spelling (`SwiftUI.NSHostingView<Module.Label>`), and `--strip-overrides` cannot see past it.

A `snapshot` written by `swift-section` 0.24.0 or earlier does not contain these classes, so a `diff` against it reports each of them as added. Regenerate the baseline with the current tool before you compare.
