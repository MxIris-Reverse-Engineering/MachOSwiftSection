---
name: swift-section-cli
description: >-
  Recovering Swift and Objective-C declarations and ABI facts from a Mach-O binary or a dyld
  shared cache with the `swift-section` CLI — dumping types / protocols / conformances,
  generating a .swiftinterface offline, Objective-C headers with IMP addresses, diffing the API
  of two builds, tracking it across OS versions, a type's superclasses, subclasses and
  conforming types across images (`hierarchy`, `relationships`), and the static field-offset /
  type-layout / enum-layout comments. Read before running swift-section, and whenever a task
  needs type information out of a binary without loading it into a process. Triggers on
  swift-section, swift-section objc, objc-section, MachOSwiftSection, __swift5_types,
  swiftinterface, ABI diff, ABI baseline, class hierarchy, superclass, who subclasses this
  class, who conforms to this protocol.
---

# swift-section

A CLI that reads Swift metadata straight out of a Mach-O file — the compiler-emitted
`__swift5_*` sections plus the symbol table — and reconstructs source-level declarations from
it. Nothing is loaded into a process and no source or `.swiftmodule` is needed, so it works on
a stripped OS framework, a third-party app binary, or an image inside a dyld shared cache. Its
`objc` subcommand does the same for the Objective-C metadata (§1).

