# `functions` and `disassemble`

Two subcommands that read arm64 machine code, like `refs` and `symbolicate`, and take the same
inputs: a whole dyld shared cache (an archived one, another device's, or the running system's,
read from its files) or a set of standalone Mach-O files read together. `functions` lists an
image's functions; `disassemble` prints one function's instructions with names written into
the text. No IDA, no database to build, nothing loaded into a process.

```bash
# Every function of one image of the running system's cache
swift-section functions --uses-system-dyld-shared-cache --in-image Foundation

# Only the functions nothing names, each with who calls it and who takes its address
swift-section functions --uses-system-dyld-shared-cache --in-image Foundation --unnamed-only --limit 20

# Find the exact spelling of a name before handing it to --name
swift-section functions --uses-system-dyld-shared-cache --in-image Foundation --matching BundleCache

# Disassemble by name: the name as the image spells it, or as it prints demangled
swift-section disassemble --uses-system-dyld-shared-cache --in-image Foundation \
  --name '-[NSOperation start]'

# Disassemble the function holding an address (any address inside it, not only its start)
swift-section disassemble --uses-system-dyld-shared-cache --function 0x180f035a0

# The same, laid out compactly: offsets instead of addresses, about 30% shorter
swift-section disassemble --uses-system-dyld-shared-cache --function 0x180f035a0 --compact

# An archived cache, several functions at once, as JSON
swift-section disassemble --dyld-shared-cache /Volumes/DyldSharedCaches/macOS/27.2/dyld_shared_cache_arm64e \
  --in-image AppKit --name '-[NSWindow makeKeyAndOrderFront:]' --name '-[NSWindow orderOut:]' --json

# An app's files; a fat file needs -a
swift-section disassemble Foo.app/Contents/MacOS/Foo -a arm64e --function 0x100004a10
```

Flags: `--in-image` (repeatable, a path or a file name) narrows the images; `--function
<address>` and `--name <name>` (both repeatable) pick what `disassemble` prints; `--matching`,
`--unnamed-only` and `--limit` filter `functions`; `--mangled-names` prints Swift names as the
symbol table spells them; `--compact` lays `disassemble`'s text out compactly (see "The compact
layout"); `--json` prints one document. `swift-section <subcommand> --help` is the authority.

## What a `functions` line says

```
0x180f00310   1864  symbol   Foundation.BundleCache.State.main()
0x180bff334   1344  symbol   -[NSOperation start]
0x180bcf260     76  -        (address taken in ___NSMapTableCallback)
0x180c1dad0    512  -        (only called from __qfqp2_performParsing)
```

- **address** — the function's first instruction, unslid. When more than one image is listed,
  the image's file name follows it.
- **size** — bytes up to the next function start (see "Things that will bite").
- **name source** — `symbol` (the symbol table or the export trie, not told apart), `objc` (an
  Objective-C method list), `swift` (Swift metadata: a metadata accessor, a vtable
  implementation), `-` (nothing names it).
