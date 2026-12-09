# Accessor thunk survey

Counts the `accessor function at N` placeholders `swift-section interface` prints for every binary on this Mac that links SwiftUI, and compares two runs line by line. It is the acceptance tool of evolution proposal [`runtime-built-thunk-types`](../../Documentations/Evolutions/draft-runtime-built-thunk-types.md): each step there is measured as a drop in these counts, with no line that read as a type before printing a placeholder or a different type now.

## Corpora

The rules of the 2026-12-09 survey, which counted 247 standalone binaries (133 third-party, 114 system) and 270 cache frameworks on macOS 27.2:

| Corpus | Binaries |
|---|---|
| `third-party` | Executables under `/Applications/**.app/Contents/MacOS/` whose `otool -L` names `SwiftUI.framework`. |
| `system` | The same under `/System/Applications` and `/System/Library/CoreServices`, plus the executables of their app extensions (`*.appex/Contents/MacOS/`). |
| `cache` | Every framework binary of `/System/Library/Frameworks` and `/System/Library/PrivateFrameworks` (`Versions/A/<name>`, or `<name>` for a shallow bundle) whose `dyld_info -dependents` names `SwiftUI.framework`, read out of the host's dyld shared cache. |

A standalone binary is rendered with `interface -a arm64e`, or `-a arm64` without an arm64e slice; one with neither is listed as `SKIP`. A cache image is rendered with `interface --uses-system-dyld-shared-cache -p <path>`.

## Running

```sh
# What a corpus holds, without rendering anything
Scripts/AccessorThunkSurvey/survey.py --corpus third-party --corpus system --corpus cache --list > /dev/null

# A survey
Scripts/AccessorThunkSurvey/survey.py --corpus third-party --corpus system --corpus cache \
    --cli <release swift-section> --output-directory <new run>

# A survey compared with an earlier one, or two finished runs compared
Scripts/AccessorThunkSurvey/survey.py --corpus third-party --cli <swift-section> \
    --output-directory <new run> --compare <earlier run>
Scripts/AccessorThunkSurvey/survey.py --output-directory <new run> --compare <earlier run>
```

Use a release build of the CLI. The renders run eight at a time at most (`--jobs`, default 8): a SwiftUI-heavy interface takes one to two gigabytes. A render that runs past `--timeout` seconds (default 600) is recorded with exit code 124. The whole survey takes about half an hour on the 28-core Mac Studio.

Standard library only; Python 3.9 or later (on a non-interactive ssh session to a Mac Studio, `/usr/bin/python3` is 3.9 and `/opt/homebrew/bin/python3.14` is the newer one).

## Output

`<corpus>.tsv` holds one row per binary, tab-separated, without a header — the columns the first survey's `one.sh` wrote:

| Column | Meaning |
|---|---|
| 1 | Path |
| 2 | Architecture rendered, `cache`, or the slices of a skipped binary |
| 3 | Exit code (`SKIP` for a skipped binary, 124 after a timeout, 128 + the signal after a crash) |
| 4 | Seconds |
| 5 | Lines with a placeholder |
| 6 | Placeholders — the number the proposal's targets count |
| 7 | Lines with an unexpanded `@_opaqueReturnTypeOf(` |
| 8 | Lines with an availability branch comment (`or later:`) |

`outputs/<path with / and spaces as _>.swift` is each interface, `.err` its standard error.

## Comparing

`--compare` diffs each binary's interface with the earlier run's and sorts every changed line by its unread references — placeholders and unexpanded `@_opaqueReturnTypeOf(` together, so that an opaque type the interface now expands counts as a reading gained:

| Category | The line |
|---|---|
| `resolved` | carries fewer unread references than before, and differs nowhere else |
| `regressed` | carries more unread references than before |
| `retyped` | differs outside the unread references it had — a type changed, whether or not a placeholder stayed or resolved beside it |
| `still-placeholder` | carries as many unread references, and differs nowhere else (a placeholder's address, the generic arguments of an unexpanded opaque type) |
| `added` / `removed` | has no counterpart in the other run (a branch comment the reader now writes) |

"Differs nowhere else" is judged with the unread references masked: the old line, each `accessor function at N` and each `@_opaqueReturnTypeOf("…", N) __<…>` taken out, must reappear in the new line piece by piece, in order, with anything — a type, or an unread reference still — where the references were.

It prints the placeholder totals, one line per binary that changed, and every `regressed` and `retyped` line in full, and exits 1 when there is any: those are the two changes the proposal must never make.

The judgment is per paired line. A hunk pairs its removed and added lines in order, and the surplus of either side is `added` or `removed` whatever it holds: a reader that writes a branch comment more, or one fewer, is the normal case, so a whole line that appears or disappears does not fail the comparison — read those in the report.

A binary whose lines cannot be judged fails the comparison too, and is listed again at the end of its corpus with the reason. It exits 1 when a binary:

- rendered with exit code 0 before and with any other now — a crash (`139`), a timeout (`124`), a skip. Its interface may be cut short, which only looks like fewer placeholders;
- exited nonzero in both runs and printed a different interface — a render that stopped earlier this time loses lines, which read as removed;
- is in one run only;
- has no interface file in one of the runs.

A corpus fails it the same way when one run has no `<corpus>.tsv` for it. Without `--corpus`, every corpus either run holds is compared, so a corpus the new run never surveyed is reported rather than passed over; when no corpus could be compared at all — the new run's directory is missing or empty — it exits 2.

A binary that exited nonzero before and zero now is listed or left out as its lines decide, and does not fail the comparison; neither does one that exited nonzero in both runs with the same interface.

## Tests

```sh
python3 Scripts/AccessorThunkSurvey/test_survey.py
```

They drive the counting and the comparison over hand-written interfaces. Run them after touching either.
