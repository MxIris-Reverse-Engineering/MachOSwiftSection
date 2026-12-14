# Annotated disassembly against Hex-Rays pseudocode

Measures what an agent gets from reading a function as `swift-section disassemble` prints it — in the aligned style and, since evolution proposal [`compact-annotated-disassembly`](../../Documentations/Evolutions/0121-compact-annotated-disassembly.md), in the compact one (`--compact`) — against reading it as Hex-Rays pseudocode through the idalib MCP server's `decompile` tool: how long each is, and how many of the function's calls, selectors, strings and class references each names correctly, names wrongly or leaves out. It is step 13 of evolution proposal [`function-catalog-and-annotated-disassembly`](../../Documentations/Evolutions/0118-function-catalog-and-annotated-disassembly.md), and its numbers go into the vision [Reverse engineering without IDA](../../Documentations/Visions/ReverseEngineeringWithoutIDA.md), where they decide whether the `reverse-engineering` skill switches its default from pseudocode to annotated disassembly.

## Samples

About 40 functions, picked once by `select_samples.py` (seeded) and kept in `samples.json`:

| Group | Source | IDA database | Functions |
|---|---|---|---|
| AppKit | archived macOS 27.2 dyld shared cache | `AppKit+UIKitCore+UIKitMacHelper+UpdateCycle.i64` beside it | 15 Objective-C methods: 2 returning `NSRect`, 2 with `@try`/`@catch` (callers of `_objc_begin_catch`), 2 with seven or more arguments, 9 drawn by size |
| SwiftUICore | the same cache | `SwiftUICore.i64` | 15 Swift functions: 2 returning four doubles (`EdgeInsets`, `CGRect`), 13 drawn by size |
| Foundation | the same cache | `Foundation.i64` | 5 C functions: `__NSKeyValueObservationInfoCreateByRemoving` (an `@catch` that unlocks and rethrows), 4 drawn by size |
| ControlCenter | `/Volumes/RE/ControlCenter/27.2/ControlCenter`, arm64e (UUID `885273CF-C396-3570-834A-4A4048452FD9`), no local symbols | `ControlCenter.i64` beside it | 5: `0x1000ef31c` (a `CGFloat` getter whose last addition Hex-Rays drops), 4 drawn by size |