- **name** — a Swift name demangled with its module (`Foundation.BundleCache.State.main()`; the
  standard library's without `Swift.`, argument types left out), an Objective-C method as
  `±[Class selector]`, anything else as the symbol table spells it, leading underscore included.
  A function nothing names shows its **context** in parentheses instead:

| Context | Means |
|---|---|
| `only called from X` | exactly one function calls or tail-calls it, and nothing takes its address — typical of a hot/cold-split `.cold.N` part or a static helper |
| `called from 4 functions: A, B, C, …` | the first three callers by address, then `…` |
| `address taken in X` | X builds its address — typical of a block's invoke function (X builds the block) or a callback X hands on |
| `called from X; address taken in Y` | both; `only` is dropped, since whoever holds the address may call it too |
| `no caller found` | nothing in the image calls it or takes its address in code: called through a table in data (a method list, a vtable, a global block literal), or dead |

An unnamed caller prints as its address. The context is a fact about the code, never a claim:
the tool does not say "this is a `.cold` part" or "this is a block". A function nothing names is
not exported, so its callers are in the same image; working the contexts out scans that whole
image, which `functions` does only when it prints an unnamed function.

A one-line summary goes to stderr: how many functions, in how many images, and how many were
reported when `--limit` cut the list.

## What `disassemble` prints

```
-[NSOperation start]  Foundation  0x180bff334  1344 bytes  (symbol)
0x180bff334  pacibsp
0x180bff358  adrp  x8, 0x1e01cc000
0x180bff35c  ldr   x8, [x8, #0x7f0]          ; slot -> ___stack_chk_guard
0x180bff374  b.eq  0x180bff79c
0x180bff39c  bl    0x18800edd0               ; _objc_msgSend$isReady; -[NSOperation isReady]
0x180bff3b0  ldr   x20, [x8, #0x9f8]         ; class NSString (GOT slot)
0x180bff3b8  add   x1, x8, #0x7d0            ; selector "start"
0x180bff3c0  bl    0x180d82f80               ; __NSMethodExceptionProem
0x180bff3cc  add   x2, x2, #0x2e0            ; @"%@: receiver is not yet ready to execute"
0x180bff438  add   x16, x16, #0xe08          ; &___iop_start_block_invoke
```

(Lines picked out of one function.) The header is the display name, the image's file name, the
start, the size, and where the name came from (`symbol`, `ObjC method table`, `Swift metadata`).
A function nothing names is headed `0x180bcf260  Foundation  76 bytes  (no name; address taken
in ___NSMapTableCallback)` — the same context phrase `functions` prints. Then one line an
instruction: its address, Capstone's mnemonic and operand text, and a comment after `;`.

**The operand text is Capstone's, never rewritten** (`--compact` makes one exception, below) —
a branch's or a call's target stays the address Capstone prints (`bl    0x18800edd0`,
`b.eq  0x180bff79c`), like `otool -tV`. The comment names it first:

| The target lands | The comment starts with |
|---|---|
| inside this function | nothing on this line — the line it lands on starts with that address and lists this branch in its `from …` note |
| at another named function's start | its display name (`__NSMethodExceptionProem`, `Foundation.BundleCache.State.main()`) |
| inside another named function | `name+0x10` |
| on a stub, a stub island, a cache-shared stub | where the chain ends: the function's name, the imported symbol by its display name (`_objc_retain`, `print(_:separator:terminator:)`), or `_objc_msgSend$<selector>` for a selector stub, as the linker names it |
| in a function nothing names | nothing — the address in the operands is the one to hand to `functions`, `refs --function` or `disassemble --function` |
| nowhere mapped | `unmapped` |

A call to a Swift type's metadata accessor reads `type metadata accessor for Foundation.URL`;
the `type Foundation.URL` the scan recorded there is not said again.

**The comment says what every other address is.** What the cross-reference scan recorded at
that instruction comes first (it knows the language), then, if it recorded nothing, what the
address itself is. Several facts are joined with `; `, duplicates dropped.

| Comment | Means |
|---|---|
| `-[NSOperation isReady]`, `+[NSThread threadPriority]` | a message send and the method it reaches; the class is known from the receiver (`self` of an Objective-C method, a class literal) |
| `-[? setTotalUnitCount:]` | a send whose receiver is not known — the selector is exact, the class is not |
| `-[super init] above NSObject` | a `super` send, and the class the lookup starts above |
| `selector "start"` | a selector: a selref load, or — inside a dyld cache, whose builder rewrote selref loads — the address of the selector string itself |
| `class NSString (GOT slot)` / `class _NSOperationQueueProgress` | an Objective-C class, read from a slot or its address built directly |
| `type Foundation.URL` | a Swift type's metadata or descriptor |
| `ivar NSWindow._frame` | an instance variable's offset variable |
| `"…"`, `@"…"` | a C string, a `CFString` constant; control characters escaped; whole up to 120 characters, a longer one cut to its first 80 and last 40 around `…`, so a path keeps its file name |
| `&name` | the address of a function is taken (a block's invoke function, a callback) |
| `slot -> name` | a load from a pointer slot (GOT, lazy pointer) and what it holds: a function, an imported or data symbol |
| `protocol NSCopying` | a protocol reference |
| `_kCFAllocatorDefault+0x8` | the nearest symbol in the same section, and the offset past it |
| `store _gCounter+0x8` | a store through a built address: the variable written |
| `indirect: offset 0x18, discriminator 0x1234` | a call through a register: what the call site shows — the load's offset, the pointer-authentication discriminator — never the callee |
| `unmapped` | an address no image maps |

**After those, the notes of the line's position**: where exceptions land and which branches
reach it. They come last in the comment, in this order:

| Note | Means |
|---|---|
| `landing pad for 0x18a4811d8..<0x18a4811e0: catch all` | this instruction is a landing pad: the ranges whose exceptions land here (half-open), then what it does with the exception — `cleanup` (destructors, an unlock; unwinding then resumes), `catch all`, `catch NSException` or `catch id` (an Objective-C `@catch`), `catch __ZTISt13runtime_error` (C++ type information, mangled like every C++ name of this text), `exception specification` — several in the order the personality routine tries them. Ranges the pad handles differently get a note each |
| `try until 0x18a4811e0 -> landing pad 0x18a481220` | this instruction starts a range: an exception thrown before the end (exclusive) lands at that pad. A pad outside the function reads `0x… (name+0x10)` |
| `from 0x18a4811e4, 0x18a481228` | the branches inside this function that reach this instruction, by address. A call, a branch from another function, falling through and a jump table (`br xN`) are not listed |

The ranges come from the function's language-specific data area (`__gcc_except_tab`), found
through `__unwind_info`, or the `__eh_frame` entry of a function unwound through DWARF; a range
whose exceptions pass through the function untouched is not shown. Pure Swift code has none. A
landing pad is code nothing branches to, so without these notes it looks dead:

```
0x18a4811d8  mov   x0, x19                   ; try until 0x18a4811e0 -> landing pad 0x18a481220
0x18a4811dc  bl    0x19010ced0               ; _objc_release
0x18a4811f0  adrp  x1, 0x18b81d000           ; try until 0x18a481200 -> landing pad 0x18a481234; from 0x18a4811e4, 0x18a481228
0x18a481208  ldp   x29, x30, [sp, #0x20]     ; from 0x18a481194
0x18a481220  bl    0x19010cd00               ; _objc_begin_catch; landing pad for 0x18a4811d8..<0x18a4811e0: catch all
0x18a481234  mov   x19, x0                   ; landing pad for 0x18a4811f0..<0x18a481200: cleanup
```

(Lines picked out of `+[NSColor disabledControlTextColor]`, macOS 27.2's AppKit.)

**The `adrp` line carries no comment**; the line completing it (`add`, `ldr`, `str` …) does, as
`refs` records the reference there. A `.long 0x00201220` line is a word that is no instruction: a
data-in-code range of the image, or a word Capstone cannot decode (`otool` prints some of those as
instructions). Decoding goes on after it.

`--mangled-names` prints every Swift name, in the header and the comments, as the symbol table
spells it (`_$s10Foundation11BundleCacheV…`); without it a Swift name another image exports is
demangled too, wherever it appears (`bl    0x… ; print(_:separator:terminator:)`, `slot -> …`).
Demangled names are simplified, except that an async function's partial functions say which they
are — `(1) suspend resume partial function for __C.NSURLSession.data(from:delegate:)`, `(2) await
resume partial function for …` — so the parts of one async function read apart in `functions` and
in a comment taking one's address. A name counts as Swift by its mangling prefix — `$s`, `$S`, `$e` (embedded Swift), each with
or without the leading underscore, and `_T0`. C and Objective-C names do not change.

## The compact layout (`--compact`)

`disassemble --compact` prints the same header and the same names in about 30% fewer
characters — for a long function, or text handed to an agent. The full `-[NSView
convertRect:toView:]` from macOS 27.2's AppKit, then a few lines of Foundation's
`-[NSOperation start]`:

```
-[NSView convertRect:toView:]  AppKit  0x18a413b98  124 bytes  (symbol)
+0x0 pacibsp
+0x4 sub sp, sp, #0x90
+0x8 stp d11, d10, [sp, #0x60]
+0xc stp d9, d8, [sp, #0x70]
+0x10 stp x29, x30, [sp, #0x80]
+0x14 add x29, sp, #0x80
+0x18 mov v8.16b, v3.16b
+0x1c mov v9.16b, v2.16b
+0x20 mov v10.16b, v1.16b
+0x24 mov v11.16b, v0.16b
+0x28 movi v0.2d, #0000000000000000
+0x2c stp q0, q0, [sp, #0x40]
+0x30 str q0, [sp, #0x30]
+0x34 cbz x0, +0x40
+0x38 add x8, sp, #0x30
+0x3c bl 0x1900375a0 ; -[NSView _transformToView:]
+0x40 ldp q0, q1, [sp, #0x30] ; from +0x34
+0x44 stp q0, q1, [sp]
+0x48 ldr q0, [sp, #0x50]
+0x4c str q0, [sp, #0x20]
+0x50 mov x0, sp
+0x54 mov v0.16b, v11.16b
+0x58 mov v1.16b, v10.16b
+0x5c mov v2.16b, v9.16b
+0x60 mov v3.16b, v8.16b
+0x64 bl 0x190105b30 ; _CGRectApplyAffineTransform
+0x68 ldp x29, x30, [sp, #0x80]
+0x6c ldp d9, d8, [sp, #0x70]
+0x70 ldp d11, d10, [sp, #0x60]
+0x74 add sp, sp, #0x90
+0x78 retab
```

```
+0x40 b.eq +0x468
+0x68 bl 0x18800edd0 ; -[NSOperation isReady]
+0x6c tbnz w0, #0, +0xb0
+0x7c ldr x20, [x8, #0x9f8] ; class NSString (GOT slot)
+0x8c bl 0x180d82f80 ; __NSMethodExceptionProem
+0x244 bl 0x188015060 ; -[? setTotalUnitCount:]
```

What changes from the default layout, and nothing else does:

- **Each line starts with its instruction's offset into the function** — `+0x` and hexadecimal,
  the first instruction `+0x0` — instead of its address. The header's start plus the offset is
  the address `refs`, `symbolicate` and the default layout print.
- **No column is padded**: offset, mnemonic, operands, then ` ; ` and the comment, one space
  between each.
- **A branch or a call into this function is written as the offset it lands on** (`cbz x0,
  +0x40`, `b.eq +0x468`, `tbnz w0, #0, +0xb0`) — the start of the line it lands on. This is the
  only operand text that is rewritten. A target outside the function keeps the address Capstone
  prints, with its name in the comment as before; that address goes to `disassemble --function`
  or `refs --function` as it is. `adrp` pages, immediates and memory operands are never
  touched.
- **A message send's comment names the method alone**: `bl 0x18800edd0 ; -[NSOperation
  isReady]`, where the default layout reads `_objc_msgSend$isReady; -[NSOperation isReady]` —
  the method already carries the selector. The same for `+[X sel]` and `-[? sel]`. A send the
  scan did not recognize keeps the stub's name, `_objc_msgSend$<selector>`.
- **The position notes name the function's own addresses as offsets too**: `try until +0x68
  -> landing pad +0xa8`, `landing pad for +0x60..<+0x68: catch all`, `from +0x6c, +0xb0`.
- **Every other comment is the same**, word for word: strings, `slot -> …`, `class … (GOT
  slot)`, `indirect: …`, the header line.

**Not with `--json`**: the two together are a usage error (exit code 64). The JSON gives each
instruction field by field, and its `text` is always the default layout's line.

## JSON

Field names are a contract; every address is a hexadecimal string, never a number.

`functions --json`:

```json
{
  "functions" : [
    {
      "address" : "0x180bff334",
      "context" : null,
      "displayName" : "-[NSOperation start]",
      "image" : "/System/Library/Frameworks/Foundation.framework/Versions/C/Foundation",
      "name" : "-[NSOperation start]",
      "nameSource" : "symbol",
      "size" : 1344
    }
  ],
  "input" : { "imageCount" : 4115, "systemDyldSharedCache" : "…" },
  "isTruncated" : true,
  "query" : { "images" : [ "Foundation" ], "swiftSymbols" : "demangled", "unnamedOnly" : false }
}
```

`name` is the raw spelling and `displayName` the printed one; both are `null` for a function
nothing names, and `nameSource` is `null` too. `context` is `null` for a named function and
otherwise `{"summary", "callers", "addressTakers"}`, each list of `{"address", "name",
"displayName"}` — `name` and `displayName` as in a row, so a Swift caller has its mangled symbol
in `name` and its demangled name in `displayName`.

`disassemble --json` always has the same top level, one function or many:
`{"query", "input", "functions": [{"function", "instructions", "exceptionRanges"}]}`. `function`
has the shape of a `functions` row. Each instruction:

```json
{
  "address" : "0x180bff39c",
  "mnemonic" : "bl",
  "operandAddress" : {
    "address" : "0x18800edd0",
    "meaning" : { "stub" : { "hops" : [ "0x18800edd0" ], "target" : { "messageSend" : { "receiver" : "unknown", "selector" : "isReady" } } } },
    "role" : "callTarget"
  },
  "operands" : "0x18800edd0",
  "references" : [ { "kind" : "call", "route" : "cacheSharedStub", "site" : "0x180bff39c", "target" : { "messageSend" : { "receiver" : "methodReceiver", "selector" : "isReady" } }, "…" : "…" } ],
  "text" : "0x180bff39c  bl    0x18800edd0               ; _objc_msgSend$isReady; -[NSOperation isReady]",
  "word" : "0x95d03e8d"
}
```

- `operands` is Capstone's text unchanged; `text` is the line the text output prints without
  `--compact`, the same operands followed by the comment. Read names from `text`, registers and
  immediates from either.
- `word` is the instruction word as eight hexadecimal digits.
- `operandAddress` is `null` when the instruction makes no address. `role` is `branchTarget`,
  `callTarget`, `materialized` (`adr`, or `adrp` completed by `add`), `load`, `store` or
  `literalLoad`; `meaning` has the shape of `symbolicate --json`'s.
- `references` has the shape of `refs --json`'s references: what the scan recorded at this
  instruction, in scan order.

`exceptionRanges` lists the function's ranges in table order, `[]` when it has none:

```json
{
  "end" : "0x18a4811e0",
  "handlers" : [ { "kind" : "catchAll" } ],
  "landingPad" : "0x18a481220",
  "start" : "0x18a4811d8"
}
```

A handler's `kind` is `cleanup`, `catchAll`, `catch` or `exceptionSpecification`; a `catch`
also has `"type": {"address", "meaning"}`, `meaning` in the shape of an operand address's. The
branch sources are not in the JSON: each instruction's `operandAddress` already gives its target.

## Things that will bite

- **A dyld shared cache needs `--in-image`** for `functions` (a cache holds thousands of images)
  and for `disassemble --name`; without it the command stops with exit code 64 before opening the
  cache. `disassemble --function <address>` needs none: a cache is one address space. A set of
  files is listed or searched whole without it.
- **`--function` output comes before `--name` output**, whatever the order on the command line —
  the argument parser does not keep the order of two different options. Within each, the order
  given is kept, and a blank line separates two functions.
- **`--name` matches the whole name, never a part**: the name as the image spells it
  (`_CFRelease`, `$s10Foundation…`, `-[NSOperation start]`) or as it prints demangled
  (`Foundation.BundleCache.State.bundle(for:)`). Find the exact spelling with `functions
  --matching <part>` first. A demangled name leaves argument types out, so overloads — and
  generic specializations, which all print as `specialized …<A>(…)` — can share one; the command
  then fails with the candidates' addresses (exit code 64): pick one with `--function`. A name no
  function has fails with exit code 1. `--name` takes a value starting with `-` as is
  (`--name '-[NSOperation start]'`); quote it for the shell.
- **Looking a Swift name up demangles every Swift name of the images searched**: several seconds
  for Foundation in a debug build. An Objective-C name (`-[…]`, `+[…]`) skips that.
- **`--matching` is case-sensitive and matches the name as printed** — demangled, unless
  `--mangled-names` is given, when it matches the mangled spelling. It never matches a function
  nothing names.
- **A function runs to the next function start.** The padding between two functions prints at
  the end of the first, and a function whose start nobody recorded is read as part of the one
  before it.
- **Data inside `__text` reads as a function.** A dyld cache's images carry no data-in-code
  ranges, so a table the compiler placed in `__text` is listed as a function and disassembles to
  nonsense — usually a run of `udf #…` (`0x180bcf260` in macOS 27.2's Foundation, "address taken
  in ___NSMapTableCallback", is one). In a standalone file the image's data-in-code ranges print
  as `.long`.
- **A selector string reads as a C string in JSON.** Inside a dyld cache the builder rewrote
  every selref load into the address of the selector's string in libobjc's `__OBJC_RO`; the text
  says `selector "start"`, but `operandAddress.meaning` is `{"cString": "start"}` — only the
  text says it is a selector.
- **`-[? selector]` is not an error**: the receiver could not be followed to a class. The send
  and the selector are exact.
- **Addresses are unslid**, in and out — the ones IDA, `ipsw` and `dyld_info` show. Standalone
  files each keep their own addresses, so `--in-image` names the file when two hold a function at
  the address given.
- **A fat file needs `-a`**, as everywhere in this tool. Only arm64 / arm64e slices can be read;
  anything else fails with "holds no arm64 code".
- **Not shown, by design or not yet**: the targets of a jump table (`br xN` stays as it is),
  control-flow structure (no basic blocks, no labels beyond `+offset`), and what a data structure
  holds — a method list's IMPs, a global block literal's invoke pointer. Those are why a function
  can read `no caller found`.