**Where it sits next to other reverse-engineering tools.** It is the offline, scriptable form
of the library [RuntimeViewer](https://github.com/MxIris-Reverse-Engineering/RuntimeViewer)
uses. Reach for it when the target is a file rather than something loadable, when the build is
not the one running on this machine (an archived cache, another OS version, another platform),
or when the answer must be diffed or committed. Its metadata subcommands recover
*declarations, layout and addresses*. For what a method actually does, take its address from
here (`--emit-member-addresses`, or the IMP comments of `objc`) and read the code at that
address in **the same build**, with a disassembler or a decompiler opened on that build. An
address from one build means nothing in another. `swift-section` itself reads no machine code
for you: as of 0.29.0 it has no cross-reference or disassembly subcommand.

## 0. Confirm the version before trusting a flag

The installed binary (`brew install swift-section`, on `PATH`) is often older than the
repository, and flags are added frequently. Confirm before building a command line on one:

```bash
swift-section --version
swift-section interface --help | grep -- --exported-only    # empty ⇒ this build lacks it
```

Flags added comparatively late, and therefore worth checking: `--emit-header`,
`--emit-export-status`, `--exported-only`, `--jobs`, `evolution --interface`,
`--supplementary-apinotes`, from 0.20.0 `--dependency-search-path`,
`--infer-objc-overrides` and the whole `objc` subcommand group, from 0.22.0
`evolution --emit-available` / `--platform`, from 0.23.0 `interface --module-selectors`
/ `dump --enable-module-selectors`, from 0.24.0
`interface --requirements-on-associated-types` and `--emit-private-source-files`, and from
0.25.0 `objc evolution --interface` / `--emit-available` / `--platform`,
`objc interface --swift`, `interface --no-existential-any` / `dump --disable-existential-any`,
`interface --expand-macros`, and after 0.26.0
`--multiline-types` / `--maximum-line-width` on `dump` and `interface` and
`objc interface --mark-sdk-swift-names`, and from 0.30.0 the `hierarchy` and
`relationships` subcommands, and after 0.30.0 `--emit-access-levels`, `interface --type` and the
`members` subcommand. Going the other way, 0.29.0 removed the `refs` and
`symbolicate` subcommands, which 0.24.0 through 0.28.1 list; an older build still has them, but
this skill no longer covers them.
Not a flag, but as easy to miss: only builds after 0.30.0 read Swift metadata from before Swift 5.0
(macOS 10.12 to 10.14.3, §2). An older build finds zero types in such a file and exits 0.
When one is
missing, say so rather than silently producing a weaker answer — the alternative is usually
"upgrade (`brew upgrade swift-section`), or do without that annotation".

## 1. Pick the subcommand

| The question | Subcommand |
|---|---|
| What Swift types / protocols / conformances does this binary contain? | `dump` |
| Give me something that reads like Swift source (or pastes into an editor) | `interface` |
| The same for one type: its declaration, extensions and conformances | `interface --type <name>` |
| Which members does this type have, and at which addresses is their code? | `members` |
| What changed in the ABI between these two builds? | `diff` |
| Freeze today's ABI so a future build can be compared without keeping the binary | `snapshot` |
| How did this API evolve across N OS versions? | `evolution` |
| What does this class inherit from, what does this protocol refine, what does this struct or enum conform to — across images? | `hierarchy` |
| Who subclasses this class, who conforms to this protocol — in these images, or in the whole system? | `relationships` |
| Reformat the memory-layout comments the two above emit | `transformer` |
| Objective-C headers, IMP addresses, or an Objective-C API diff (0.20.0+, formerly the separate `objc-section` executable) | `objc` — read `references/objc.md` first |

`dump` is the default subcommand: `swift-section <path>` is `swift-section dump <path>`.

**`dump` versus `interface` is not a cosmetic choice.** `dump` walks the sections one by one
and prints what each record literally says — descriptors, witness-table entries, associated
types — in binary order if asked. `interface` builds a whole declaration model first: it
indexes every symbol in the image, merges extensions, joins accessors to their vtable entries,
recovers `final` / `class` keywords, and only then prints. That model is what makes the output
readable, and it is also why `interface` costs orders of magnitude more (see §5). Start with
`dump` to find out whether the type is even there; escalate to `interface` when you need to
read it.

## 2. Pointing it at the binary

Three input shapes, and the option that selects each:

```bash
# 1. A file on disk. A fat (universal) binary REQUIRES an architecture — the tool
#    refuses to pick a slice and lists what it found.
swift-section dump /path/to/Foo.framework/Foo --architecture arm64e

# 2. An image inside the running system's shared cache (frameworks are not on disk
#    as separate files on modern macOS/iOS).
swift-section dump --uses-system-dyld-shared-cache --cache-image-name SwiftUICore

# 3. An image inside a specific cache file (an archived one, a simulator runtime's).
swift-section dump --dyld-shared-cache --cache-image-path /System/Library/.../SwiftUI /path/to/dyld_shared_cache
```

- `-n` / `--cache-image-name` takes a **bare image name** (`SwiftUICore`); `-p` /
  `--cache-image-path` takes the **install path**. Pass exactly one — both together is an
  error. Prefer `-p` when a leaf name is ambiguous inside the cache (a macOS cache carries
  Mac Catalyst builds under `/System/iOSSupport` with the same leaf names).
- `diff` and `evolution` read `--dyld-shared-cache` differently: it means "every input path is
  a cache, extract the same `-n` image from each". They have no
  `--uses-system-dyld-shared-cache`, and `snapshot` rejects it on purpose (a baseline needs a
  stable recorded path).
- Neither `-n` nor `-p` does anything without one of the cache flags.
- An iOS or watchOS device's cache needs its `.symbols` file beside it
  (`dyld_shared_cache_arm64e.symbols`): the images list unexported symbols as `<redacted>` and the
  names are only there. Without it the output loses what symbols say, with no error. macOS and
  simulator caches have no such file and need none; before iOS 15 and watchOS 8 the names are in the
  main cache file.
- **A standalone file's dependencies are looked for, not given.** Some facts live in another
  image: a type behind a metadata accessor (an availability-conditional `some View`), a
  cross-module type's layout, an Objective-C superclass (`override`, explicit selectors). By
  default the tool infers paths from where the binary sits and falls back to the running
  system's cache — which never offers an image of another platform. So an iOS binary read on a
  macOS host needs `--dependency-search-path` (`dump`, `interface`, `snapshot`, `hierarchy`; repeatable)
  naming its runtime: a Mach-O file, a cache file (`dyld_shared_cache_*` /
  `dyld_sim_shared_cache_*`), or a directory used as a system root such as a simulator
  runtime's `RuntimeRoot`. Named paths are consulted before the running system's cache. An
  image read out of a cache (`--dyld-shared-cache`) needs none: it resolves in that same cache
  first, so an archived macOS 15 cache is laid out against its own Foundation, not the host's.
  When those facts are missing from an iOS binary's output, suspect this flag before the binary.
- **The oldest Swift it reads is 3.0, and before 5.0 only in x86_64 files** (after 0.30.0). The
  frameworks of macOS 10.12 to 10.14.3 were built with Swift 3.0, 4.0 and 4.2, whose metadata is
  laid out differently: such a file is read from a copy rewritten in memory, and the diagnostics say
  `… has Swift metadata in the layout of Swift 4.2; reading a copy rewritten in the current one`.
  There is no flag for it, and function addresses are the original file's. Those systems kept their
  frameworks as files on disk, so point it at the file, with `--architecture x86_64` when it is fat.
  Leave the file in its system's directory tree: a constraint in Swift 4.2 metadata can name an
  associated type of another framework, which is looked for beside it (`dump`, `interface`,
  `snapshot` and `hierarchy` also take `--dependency-search-path`), and is left out with a warning
  when it is not found. Everything else from before 5.0 is an error with a nonzero exit, not an empty result: Swift
  1.x, 2.x and 4.1, another architecture, and any image inside a dyld shared cache of that age (iOS
  12.1 and earlier). `members`, `hierarchy` and `relationships` go on with the Objective-C side
  then, and warn; `objc` is not affected at all. What such a file cannot say is in §7 and §9.

## 3. Never redirect `interface`'s stdout — pass `-o`

`interface` writes its progress lines to **stdout**, mixed into the product:

```
$ swift-section interface -a arm64e /bin/ls > out.txt   # WRONG
$ head -3 out.txt
Preparing to build Swift interface...
[INFO] Extracted 0 symbol index
[INFO] Types: 0 successful, 0 failed, ...
```

Use `--output-path` / `-o` for anything that will be read back, diffed, or committed. The same
holds for `dump`, whose per-declaration error lines also land on stdout — a `dump` redirect
silently mixes `Error: …` lines into the product.

`diff` / `snapshot` / `evolution` are the well-behaved ones: progress and degradation
diagnostics go to stderr, the report to stdout, so `>` is safe there. Their stderr chatter
(dropped declarations, unresolved dependencies) is **normal reporting, not failure** — judge
those runs by the exit code.

## 4. `dump` and `interface` do not share flag spellings

The single most common mistake. Same underlying comment, different name:

| Comment | `dump` | `interface` |
|---|---|---|
| Field offsets | `--emit-field-offsets` | `--emit-offset-comments` (field **and** PWT offsets) |
| PWT addresses | `--emit-pwt-addresses` | folded into the above |

Spelled the same on both: `--emit-type-layout`, `--emit-enum-layout`, `--emit-member-addresses`,
`--emit-vtable-offsets`, `--emit-expanded-field-offsets` (implies the field-offset flag),
`--emit-header`, `--emit-export-status`, `--emit-access-levels`, `--emit-private-source-files`, `--color-scheme`,
`--output-path`, `--dependency-search-path` (§2), `--multiline-types`, `--maximum-line-width`.

`--multiline-types` breaks a long type over several lines at its brackets — a SwiftUI view's
`typealias Body = SwiftUI.ModifiedContent<…>` otherwise prints as one line thousands of
characters long. A type whose closing `>` lies past `--maximum-line-width` (default 100; a
line's indentation does not count) puts each argument of every generic with two or more
arguments on a line of its own; a single-argument generic, a tuple, a parameter list or
`[…]` sugar breaks only when something inside it breaks, so a signature's parameter list opens
up around a broken parameter type. A type that fits stays on one line, and so does a line that
is long for any other reason (many parameters, a trailing comment). Off by default. With it on,
a declaration no longer sits on one line: grep for a short name, not a whole one-line type
spelling, and do not feed the output to anything that expects one declaration per line.
`--maximum-line-width` without `--multiline-types` is a usage error. `diff`, `evolution` and
`snapshot` do not take these flags.

`--emit-access-levels` writes the access level recovered from the symbols: `interface` as the
keyword in front of the declaration, `dump` as a comment with the evidence
(`// access: public (property descriptor)`). Read it with five things in mind:

- `public` is an upper bound. `open`, `package`, `@usableFromInline internal` and `@_spi` read
  the same, so in an OS framework most of what reads `public` is not in the SDK (about 15% of
  SwiftUICore's exported properties are). Check the SDK's `.swiftinterface` before calling
  something public API.
- `fileprivate` includes `private`: the two compile to the same bytes.
- `internal` can also be a public function that is only compiled into its callers
  (`@_alwaysEmitIntoClient`, `@export(implementation)`): the image keeps a hidden copy. Two of
  SwiftUICore's public methods read so (`VectorArithmetic.scaled(by:)` is one).
- `// access: not public (exact level unknown)` and `// setter: not public` are findings.
  `// access: limited by the enclosing declaration` is a member of a private or local type.
  `// access: unknown` is no finding at all: an `override` or `@objc` member without evidence, a
  protocol witness, an `@objc` protocol, a stored property of an `@objc @implementation`.
  A declaration with neither keyword nor comment takes no level (a protocol requirement, an enum
  case, a `deinit`, an extension, an imported C type); it does not mean `internal`.
- A module built with `-enable-testing`, the default of a Debug build, reads as all `public`.

`--emit-private-source-files` puts a comment above each declaration whose name carries a
private discriminator, naming the source file the discriminator was derived from:
`// CodingKeys is declared in Codable.swift` above `enum Outer.(CodingKeys in _B89E…)`. The file
is recovered by hashing candidate file names, so a named file is certain, but not every one is
found; the rest read `… could not be recovered (private discriminator _…)`. `interface` prints
no discriminator anywhere else, so there this comment is what tells two same-named private types
from different files apart. A member or nested type of a private type repeats nothing, since it
is declared in that type's file. A private member of a public type names its own file, usually
the file of the extension that declares it.

SE-0491 module selectors — `Swift::Int` instead of `Swift.Int`, the spelling a Swift 6.4
`.swiftinterface` uses, with every nested level naming the module that declared it
(`Swift::Duration.Foundation::TimeFormatStyle`) — are off by default and spelled differently
too: `interface --module-selectors`, `dump --enable-module-selectors` (one of the demangler
switches below).

Existential types carry the `any` keyword by default in both outputs (from 0.25.0), as the
compiler writes a `.swiftinterface`: `any P`, `(any P)?`, `any P.Type` for the existential
metatype, `(any P).Type` for the metatype of the existential (older builds print `P.Protocol`),
and `any Any.Type` — a lone `Any` or `AnyObject` stays bare. Older builds print every
existential bare, so `Swift.Collection` in their output is `any Collection`. The off switches:
`interface --no-existential-any`, `dump --disable-existential-any`. A stored property of a
constrained existential type (`any Boxed<Int>`) printed in older builds as its arguments alone —
`var boxed: Swift.Int` in `interface`, `symbolic existential type … <Swift.Int>` in `dump` —
so read such a line from an older build as a constrained existential of unknown protocol, not
as the type it names.

A class the `@Observable` macro expanded prints the way its source reads (from 0.25.0):
`@Observation.Observable` above the class, each tracked property as the stored `var x: T` it
was declared as, a stored `var` the macro left alone under `@Observation.ObservationIgnored`
on a line of its own (a property wrapper's attribute gets a line of its own too), and no registrar, no `access(keyPath:)` / `withMutation(keyPath:_:)` / `shouldNotifyObservers`, no
`extension X: Observation.Observable {}`. In the binary each tracked `x` is a computed property
over private storage `_x`; `interface --expand-macros` prints that, as older builds always did.
A tracked property whose accessors are stripped or dead-stripped (an internal class in an app or
OS framework) carries a note naming the storage it was synthesized from; when nothing in the
image names `y` or gives `_y` an initial value or accessors of its own, an
`@ObservationIgnored var _y` reads as a tracked `y` behind such a note. SwiftData
`@Model` classes are not folded. `dump` keeps every generated member and adds
`@Observation.Observable` to the class's header line.

Only `dump` has: `--sections`, `--preferred-binary-order`, and the demangler option group (`--demangle-options default|simplified|interface` plus ~22
`--enable-…` / `--disable-…` switches).

Only `interface` has: `--exported-only`, `--sort-members-by-offset`,
`--parse-opaque-return-type`, `--show-c-imported-types`, `--resolve-c-module-names`,
`--resolve-moved-type-modules`, `--supplementary-apinotes`, `--c-imported-type-name-spelling`,
`--infer-objc-overrides`,
`--requirements-on-associated-types`, `--expand-macros`.

`--requirements-on-associated-types` changes where a protocol's requirements print, never which:
`associatedtype Body: SwiftUI.View` instead of `protocol View where Self.Body: SwiftUI.View`,
the way the compiler writes a `.swiftinterface`. The binary keeps only the canonical
requirement signature, so neither form says where the source wrote a requirement. One about
an associated type of a refined protocol (`Self.Element` of a `Sequence` refinement) stays in
the protocol's `where` clause either way, and `diff` / `evolution` always print that form.

`--infer-objc-overrides` is off by default for a reason. An override whose body the optimizer
inlined into its thunk (`viewDidHide`, `encodeWithCoder:` in an OS framework) ties to no Swift
symbol; the flag attributes it anyway, to the one member whose name is the importer's spelling
of the selector. `dump` always shows such ties, marked `(selector name, no symbol evidence)`;
an interface has nowhere to say a keyword rests on a name, so it adds `override` only when
asked.

### `--sections` has two traps

```bash
swift-section dump --sections types,protocols /path/to/binary      # ERROR: comma is not a separator
swift-section dump --sections types protocols /path/to/binary      # ERROR: the path is eaten as a section
swift-section dump /path/to/binary --sections types protocols      # correct — path first
swift-section dump --sections types protocols -- /path/to/binary   # correct — `--` ends the list
```

It consumes values up to the next option, so the positional file path must not follow it.
Both wrong forms above are the ones a comma-separated habit produces, and neither fails in an
obvious way if you are skimming — read the error text. The habit is easy to pick up in this
very executable: `swift-section objc dump --sections` **is** comma-separated
(`--sections classes,protocols`).

Also: **with no `--sections`, a section that is missing or unreadable is skipped silently** —
a binary with no Swift content produces zero output and exit status 0. Pass the section
explicitly to get the diagnosis (`Swift section __swift5_assocty not found …`). So "empty
output" never by itself means "no Swift in there"; confirm with an explicit `--sections`.

## 5. `interface` is expensive; `dump` is not

`interface` builds the whole image's demangled symbol index before printing anything. On a
large system framework (SwiftUI, SwiftUICore) that is tens of seconds to minutes and a lot of
resident memory. Budget for it:

- Explore with `dump` (optionally `--sections types`) first; run `interface` once you know the
  target is there.
- Never run `interface` over a whole dyld shared cache image set casually.
- `diff` and `evolution` index **every** input, so cost multiplies by the number of versions.
  `--jobs N` bounds how many index at once (default: processor count); each in-flight input
  holds its indexed image in memory, so lower it when memory is the constraint, not `1` for
  speed's sake.
- `--emit-private-source-files` searches every discriminator of the image once before the
  first declaration prints, and on `dump` it first indexes the image too, which `dump` otherwise
  never does. Measured on macOS 27.2 with a release build: SwiftUI's `dump` goes from 12 s to
  58 s and its `interface` from 20 s to 61 s; Foundation's `interface` barely moves.
- Anything long-running belongs in a background run written to a file with `-o`, not in a
  foreground command that will be waited on.

## 6. Comment templates

The five layout comment kinds (field offset, vtable offset, member address, type layout, enum
layout) render from `${token}` templates, and `dump` / `interface` accept the template options
directly.

```bash
swift-section transformer templates --module field-offset   # names accepted by the options
swift-section transformer tokens --module enum-layout       # placeholders those templates take
```

- A value containing `${` is a literal template; anything else must **name** a built-in
  template (matched case / space / hyphen / underscore insensitively). A name that matches
  nothing is a hard error, never a silently constant comment.
- Passing any template option turns on the comment kind it formats — no separate `--emit-…`
  needed. The reverse does not hold.
- `--enum-layout-style` is a whole-module preset: `detailed` (default) / `explained` (bit
  ranges in words) / `standard` / `inline` / `compact`.
- `swift-section transformer config …  -o comments.json` freezes a command line for reuse via
  `--transformer-config`; it is the same JSON shape RuntimeViewer persists.

## 7. `diff` / `snapshot` / `evolution`

```bash
swift-section diff old/Foo new/Foo                              # change list + verdict
swift-section diff old/Foo new/Foo --interface --format unified # annotated interface
swift-section snapshot /path/Foo --label 26.0 -o foo-26.0.json  # freeze a baseline
swift-section evolution 17.0.json 18.0.json /path/Foo --labels 17.0,18.0,26.0
```

- `--json`, `--summary-only` and `--interface` are mutually exclusive, and `--format` only
  applies with `--interface`.
- `--interface` renders from live models, so **every input must be a binary or cache** —
  snapshot JSON is rejected there, though it is fine for the change-list / lineage reports.
- `evolution` needs ≥ 2 inputs **in version order, oldest first**; `--labels` is comma-separated
  and must have exactly one label per input.
- `evolution --interface --emit-available` adds a genuine `@available(<platform>, introduced: …, obsoleted: …)` line above each declaration whose whole lifecycle one attribute can express. **No attribute is not "no lifecycle"**: a declaration that disappeared and came back, one that was only `modified`, or any involved label that is not a numeric version (the file-name fallback!) gets none — pass numeric `--labels` and read the `// [●○●]` comment, which is always there. The versions are axis points, not exact release versions. The platform is inferred from every input's load commands (a simulator counts as its device; up to 0.30.0 from `LC_BUILD_VERSION` alone, which files from before macOS 10.14 do not have); an input whose platform `@available` has no name for (DriverKit), or inputs of different platforms, fail with exit code 64 — name it with `--platform` (only valid with `--emit-available`, which is only valid with `--interface`).
- `--fail-on-breaking` makes a breaking change a nonzero exit — that, not the report text, is
  the CI signal.
- **A version whose image carries no local Swift symbols cannot show non-exported members**
  (SwiftUI in the macOS 13.0–14.8 caches is the case to know). It is detected per input, and
  such a member's absence there is never read as a removal: in `evolution` its bitmap position
  reads `◍` (not observable, but present in the versions on both sides — inferred) or `◌` (not
  observable, nothing claimed), a change across such versions is phrased `removed between 12.7
  and 15.0` / `added between …` (first observed at the later version, which is where it counts
  for the verdict), the interface legend names those versions, and a lifecycle whose `◌` span
  reaches an axis end or sits between different observations gets no `@available` (between two
  absences it keeps it). A member unseen only because its container is unseen carries no
  annotation of its own (read the container's); neither does one unseen only between two
  absences, which says nothing. `diff` lists what one side cannot show in a
  `Not observable on the old/new side` section (`unobservableDeclarations` in `--json`), never
  as removed or added and never breaking. Types, conformances, stored fields, enum cases and exported members stay
  observable, so their absence is still a real removal. `diff --interface` does not apply this.
- **A version from before Swift 5.0 (macOS 10.12 to 10.14.3) cannot show what its metadata has no
  place for**, and that is not read as a change either. The reports say what is missing, and it
  differs per file: `diff` adds
  `The Swift metadata of the old side does not record …; a difference that comes from that alone is not a change.`,
  and a reason to each `Not observable on the old side — …` block (`oldUnrecordedFacts`,
  `newUnrecordedFacts` and each declaration's `unrecordedFacts` in `--json`); `evolution` adds
  `The Swift metadata of 10.13.6 does not record …` to its header and the interface legend
  (`unrecordedFactsByVersion`), with the same `◍` and `◌`. A field whose type one version does not
  record is compared by name alone, so a retype there can go unreported or read `between` two
  versions. **"Not observable" is not "unchanged"**: do not report a requirement, a witness or a
  private type as new in 10.14.4 because an older version does not list it, nor as old. A few false
  changes remain across 10.13 → 10.14: three `@objc` enums seem to lose all their cases, and some
  members of constrained extensions read as removed and added. In `diff --interface` none of this
  shows: what the old side does not record is a plain `+` there, so use the change list for these
  systems.
- Even so, compare binaries in **similar strip states** where you can. A symbol-rich build
  against a stripped one reports the same protocol requirement as a member swap, because a
  stripped protocol diffs by witness-table slot rather than by symbol.
- **A snapshot does not cross format versions.** The JSON carries a `formatVersion`; any other
  version is rejected with a typed error, and the fix is to regenerate the baseline with the
  current tool. Format 6 (0.21.0 and later) rejects every format-5 baseline: in an image stripped
  of its local symbols the newer tool also records the class members that only their method
  descriptor names (see §9), which an old baseline would report as added wholesale. Format 7 (0.23.0
  and later) rejects every format-6 baseline: a type declared in a function or closure body is recorded
  under its own full name now (see §9), and an old baseline would report each one as removed —
  a breaking change — and added again. Format 13 (0.25.0 and later) rejects every earlier baseline,
  for five reasons: in an optimized build the newer tool also records the members whose only symbol
  is their `@objc` thunk, their initializing entry point or that entry point's function signature
  specialization (see §9), which an old baseline would report as added; a snapshot now records whether its image keeps local Swift symbols and whether
  each member is exported, which the not-observable rule above needs; an image's extensions now
  hold the members of its own module's types that no definition in the image gathers — SwiftUI's
  members of the types SwiftUICore defines, an internal namespace whose type descriptor was stripped —
  which earlier tools left out of `interface` and the snapshot, and an old baseline would report as
  added (`dump` does not show them); a stored field whose type is a constrained existential
  (`any Boxed<Int>`) is recorded as that existential, where it used to read as its arguments alone,
  and an old baseline would report each such field as changed; and a property's SE-0400 init
  accessor is one of its accessors now, so an old baseline would report every property that has
  one as changed. Formats 8 through 12 only ever existed on the development branch, between those
  changes.
  Format 14 rejects every earlier baseline: an image of an iOS or watchOS device's
  cache is read with the names in the cache's `.symbols` file now, so its private types carry their
  discriminators and its unexported protocols' requirements their names, and an old baseline would
  report each of them as removed and added. Format 15 rejects those too: several members that
  used to go missing are recorded now. 0.30.0 is the first release with either. Format 16 (after
  0.30.0) rejects those of 0.30.0: a snapshot now says what its image's metadata does not record.
  That takes facts from the newer side as well, so regenerate every baseline, not just those of old
  systems.

## 8. `--resolve-c-module-names` and `--resolve-moved-type-modules` (interface, macOS only)

Turns `__C.NSString` into `Foundation.NSString`, and applies the SDK's Swift renames: a
`SwiftPrivate` type prints with `__` (`UIKit.__UICellConfigurationState`), a `SwiftName` one under
that name (`PencilKit.PKDrawingReference`). Needs macOS 13+ and the binary's SDK in the active
developer directory — Xcode, or the Command Line Tools for macOS and Mac Catalyst binaries. The
first run per SDK generates module interfaces through sourcekitd — slow once (UIKit takes about two
minutes), cached after in `~/Library/Application Support/swift-type-indexing`. Without sourcekitd only
API notes, Objective-C metadata and exported `GetTypeID` functions attribute names. A binary whose SDK
is not installed warns and prints `__C.` unresolved. `--supplementary-apinotes` only does anything
alongside it.

**A private CF type is attributed to the image exporting its `GetTypeID`.** No SDK header declares
`CGSVGDocumentRef`, but CoreSVG exports `CGSVGDocumentGetTypeID`, so SwiftUICore's reference prints
as `CoreSVG.CGSVGDocument`. Only the binary itself and its direct dependencies are read: a type whose
function lives in a re-exported sub-framework (LaunchServices under CoreServices) or a transitive
dependency keeps the bare Swift name. The export only says where a type lives: a name is attributed
this way only when the binary's own metadata shows it is a CF class (a C-imported class descriptor
promoted from a typedef), so a reference with no such descriptor stays `__C.CGSVGDocumentRef`, and a
bridged type nobody exports a `GetTypeID` for keeps its bare name.

**Swift names come first, with or without the SDK.** A C type has two names: its descriptor carries the one Swift code uses, every mangled reference the C one. `interface` prints the Swift one everywhere — declaration, member types, extension headers — when the binary's own descriptor gives it (`AnyWeakAttribute` for `AGWeakAttribute`, `CGColor` for `CGColorRef`), with no module when nothing resolves it and under its module when this flag does. A descriptor with no separate C name says the two names are one, so such a type prints bare too (`AGDescriptionOption`, not `__C.AGDescriptionOption`). `__C.` stays in two cases. The binary has no descriptor for the type, because it passes the type around but never needs its metadata (`__C.AGValueOptions`): nothing in the binary says what Swift calls it, and the image that does carry its descriptor may be one that links this binary, not one it links. Or the descriptor's name may be only the leaf of a member import (`__C.AGTreeValue`, whose descriptor says `TreeValue`; see section 9). `--c-imported-type-name-spelling c-name` prints every C-imported type as the binary mangles it (`struct AGWeakAttribute`, `__C.AGWeakAttribute`) and makes this flag do nothing.

**`interface`'s expanded field-offset comments spell their types the way the declarations do**: the rows under `var base: AnyWeakAttribute` read `identifier (AnyAttribute)`, follow `--c-imported-type-name-spelling`, `--module-selectors` (`Swift::UInt32`) and `--existential-any`, use `?` / `[…]` sugar, and print a private type without its discriminator, as its declaration does. `dump`'s rows keep the plain demangled spelling (`__C.AGAttribute`, `Swift.UInt32`, `(Foo in _ABC…)`), so the two commands' comments differ for the same field. A row whose type comes from a dependency image is spelled with the root binary's descriptors only, so it can keep `__C.` where that dependency's own interface prints a bare name.

**`--resolve-moved-type-modules` is the Swift-type counterpart, and independent of it.** When the
SDK moves a Swift type to another module it marks the declaration `@_originallyDefinedIn`, and the
compiler keeps mangling the type — and every type nested in it — under the old module, so the binary
only ever says `CoreGraphics.CGFloat` and `SwiftUI.View`. This flag prints them as the SDK declares
them, `CoreFoundation.CGFloat` and `SwiftUICore.View`, references, module selectors and extension
headers alike. It reads the SDK's textual `.swiftinterface` files (about two seconds, no sourcekitd),
and only rewrites a type the binary's own SDK (`LC_BUILD_VERSION`'s `sdk`) already had moved: the
macOS 14 SwiftUI keeps `SwiftUI.View`, since `View` moved in macOS 15. Off by default, because the
result depends on the SDK installed on the machine. Both spellings compile — the old module
re-exports the new one — so the `import` lines are left as they are.

`objc interface --mark-sdk-swift-names` reads the same SDK's API notes for an Objective-C header:
the class's or protocol's `NS_SWIFT_NAME(...)` / `NS_REFINED_FOR_SWIFT` on a line above
`@interface`, a member's before its `;`. API notes only, about two seconds, no sourcekitd.

## 9. Reading the output: things that look like bugs and are not

- **A C type imported as a member keeps its C name** (`struct NSAttributedStringKey`,
  `__C.NSAttributedStringKey`) unless `--resolve-c-module-names` spells it
  (`Foundation.NSAttributedString.Key`): its descriptor stores only the leaf (`Key`), and nothing
  in the binary names the type it belongs to. A top-level rename shaped the same way
  (`NSDecimal` → `Decimal`) keeps its C name too.
- **`// not exported`** is an export-trie fact, not an access-level claim. A missing entry
  means "not statically callable from outside this image", which is not the same as `internal`.
- **`… is declared in Enabled.swift of module SwiftUICore`** above a SwiftUI declaration is not a
  wrong module: the discriminator was hashed with the framework's own name, while its
  declarations print under their ABI module name (`SwiftUI`). **`could not be recovered`** means
  no candidate file name produced the digest; it says nothing about the declaration.
- **A type member printed `static`** may have been `class` in the source: the four
  descriptor-less `class` spellings are ABI-identical to `static`, so the printer picks the
  spelling that is always legal.
- **`Field offset: unknown (<reason>)`** is the layout engine declining to guess, and the
  reason names what it could not resolve. It is distinct from the flag being off (which emits
  nothing at all). `no field records for X` means the image declaring `X` was built without
  reflection metadata: its layout is not in the binary, and no search path brings it back.
- **A generic type printed with unresolved fields** is expected when no arguments were
  supplied: an unconstrained `T` has no layout until it is bound. Class-bound parameters and
  parameter metatypes do resolve unspecialized.
- **Swift metadata from before Swift 5.0 (macOS 10.12 to 10.14.3) prints with gaps that are the
  file's.** What is not recorded is marked or left out, never made up:
  - `var state: /* type not recorded */`, and `case value(/* type not recorded */)`: the field or
    the payload is there, its type is not (3.0 to 4.0). C structs are the usual case.
  - `// The binary does not record the requirements of this protocol` in a protocol's body (3.0 to
    4.0): it has requirements, or may have. The protocols it refines are recorded.
  - `// Private or local type whose enclosing declaration the binary does not record` above a type
    named by its position, `Tea.(CodingKeys in $1a2b3c)` (4.2, rare).
  - No `override` on a Swift override, and no `final` on any member of a class with a superclass; in
    3.0 to 4.0 no recovered `final` at all. The absence says nothing about the source. An overridden
    `class func` prints as `static func`. Overrides of Objective-C methods are still marked.
  - In 3.0 to 4.0 a generic type has its parameters but no `where` clause, every closure parameter
    reads `@escaping`, and `let` against `var` is worked out from which accessors have symbols, so
    now and then it is wrong.
- **`pwtslot:` records in a protocol diff** are the fallback view used when requirement symbols
  are stripped — see the strip-state warning in §7.
- **`VTable offset (relative to the class's own members)` is not a metadata slot.** A class whose
  superclass lives in another library-evolution module counts its slots from its own first member,
  and a standalone file does not say how long the superclass's part is (an image in a dyld shared
  cache does); the slots still order the class's own methods. An override of such a class's method reads
  `relative to the overridden class's own members`: it counts from the class that declares the
  method, so the same number under the two notes is not the same slot.
- **A class's members print in vtable slot order**, not grouped by kind: for the class's own
  members that is the source's declaration order, so an `init` can sit between two methods.
  Only the members that own no slot (`final`, `static`, `@objc dynamic`, an ObjC-inherited
  `init`) follow, grouped by kind.
- **In an image stripped of its local symbols (AppKit in the OS dyld shared cache), a public
  class method may print without `@objc` or `override`.** Its implementation symbol is gone
  (a library-evolution image exports only the dispatch thunk `Tj` and method descriptor `Tq`),
  so the member is rebuilt from the `Tq` symbol — the name and signature are exact, but the
  `@objc` / ObjC-override facts are joined through the implementation's symbol and are
  missing. A vtable slot nothing names (an internal member in a stripped image) is
  left out; `dump` lists it as `sub_…` or `<unnamed vtable slot>`.
- **In an optimized app binary, a member may print at the address of its `@objc` thunk, and an
  `init` at its initializing entry point or at that entry point's specialization.** Whole-module
  optimization can inline an internal `@objc` member's body into its Objective-C thunk (`$s…To`)
  and delete the Swift entry point, and inline a class initializer's allocating entry point into
  its callers; Swift 6.4 also replaces the initializing entry point by its function signature
  specialization (`…fcTf…`), which takes its arguments differently. The member is then rebuilt
  from the code that survived: `--emit-member-addresses` points at the thunk, which uses the
  Objective-C calling convention (`self` in `x0`, `_cmd` in `x1`), at the initializing entry
  point, or at its specialization. `dump` lists the members only a thunk names under
  `/* [ObjC Thunk] … */` sections.
- **A generic class, or one registered through `__objc_stublist` (its superclass is in another module, or is generic), has no class object, so its Objective-C method list comes from its Swift metadata.** `override` is printed where its superclass chain can be followed. When the superclass is a Swift class of another binary (SwiftUI's `NSHostingView<…>`), the chain stops there and the class's members print with `@objc` but without `override`.
- **`associatedtype Element` without `: ~Copyable` / `: ~Escapable`** does not prove the
  associated type is Copyable. The binary does not record that suppression (SE-0503); it is
  printed only when an extension of the protocol in the same image proves it
  (`extension P where Element: ~Copyable`), which only a primary associated type
  (`protocol P<Element>`) can.
- **`@storageRestrictions(initializes: _x) init` in an accessor block is inferred, not read**
  (from 0.25.0). No binary records the attribute (SE-0400 init accessors): it is printed when
  the type has a stored property `_x` of the property's own type — what `@Observable` and most
  hand-written storage do — and it never lists `accesses:`. Otherwise a bare `init` prints under
  `// init accessor: the binary does not record which stored properties it initializes`. **No
  `init` line does not mean no init accessor**: the compiler gives one internal access unless it
  is `@usableFromInline`, so an optimized, dead-stripped image (most OS frameworks, shipped
  apps) keeps only the exported ones. `dump` lists each one it finds as `X.x.init : T`, with the
  inference on the line above.
- **An enum case whose layout comment says `fixed bytes: not computed`** is stored as an extra
  inhabitant — a bit pattern the payload type never holds — of a payload no static rule covers: a
  multi-payload enum, a type imported from C, an optional `unowned(unsafe)` reference, or a `weak`
  or `unowned` existential with witness tables. Only its index is known; the bytes need the live
  metadata. Any other empty case with a layout comment gives its exact bytes, on arm64 and arm64e.
  **An enum with payloads and no layout comment at all** has a payload whose size is in doubt: a
  type that did not resolve (name its image with `--dependency-search-path`), storage the compiler
  did not record, or a field recorded as `OpaquePointer` that may be a C++ foreign reference.
- **An `@objc protocol` whose requirements carry `@objc(selector)`, under the comment
  "Swift names follow the ClangImporter's rules for these selectors"**, is declared in Swift,
  but the binary keeps no Swift name for any requirement of an `@objc` protocol. When no class
  of the binary implements one, its Swift name is derived from the selector the way the
  importer would, so it can differ from the source (`removeObject(at:)` for `remove(at:)`);
  the selector, which is what the protocol means to the runtime, is exact. A requirement under
  `// Taken from the conformer X.` is X's own member and exact. `__C.NSObject` after such a
  protocol's colon is the `NSObject` *protocol* (Swift's `NSObjectProtocol`), spelled the way
  the compiler mangles it. `dump --sections protocols` on an image with no Swift protocols
  reports `__swift5_protos not found` and still lists these.
- **Objective-C protocols after a class's superclass** (`class X: __C.NSObject, M.P,
  __C.NSCopying`) come from the class's Objective-C metadata: a conformance to an `@objc`
  protocol has no Swift conformance record. An extension in the class's own module is folded
  into the class there, so its conformances show in the header too, while
  `extension __C.NSView: M.P {}` is an extension of another module's class (its category).
  Neither shows in `diff`, `evolution` or a snapshot. An image no Swift code went into (its
  `objc_image_info` carries no Swift version, as in every framework from before Swift) prints
  no such extension. In an image with Swift, the categories its Objective-C code declares
  print the same way: the linker merges the categories of one class, so
  `extension __C.NSString: __C.NSPasteboardWriting, …` from AppKit can list protocols the
  Objective-C headers adopt. Check a header before reading one as Swift's.
- **`@objc(Name)` above a class** is the name the Objective-C runtime knows it by, and matters
  even when it equals the Swift name (`@objc(NSScrollPocket) class NSScrollPocket`): without it
  the runtime name would be the `_TtC…` mangling. That is also the class name `objc` headers
  and `-[Class selector]` comments use. **`@_objcRuntimeName(Name)`** is the same fact on a
  class with no Objective-C ancestor, where `@objc` would not be legal Swift (mostly the
  standard library) — not a typo.
- **A declaration under a comment like `// Visitor #1 in Holder.countValues()`** is a type
  declared in a function or closure body. `interface` keeps it nested in the enclosing type
  and prints its bare name wherever it is referenced (nothing outside the body can spell it),
  so two methods' `Visitor`s are two declarations that only the comment tells apart; their
  conformance extensions carry the compiler's full name
  (`extension Visitor #1 in M.Holder.countValues() -> Any: P`), and `dump` declares the type
  under that full name. **`(Visitor in $1a2b3c)`** is such a type in a binary stripped of every
  record of its function: the `$` number is the address of the anonymous context descriptor
  that wraps it — the runtime's own spelling — not a private discriminator.

## 10. `hierarchy`

```bash
swift-section hierarchy NSButton --uses-system-dyld-shared-cache -n AppKit
swift-section hierarchy SwiftUI.NSHostingView --protocols --uses-system-dyld-shared-cache -n SwiftUI
swift-section hierarchy MyApp.SidePanel /path/MyApp --json -o side-panel.json
```

- **The type name comes first, then the usual image arguments.** The name is a runtime name
  (`NSButton`), a mangled name, a qualified name (`SwiftUI.NSHostingView`) or a type's own name
  (`NSHostingView`), compared exactly. Every type of that name is printed, blocks separated by an
  empty line: `NSObject` is a class and a protocol.
- First line the type, then one level per two spaces; the second column is the declaring image.
  A line starting with `protocol` is a protocol, any other a type or superclass. A class lists its
  adopted protocols only with `--protocols`; protocols, structs and enums always list theirs.
- **`-` in the image column is "declaring image not found", not "no superclass"**: a standalone
  file's chain can stop there. stderr names the type; pass its image with
  `--dependency-search-path`. The exit status stays 0. A name the image does not have is an
  error (exit status 1) listing the images searched.
- The name is looked up in the image given, never in its dependencies; a type it merely refers to
  is found. For an Objective-C protocol the column names the image whose copy was read — every
  image compiled against a protocol carries one — not the framework that owns it.
- A level lists the protocols the images that were read record for the type: the declaring image's
  first, then those the other ones add by an extension or a category. One added by an image nothing
  led to is not there. A protocol can appear twice for one type, on its own and under a protocol
  refining it: the compiler records the implied conformance as well.
- Every image it reads is indexed in full, one at a time, and `--protocols`, a struct or a protocol
  can pull in more (libswiftCore, SwiftUICore). Measured on macOS 27.2 with a release build: 5 s for
  `NSButton`, 10 s for `SwiftUI.NSHostingView`, which reads SwiftUI, AppKit and libobjc.
- The product is on stdout, progress and warnings on stderr. `--json` gives `formatVersion`,
  `searchedImagePaths`, `results` (`type` and nested `nodes`); a missing `imagePath` is the `-`.

## 11. `relationships`

```bash
swift-section relationships NSView --uses-system-dyld-shared-cache -n AppKit --search-image SwiftUI
swift-section relationships NSTableViewDataSource --recursive --uses-system-dyld-shared-cache -n AppKit
swift-section relationships MyApp.Panel /path/MyApp --search-image /path/Kit.framework/Kit --json
swift-section relationships NSControl --uses-system-dyld-shared-cache -n AppKit --search-entire-cache --json -o controls.json
```

- The opposite of `hierarchy`: a class's direct subclasses, a protocol's conforming types. The type is
  named the same way and comes first, and every type of the name gets a block headed by its kind.
- **Without `--search-entire-cache` it searches the images you name and no others, by default one.** The images they link are not
  added, so "No subclasses in the image searched" says nothing about the rest of the system. The first
  line of the output (`searchedImagePaths` in the JSON) lists what was searched; repeat that list when
  you report an answer. Add images with `--search-image`, repeatable.
- `--search-image` takes a bare name only when the image comes from a cache, and looks it up there as
  `-n` does. Anything with a slash is a path: the install path of an image of that cache, else a file.
  A name beside a standalone file is a usage error (exit status 64); an image that is not found is an
  error (1), before anything is indexed.
- **`--search-entire-cache` answers for the whole system**: every image of the cache the named image
  comes from (which one you name does not matter then, but one is required), or for a standalone file
  that file and the running system's cache. It takes minutes (7 to 9, and 600 MB of memory, for the
  4,115 images of macOS 27.2 on an M3 Ultra; longer on a slower Mac). Run it in the background, write the
  result with `-o`, and query the JSON instead of searching again. Together with `--search-image` it is
  a usage error (64). When a few images will do, name them instead.
- With it the first line has a count and the cache's path, not the names. If it ends in
  `; N more could not be read in full`, the answer may lack types of those N images, a standalone file
  you named among them: stderr names them, and the JSON has them in
  `searchedDyldSharedCache.incompletelyReadImagePaths`. Progress on stderr is a line per hundred images.
- **Without `--search-entire-cache`, here and in `hierarchy`, an image not read in full shows on stderr
  at most**: `warning: … could not be read in full: …` for its Objective-C lists, and nothing for most
  of its Swift ones. Neither the first line nor the JSON says so. A sound image is read in full; take an
  answer about a damaged or truncated one as possibly incomplete.
- An `-o` path that cannot be written is an error (1) before anything is indexed.
- The type need not be declared in an image searched, only referred to by one: `NSObject` with
  `-n AppKit` works, and its header says `not declared in the image searched`. A name no image has is an
  error (exit status 1) that lists the images searched, or gives only their number when there are
  more than 20, as with `--search-entire-cache`.
- `--recursive` goes on to the subclasses of the subclasses. For a protocol it lists, under each
  protocol, first the conforming types and then the protocols refining it (lines starting with
  `protocol`), so a type can appear at several places.
- **A conformance is what the metadata records, not what follows from it.** A type conforming to a
  protocol that refines the one asked about is listed only if it has a record for the latter too. The
  compiler writes one for a Swift conformance; an Objective-C class lists only the protocols it was
  declared with. For an Objective-C protocol use `--recursive` and read the refining protocols as well.
- A struct or enum has neither relationship; the block says so and the exit status is 0. In the JSON
  look at `type.kind`: its `nodes` are empty as they are for a class without subclasses.
- There is no `--dependency-search-path` here: the answer takes nothing from a dependency (a warning that opening a Swift 4.2 file missed one for a constraint can be ignored). Every image searched is indexed
  in full, one at a time, so each costs what it costs `hierarchy` (§10).

## 12. `members`, and `interface --type`

```bash
swift-section members NSHostingView --uses-system-dyld-shared-cache -n SwiftUI
swift-section members NSView --member layout --json -o layout.json --uses-system-dyld-shared-cache -n AppKit
swift-section interface --type NSHostingView --uses-system-dyld-shared-cache -n SwiftUI
```

- Both look the name up as `hierarchy` does (§10), in the named image alone, and take every type of
  that name. **Of another image's type they show what the named image adds to it**: `NSView` with
  `-n SwiftUI` gives SwiftUI's extensions and categories, not AppKit's class. Name the image declaring
  the type to see the type.
- `members` prints a block per type and in it the type's own members first, then each extension under
  its header and each category under `@interface Class(Category)`. A line is
  `<address>  <what it is>  <member>`: `func`, `init`, `getter`, `setter`, `modify`, `read`,
  `deinit`, `method`, with `static` in front of a type-level one.
- **A class Objective-C knows has two blocks, `(Swift class)` and `(Objective-C class)`.** An `@objc`
  member is in both, at two addresses: the Swift body, and the thunk Objective-C calls. For a breakpoint
  every caller hits, use the Swift one.
- A class's `init` is the function that allocates, which callers reach; the one a subclass calls
  (`…fc` in `nm`) is not listed. A class's `deinit` has a second line, `destructor`, the body the source
  wrote. For an Objective-C property the `getter` line repeats a `method` line's address.
- **A `storage` line is where a stored `static` property's value lies: data**, so do not disassemble it
  or set a breakpoint there.
- **A member that is not listed may still exist**: one without code is left out, as a protocol's
  requirement, or a stored property whose accessors were inlined away. Read the declaration with
  `interface --type` before concluding that a member is gone.
- Two members can have one address: the linker folds functions with identical code.
- Addresses are unslid. For a cache image they are the cache's, so they fit `lldb`, IDA and
  `swift-disassembler` only for the same cache build.
- `--member` compares with the name as printed, parameter labels included (`init(rootView:)`), or an
  Objective-C selector; it is a substring, ignoring case. A type with nothing to list is printed alone,
  with a warning on stderr and exit status 0.
- `interface --type` leaves out the imports and the image's global functions and variables; every other
  flag works as for the whole interface. For a class written in Objective-C alone it fails (exit
  status 1) and names the `objc interface` command that prints the header.
- Both index the whole image first, which is most of the time they take. When several types of one
  image are wanted, one whole `interface -o` is cheaper than a run per type.

## 13. Where the details live

The repository is [MachOSwiftSection](https://github.com/MxIris-Reverse-Engineering/MachOSwiftSection).

| Need | Read |
|---|---|
| Worked examples of every subcommand and flag | its `README.md`, section "swift-section CLI Tool" |
| How to read an enum-layout comment | `Documentations/SwiftEnumLayout.md` (`_zh` companion) |
| Writing supplementary `.apinotes` for a private framework | `Documentations/SupplementaryTypeMappings.md` |
| The `objc` subcommands in full, including the snapshot / diff / evolution workflow | `Documentations/ObjCCommandLine.md` (`_zh` companion); the traps are in `references/objc.md` beside this file |
| What each flag does, authoritatively | `swift-section <subcommand> --help` (and `swift-section objc <subcommand> --help`) — generated from the code, so it cannot drift |