The size ranges are 16–200, 200–1,200 and 1,200–6,000 bytes. There is no SwiftUI or CoreFoundation database for 27.2, so SwiftUICore (where most of SwiftUI's code lives) and Foundation's C functions stand in. A drawn function that disassembles to mostly `udf` / `.long` is data in `__text` and is replaced. Override the paths with `ANNOTATED_DISASSEMBLY_MEASUREMENT_CACHE` and `ANNOTATED_DISASSEMBLY_MEASUREMENT_CONTROL_CENTER`; delete `samples.json` to pick again.

## Running

```sh
SWIFT_SECTION=/path/to/release/swift-section Scripts/AnnotatedDisassemblyMeasurement/run_all.sh
```

Needs a release `swift-section` with `functions` and `disassemble --compact`, IDA Pro 9.4 with Hex-Rays, the `ida-pro-mcp` plugin installed for Claude Code (its Python has `idapro`; or set `IDA_PYTHON`), `otool` and the system `python3`. Everything is written to `ANNOTATED_DISASSEMBLY_MEASUREMENT_WORK` (default `/tmp/annotated-disassembly-measurement`).

| Script | What it does |
|---|---|
| `select_samples.py` | Picks the functions into `samples.json` (only when the file is missing). |
| `collect_swift_section.py` | `disassemble --function` per function: the text three times and the `--compact` text three times (each must be identical; the median times are kept, in `timings.json` and `compact-timings.json`), and the JSON. |
| `collect_hexrays.py` | Opens an APFS clone of each database without auto analysis, decompiles each function with the MCP plugin's own functions (so the text is what the tool returns, page by page), walks the decompiled tree, and lists IDA's code and data references from each instruction. The clone is closed without saving and deleted; the script stops if the database itself changed. |
| `ground_truth.py` | Merges the two analyses into the facts each function states (see below). |
| `score.py` | Scores both readings and writes `report.md`. |

## How the ground truth is built

A fact is a call to another function (keyed by the symbol it reaches through any stub), a selector (a `_objc_msgSend$…` stub called, or a selector loaded), a string (C or `CFString`, by its characters) or an Objective-C class reference. Two independent analyses state facts at each instruction: swift-section's (`disassemble --json`) and IDA's disassembler (its references, not the decompiler being measured); for ControlCenter, `otool -tV`'s call annotations are a third.

- Both state the same key → a fact. A call both reach at the same final address is one fact even when they name it differently: an address can carry several symbols (`_objc_release` and `_objc_release_x0`, functions identical code folding merged), and any of them is a correct name. For calls, otool settles a disagreement by siding with one.
- IDA also resolves a message send to the method it expects to run (`-[NSWindow windowRef]` beside `_objc_msgSend$windowRef`); that corroborates the selector and is never a fact of its own. An address built by an `add` and loaded through by the next `ldr` is one reference, though both lines carry it.
- Only swift-section states it, at an instruction IDA leaves out of the function or about an address the database does not map (libobjc's selector strings, the cache's shared stubs) → a fact on its word alone, listed in `single-source-facts.tsv` for spot checks.
- Anything else goes to `needs-adjudication.tsv` and stays out until `adjudications.tsv` gives a verdict: `accept <key>` or `reject`. A run is final only when nothing awaits adjudication; `report.md` says so at the top otherwise.

## How the readings are scored

- **swift-section**: the fact's instruction line must state the ground truth's key and its comment must show it.
- **swift-section, compact text**: the same rule on the compact text's line. A compact line starts with its instruction's offset into the function (`+0x1c`), so the fact's line is the one starting with the fact's address less the function's start (the start the header prints and the JSON carries); the comment after its ` ; ` must show the key. A fact whose comment sits on another line, or whose line is missing, counts as missing. This column is scored apart and changes neither of the other two; `details.tsv` gives each fact's outcome in all three readings.
- **Hex-Rays**: a call or object of the decompiled tree referring to the fact's address is judged by what Hex-Rays prints: the right name (any symbol of the address a call reaches), another name (wrong), or an address such as `sub_…`, `MEMORY[…]`, `unk_…` or IDA's made-up string name `cfstr_…` (missing). A fact nothing refers to by address can be matched by name — Hex-Rays reached the function another way, or wrote a `_objc_msgSend$<selector>` stub as `objc_msgSend(receiver, "<selector>")`; otherwise it is missing. Strings, selectors and classes the pseudocode prints that no fact accounts for are counted apart: that is where a name read from the wrong address would show.
- **Length**: characters and lines of the text (aligned and compact), tokens approximated as characters / 4. For Hex-Rays, the code with the tool's default `/*0x…*/` line addresses, the code without them, and the JSON of every page the tool returns.
- **Structural errors**: found by hand. `score.py` lists candidates in `structural-candidates.tsv` — an `objc_begin_catch` call missing from the pseudocode, an Objective-C prototype with fewer arguments than its selector, floating-point registers past the first set before a `ret` while the prototype returns one value at most, `d0` set before a `ret` while the prototype returns no floating-point value, facts after IDA's end of the function, a failed decompilation — and `structural-verdicts.tsv` records `confirmed` or `rejected` for each.

## Results

2026-12-13, `swift-section` 0.28.0 (the `next` branch, release build) against IDA Pro 9.4 through `ida-pro-mcp` 0.1.0, on JHs-Mac-Studio-Ultra. 945 facts: 898 both analyses state, 45 swift-section alone states in exception landing pads IDA leaves out of the function, 2 adjudicated.

| | swift-section disassemble | swift-section disassemble --compact | Hex-Rays through MCP decompile |
|---|---|---|---|
| facts named correctly | 945 (100%) | 945 (100%) | 870 (92.1%) |
| facts named wrongly | 0 | 0 | 1 — IDA names a shared selector stub `-[NSColor _setAsSystemColor]_0`; it sends `set` |
| facts missing | 0 | 0 | 74 — 45 in exception landing pads, 7 in one function Hex-Rays fails to decompile, 8 `__stack_chk_fail` calls left out, 7 strings shown only as `cfstr_…`, 7 others |
| structural errors | - | - | 6 of 40 functions: 2 `@catch` blocks gone, 3 floating-point returns collapsed to one `double` or lost, 1 failed decompilation |
| characters | 311,400 (1.46× Hex-Rays) | 220,663 (1.04× Hex-Rays) | 212,963 with the tool's line addresses |
| approximate tokens | 77,850 | 55,165 | 53,240 with the tool's line addresses, 42,927 without, 64,785 for the whole response (42 calls) |
| median time per function | 0.16 s (a process, nothing to build) | 0.16 s | 0.01 s after opening the database (2–16 s), building it not counted |

Hex-Rays got both `NSRect`-returning Objective-C methods and both seven-argument methods right, and named 315 of 316 selectors — a `_objc_msgSend$<selector>` stub reads as `objc_msgSend(receiver, "<selector>")`. swift-section's 100% is partly by construction, its analysis being one of the two the ground truth rests on: what it shows is that it misses and misnames nothing IDA's disassembler finds. Not measured: how readable the control flow is, where pseudocode is stronger, and indirect calls through a vtable or witness table, which neither names. After seeing these numbers the maintainer kept the `reverse-engineering` skill's default as it is for now.

The compact column was measured on 2026-12-13 with the `feature/compact-annotated-disassembly` branch's release build, on the same samples and ground truth; the aligned and Hex-Rays columns came out unchanged. The compact text has as many lines as the aligned one and states every fact on the line at the fact's offset.

On 2026-12-14 the swift-section columns were measured again with the `feature/annotated-disassembly-exceptions-and-branch-sources` branch's release build (evolution proposal `annotated-disassembly-exceptions-and-branch-sources`), which adds the position notes — `landing pad for …`, `try until …`, `from …` — and keeps a long string's tail. The Hex-Rays outputs of the 2026-12-13 run were reused: the databases and samples are the same, so only `collect_swift_section.py`, `ground_truth.py` and `score.py` ran. Both texts still name all 945 facts, none wrong or missing; the notes lengthen them:

| | swift-section disassemble | swift-section disassemble --compact |
|---|---|---|
| characters | 340,212 (was 311,400) | 236,396 (was 220,663) |
| against Hex-Rays with line addresses | 1.60× (was 1.46×) | 1.11× (was 1.04×) |
| against the whole Hex-Rays response (259,139) | 1.31× | 0.91× |

