#!/usr/bin/env python3
"""Counts the accessor thunks `swift-section interface` leaves unread.

Renders the interface of every binary of a corpus that links SwiftUI and
counts the `accessor function at N` placeholders each one prints, then — with
--compare — sets the result beside an earlier one, line by line. It is the
acceptance tool of evolution proposal `runtime-built-thunk-types`; see
README.md beside this file.

Usage:
    Scripts/AccessorThunkSurvey/survey.py --corpus third-party|system|cache [--corpus ...]
        --cli PATH --output-directory DIR [--jobs N] [--timeout SECONDS]
        [--compare OLD_DIR]
    Scripts/AccessorThunkSurvey/survey.py --corpus ... --list
    Scripts/AccessorThunkSurvey/survey.py --output-directory DIR --compare OLD_DIR

Corpora (the 2026-12-09 survey's rules):
    third-party  executables under /Applications that link SwiftUI: every
                 file with an execute bit under `*.app/Contents/MacOS/`.
    system       the same under /System/Applications and
                 /System/Library/CoreServices, plus their app extensions'
                 executables (`*.appex/Contents/MacOS/`).
    cache        every framework binary of /System/Library/Frameworks and
                 /System/Library/PrivateFrameworks (`Versions/A/<name>`, or
                 `<name>` for a shallow bundle) whose `dyld_info -dependents`
                 names SwiftUI.framework, read out of the host's dyld shared
                 cache.

Each corpus writes `<corpus>.tsv` into the output directory, one row per
binary: path, architecture (or `cache`), exit code, seconds, lines with a
placeholder, placeholders, lines with an unexpanded `@_opaqueReturnTypeOf(`,
lines with an availability branch comment (`or later:`). A standalone binary
with neither an arm64e nor an arm64 slice is listed with `SKIP` and not
rendered. The interfaces themselves go to `outputs/`, which --compare reads.

--compare exits 1 when a line that read as a type before prints a
placeholder now, or reads as a different type: the two changes the proposal
must never make. It exits 1 as well when a binary that rendered cleanly
before does not now (a crash, a timeout, any nonzero exit — its output may
be cut short, which only looks like fewer placeholders), when a binary is
in one run only, when a run lacks a binary's interface, and when a corpus
is in one run only (without --corpus, every corpus either run holds is
compared): each is a comparison that was never made. It exits 2 when no
corpus was compared at all.
"""

from __future__ import annotations

import argparse
import concurrent.futures
import os
import re
import subprocess
import sys
import time
from dataclasses import dataclass
from pathlib import Path

PLACEHOLDER = "accessor function at"
OPAQUE_RETURN_TYPE = "@_opaqueReturnTypeOf("
BRANCH_COMMENT = "or later:"

STANDALONE_APPLICATION_ROOTS = ["/System/Applications", "/System/Library/CoreServices", "/Applications"]
STANDALONE_EXTENSION_ROOTS = ["/System/Applications", "/System/Library/CoreServices"]
THIRD_PARTY_ROOT = "/Applications/"
FRAMEWORK_ROOTS = ["/System/Library/Frameworks", "/System/Library/PrivateFrameworks"]
SWIFTUI_FRAMEWORK = "SwiftUI.framework"

CORPORA = ("third-party", "system", "cache")
MAXIMUM_JOBS = 8
TIMED_OUT_EXIT_CODE = 124


# MARK: - Corpora


def find_executables(roots: list[str], path_pattern: str) -> list[str]:
    """Every file with an execute bit under `roots` whose path matches
    `path_pattern`, as `find -path <pattern> -type f -perm +111` lists it."""
    existing_roots = [root for root in roots if os.path.isdir(root)]
    if not existing_roots:
        return []
    completed = subprocess.run(
        ["/usr/bin/find", *existing_roots, "-path", path_pattern, "-type", "f", "-perm", "+111"],
        capture_output=True,
        text=True,
    )
    return [line for line in completed.stdout.splitlines() if line]


def links_swiftui(binary_path: str) -> bool:
    completed = subprocess.run(["/usr/bin/xcrun", "otool", "-L", binary_path], capture_output=True, text=True)
    return SWIFTUI_FRAMEWORK in completed.stdout


def is_third_party(binary_path: str) -> bool:
    return binary_path.startswith(THIRD_PARTY_ROOT)


def standalone_binaries(jobs: int) -> list[str]:
    """The 2026-12-09 survey's standalone corpus: applications and app
    extensions linking SwiftUI, third-party and system together."""
    candidates = find_executables(STANDALONE_APPLICATION_ROOTS, "*.app/Contents/MacOS/*")
    candidates += find_executables(STANDALONE_EXTENSION_ROOTS, "*.appex/Contents/MacOS/*")
    candidates = list(dict.fromkeys(candidates))
    with concurrent.futures.ThreadPoolExecutor(max_workers=jobs) as executor:
        linking = list(executor.map(links_swiftui, candidates))
    return sorted(path for path, links in zip(candidates, linking) if links)


def framework_image_path(framework_directory: str) -> str:
    """The binary of a framework bundle: `Versions/A/<name>` for a versioned
    bundle, `<name>` for a shallow one. The file need not exist on disk — a
    system framework's binary lives in the dyld shared cache."""
    name = os.path.basename(framework_directory)[: -len(".framework")]
    versioned_directory = os.path.join(framework_directory, "Versions", "A")
    if os.path.isdir(versioned_directory):
        return os.path.join(versioned_directory, name)
    return os.path.join(framework_directory, name)


def depends_on_swiftui(image_path: str) -> bool:
    completed = subprocess.run(["/usr/bin/dyld_info", "-dependents", image_path], capture_output=True, text=True)
    return SWIFTUI_FRAMEWORK in completed.stdout


def cache_images(jobs: int) -> list[str]:
    candidates = []
    for root in FRAMEWORK_ROOTS:
        if not os.path.isdir(root):
            continue
        for entry in sorted(os.listdir(root)):
            if entry.endswith(".framework"):
                candidates.append(framework_image_path(os.path.join(root, entry)))
    with concurrent.futures.ThreadPoolExecutor(max_workers=jobs) as executor:
        depending = list(executor.map(depends_on_swiftui, candidates))
    return [path for path, depends in zip(candidates, depending) if depends]


def corpus_binaries(corpus: str, jobs: int, standalone_cache: dict) -> list[str]:
    if corpus == "cache":
        return cache_images(jobs)
    if "standalone" not in standalone_cache:
        standalone_cache["standalone"] = standalone_binaries(jobs)
    standalone = standalone_cache["standalone"]
    if corpus == "third-party":
        return [path for path in standalone if is_third_party(path)]
    return [path for path in standalone if not is_third_party(path)]


# MARK: - Rendering


@dataclass
class SurveyRow:
    path: str
    architecture: str
    exit_code: str
    seconds: int
    placeholder_lines: int
    placeholders: int
    opaque_return_type_lines: int
    branch_comment_lines: int

    def tsv_line(self) -> str:
        fields = [
            self.path,
            self.architecture,
            self.exit_code,
            self.seconds,
            self.placeholder_lines,
            self.placeholders,
            self.opaque_return_type_lines,
            self.branch_comment_lines,
        ]
        return "\t".join(str(field) for field in fields)

    @staticmethod
    def from_tsv_line(line: str) -> "SurveyRow":
        fields = line.rstrip("\n").split("\t")
        if len(fields) != 8:
            raise ValueError(f"expected 8 tab-separated fields, found {len(fields)}: {line!r}")
        return SurveyRow(fields[0], fields[1], fields[2], *(int(field) for field in fields[3:]))


def output_name(binary_path: str) -> str:
    """The file name a binary's interface is written under."""
    return re.sub(r"[/ ]", "_", binary_path.lstrip("/"))


@dataclass
class TextCounts:
    placeholder_lines: int
    placeholders: int
    opaque_return_type_lines: int
    branch_comment_lines: int


def count_text(text: str) -> TextCounts:
    placeholder_lines = 0
    placeholders = 0
    opaque_return_type_lines = 0
    branch_comment_lines = 0
    for line in text.splitlines():
        occurrences = line.count(PLACEHOLDER)
        if occurrences:
            placeholder_lines += 1
            placeholders += occurrences
        if OPAQUE_RETURN_TYPE in line:
            opaque_return_type_lines += 1
        if BRANCH_COMMENT in line:
            branch_comment_lines += 1
    return TextCounts(placeholder_lines, placeholders, opaque_return_type_lines, branch_comment_lines)


def lipo_architectures(binary_path: str) -> list[str]:
    completed = subprocess.run(["/usr/bin/lipo", "-archs", binary_path], capture_output=True, text=True)
    return completed.stdout.split()


def interface_arguments(corpus: str, binary_path: str, architectures: list[str] | None = None) -> tuple[str, list[str] | None]:
    """The architecture column and the swift-section arguments, `None` for
    a standalone binary with neither an arm64e nor an arm64 slice — whose
    column lists the slices it has. `architectures` stands in for `lipo
    -archs`."""
    if corpus == "cache":
        return "cache", ["interface", "--uses-system-dyld-shared-cache", "-p", binary_path]
    if architectures is None:
        architectures = lipo_architectures(binary_path)
    for architecture in ("arm64e", "arm64"):
        if architecture in architectures:
            return architecture, ["interface", "-a", architecture, binary_path]
    return " ".join(architectures), None


def render(corpus: str, binary_path: str, cli: str, outputs_directory: Path, timeout: int) -> SurveyRow:
    architecture, arguments = interface_arguments(corpus, binary_path)
    if arguments is None:
        return SurveyRow(binary_path, architecture, "SKIP", 0, 0, 0, 0, 0)
    name = output_name(binary_path)
    output_path = outputs_directory / f"{name}.swift"
    error_path = outputs_directory / f"{name}.err"
    start = time.monotonic()
    with open(output_path, "wb") as output_file, open(error_path, "wb") as error_file:
        try:
            completed = subprocess.run([cli, *arguments], stdout=output_file, stderr=error_file, timeout=timeout)
            exit_code = str(completed.returncode if completed.returncode >= 0 else 128 - completed.returncode)
        except subprocess.TimeoutExpired:
            exit_code = str(TIMED_OUT_EXIT_CODE)
    seconds = int(time.monotonic() - start)
    counts = count_text(output_path.read_text(errors="replace"))
    return SurveyRow(
        binary_path,
        architecture,
        exit_code,
        seconds,
        counts.placeholder_lines,
        counts.placeholders,
        counts.opaque_return_type_lines,
        counts.branch_comment_lines,
    )


def read_rows(tsv_path: Path) -> list[SurveyRow]:
    return [SurveyRow.from_tsv_line(line) for line in tsv_path.read_text().splitlines() if line.strip()]


def summary_line(corpus: str, rows: list[SurveyRow]) -> str:
    binaries_with_placeholders = sum(1 for row in rows if row.placeholders)
    failed = sum(1 for row in rows if row.exit_code not in ("0", "SKIP"))
    skipped = sum(1 for row in rows if row.exit_code == "SKIP")
    return (
        f"{corpus}: {len(rows)} binaries, {sum(row.placeholders for row in rows)} placeholders "
        f"on {sum(row.placeholder_lines for row in rows)} lines in {binaries_with_placeholders} binaries; "
        f"{failed} nonzero exit, {skipped} skipped"
    )


def run_corpus(corpus: str, binaries: list[str], cli: str, output_directory: Path, jobs: int, timeout: int) -> list[SurveyRow]:
    outputs_directory = output_directory / "outputs"
    outputs_directory.mkdir(parents=True, exist_ok=True)
    with concurrent.futures.ThreadPoolExecutor(max_workers=jobs) as executor:
        rows = list(executor.map(lambda path: render(corpus, path, cli, outputs_directory, timeout), binaries))
    (output_directory / f"{corpus}.tsv").write_text("".join(row.tsv_line() + "\n" for row in rows))
    return rows


# MARK: - Comparing


@dataclass(frozen=True)
class LineChange:
    """One line of a binary's interface that differs between two runs."""

    category: str
    old_line: str | None
    new_line: str | None


# The categories, in report order. `regressed` and `retyped` are the two a
# change must not make.
RESOLVED = "resolved"  # fewer unread references on the line than before
REGRESSED = "regressed"  # more unread references than before
RETYPED = "retyped"  # the line differs outside the unread references it had
STILL_PLACEHOLDER = "still-placeholder"  # as many unread references, nothing else differs
ADDED = "added"  # a line with no counterpart before (a new branch comment)
REMOVED = "removed"  # a line with no counterpart now
CATEGORIES = (RESOLVED, REGRESSED, RETYPED, STILL_PLACEHOLDER, ADDED, REMOVED)
FORBIDDEN_CATEGORIES = (REGRESSED, RETYPED)


def unread_reference_count(line: str) -> int:
    """The references a line leaves unread: accessor thunk placeholders and
    unexpanded opaque result types. An opaque type the interface expands
    into the type it stands for is a reading gained, not a type changed."""
    return line.count(PLACEHOLDER) + line.count(OPAQUE_RETURN_TYPE)


ACCESSOR_PLACEHOLDER_PATTERN = re.compile(r"accessor function at \d+")
OPAQUE_RETURN_TYPE_PATTERN = re.compile(r'@_opaqueReturnTypeOf\("[^"]*", \d+\) __')


def unread_reference_spans(line: str) -> list[tuple[int, int]]:
    """Where a line's unread references lie, in order: each `accessor
    function at N`, and each `@_opaqueReturnTypeOf("…", N) __` with the
    generic arguments that follow it (`__<A, B>`)."""
    spans = [match.span() for match in ACCESSOR_PLACEHOLDER_PATTERN.finditer(line)]
    for match in OPAQUE_RETURN_TYPE_PATTERN.finditer(line):
        end = match.end()
        if line.startswith("<", end):
            depth = 0
            for index in range(end, len(line)):
                character = line[index]
                if character == "<":
                    depth += 1
                elif character == ">" and line[index - 1] != "-":
                    depth -= 1
                    if depth == 0:
                        end = index + 1
                        break
        spans.append((match.start(), end))
    return sorted(spans)


def differs_only_at_unread_references(old_line: str, new_line: str) -> bool:
    """Whether `new_line` is `old_line` with each of its unread references
    replaced by some text — a type, or an unread reference still — and
    nothing else changed.

    The text between the references must reappear in order: the first
    piece at the start, the last at the end, each middle one found at the
    earliest place after the one before it, which is where a match exists
    if any does."""
    pieces = []
    position = 0
    for start, end in unread_reference_spans(old_line):
        pieces.append(old_line[position:start])
        position = end
    pieces.append(old_line[position:])
    if len(pieces) == 1:
        return old_line == new_line
    first, *middle, last = pieces
    if not new_line.startswith(first) or not new_line.endswith(last) or len(new_line) < len(first) + len(last):
        return False
    cursor = len(first)
    limit = len(new_line) - len(last)
    for piece in middle:
        found = new_line.find(piece, cursor, limit)
        if found < 0:
            return False
        cursor = found + len(piece)
    return True


def classify_pair(old_line: str, new_line: str) -> str:
    """A changed line, by how its unread references changed — counted only
    when they are all that changed: a line that differs anywhere else (a
    type beside a placeholder that stayed, or beside one that resolved)
    is `retyped`, unless it carries more unread references than before."""
    old_count = unread_reference_count(old_line)
    new_count = unread_reference_count(new_line)
    if new_count > old_count:
        return REGRESSED
    if not differs_only_at_unread_references(old_line, new_line):
        return RETYPED
    if new_count < old_count:
        return RESOLVED
    return STILL_PLACEHOLDER


HUNK_HEADER = re.compile(r"^(\d+)(?:,(\d+))?([acd])(\d+)(?:,(\d+))?$")


def parse_normal_diff(diff_text: str) -> list[tuple[list[str], list[str]]]:
    """The hunks of `diff`'s normal output, each as (removed lines, added
    lines)."""
    hunks: list[tuple[list[str], list[str]]] = []
    for line in diff_text.splitlines():
        if HUNK_HEADER.match(line):
            hunks.append(([], []))
        elif line.startswith("< ") and hunks:
            hunks[-1][0].append(line[2:])
        elif line.startswith("> ") and hunks:
            hunks[-1][1].append(line[2:])
    return hunks


def classify_hunks(hunks: list[tuple[list[str], list[str]]]) -> list[LineChange]:
    """Pairs a hunk's removed and added lines in order; the surplus of
    either side is `removed` or `added`."""
    changes = []
    for removed_lines, added_lines in hunks:
        for old_line, new_line in zip(removed_lines, added_lines):
            changes.append(LineChange(classify_pair(old_line, new_line), old_line, new_line))
        for old_line in removed_lines[len(added_lines):]:
            changes.append(LineChange(REMOVED, old_line, None))
        for new_line in added_lines[len(removed_lines):]:
            changes.append(LineChange(ADDED, None, new_line))
    return changes


def compare_outputs(old_output: Path, new_output: Path) -> list[LineChange]:
    completed = subprocess.run(["/usr/bin/diff", str(old_output), str(new_output)], capture_output=True, text=True, errors="replace")
    if completed.returncode > 1:
        raise RuntimeError(f"diff {old_output} {new_output} failed: {completed.stderr}")
    return classify_hunks(parse_normal_diff(completed.stdout))


@dataclass
class BinaryComparison:
    path: str
    old_row: SurveyRow | None
    new_row: SurveyRow | None
    changes: list[LineChange]
    note: str = ""
    # Why the binary as a whole fails the comparison, when it does: it is
    # in one run only, a run lacks its interface, or it rendered cleanly
    # before and does not now. Empty when only its lines are to be judged.
    failure: str = ""


def compare_corpus(corpus: str, old_directory: Path, new_directory: Path) -> list[BinaryComparison]:
    """Every binary of `corpus` whose row or interface differs between the
    two result directories."""
    old_rows = {row.path: row for row in read_rows(old_directory / f"{corpus}.tsv")}
    new_rows = {row.path: row for row in read_rows(new_directory / f"{corpus}.tsv")}
    comparisons = []
    for path in sorted(set(old_rows) | set(new_rows)):
        old_row = old_rows.get(path)
        new_row = new_rows.get(path)
        if old_row is None or new_row is None:
            failure = "only in the " + ("new" if old_row is None else "old") + " run"
            comparisons.append(BinaryComparison(path, old_row, new_row, [], failure, failure))
            continue
        if new_row.exit_code == "SKIP" and old_row.exit_code == "SKIP":
            continue
        exit_code_note = f"exit code {old_row.exit_code} -> {new_row.exit_code}" if old_row.exit_code != new_row.exit_code else ""
        # A render that stopped partway leaves a cut-off interface, whose
        # placeholder count only looks lower.
        exit_code_failure = exit_code_note if old_row.exit_code == "0" and new_row.exit_code != "0" else ""
        name = output_name(path)
        old_output = old_directory / "outputs" / f"{name}.swift"
        new_output = new_directory / "outputs" / f"{name}.swift"
        if not old_output.exists() or not new_output.exists():
            failure = "; ".join(reason for reason in ["interface missing from a run", exit_code_failure] if reason)
            comparisons.append(BinaryComparison(path, old_row, new_row, [], failure, failure))
            continue
        changes = compare_outputs(old_output, new_output)
        # Failing in both runs is no new failure only while the interface
        # stayed the same: one cut off earlier this time drops lines, which
        # only looks like fewer placeholders.
        if old_row.exit_code != "0" and new_row.exit_code != "0" and changes:
            exit_code_failure = "failed in both runs with a different interface"
        if changes or exit_code_note:
            comparisons.append(BinaryComparison(path, old_row, new_row, changes, exit_code_note, exit_code_failure))
    return comparisons


def comparison_report(corpus: str, comparisons: list[BinaryComparison], old_rows: list[SurveyRow], new_rows: list[SurveyRow]) -> tuple[str, int]:
    """The report text and the number of forbidden line changes in it."""
    lines = [
        f"== {corpus}: placeholders {sum(row.placeholders for row in old_rows)} -> {sum(row.placeholders for row in new_rows)}, "
        f"binaries {len(old_rows)} -> {len(new_rows)}"
    ]
    forbidden = 0
    failed_binaries = []
    for comparison in comparisons:
        old_placeholders = comparison.old_row.placeholders if comparison.old_row else "-"
        new_placeholders = comparison.new_row.placeholders if comparison.new_row else "-"
        counts = {category: 0 for category in CATEGORIES}
        for change in comparison.changes:
            counts[change.category] += 1
        summary = ", ".join(f"{category} {count}" for category, count in counts.items() if count)
        suffix = f" ({comparison.note})" if comparison.note else ""
        lines.append(f"{comparison.path}: {old_placeholders} -> {new_placeholders}; {summary or 'no line changes'}{suffix}")
        if comparison.failure:
            forbidden += 1
            failed_binaries.append(comparison)
            lines.append(f"  failed: {comparison.failure}")
        for change in comparison.changes:
            if change.category in FORBIDDEN_CATEGORIES:
                forbidden += 1
                lines.append(f"  {change.category}:")
                lines.append(f"    - {change.old_line.strip()}")
                lines.append(f"    + {change.new_line.strip()}")
    if failed_binaries:
        lines.append(f"{len(failed_binaries)} binaries not compared cleanly:")
        lines.extend(f"  {comparison.path}: {comparison.failure}" for comparison in failed_binaries)
    return "\n".join(lines), forbidden


# MARK: - Command line


def parse_arguments(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--corpus", action="append", choices=CORPORA, help="a corpus to survey; repeat for several")
    parser.add_argument("--cli", help="the swift-section executable to render with")
    parser.add_argument("--output-directory", type=Path, help="where <corpus>.tsv and outputs/ go (or are read from, with --compare alone)")
    parser.add_argument("--compare", type=Path, metavar="OLD_DIRECTORY", help="an earlier run's output directory to compare with")
    parser.add_argument("--list", action="store_true", help="print each corpus's binaries and their count, render nothing")
    parser.add_argument("--jobs", type=int, default=MAXIMUM_JOBS, help=f"parallel renders, at most {MAXIMUM_JOBS} (default {MAXIMUM_JOBS})")
    parser.add_argument("--timeout", type=int, default=600, help="seconds one render may take (default 600)")
    arguments = parser.parse_args(argv)
    if not 1 <= arguments.jobs <= MAXIMUM_JOBS:
        parser.error(f"--jobs must be between 1 and {MAXIMUM_JOBS}")
    if arguments.list:
        if not arguments.corpus:
            parser.error("--list needs --corpus")
        return arguments
    if arguments.output_directory is None:
        parser.error("--output-directory is required")
    if arguments.cli is None and arguments.compare is None:
        parser.error("give --cli to survey, --compare to compare, or both")
    if arguments.cli is not None and not arguments.corpus:
        parser.error("--cli needs --corpus")
    if arguments.cli is not None and not os.access(arguments.cli, os.X_OK):
        parser.error(f"{arguments.cli} is not an executable")
    return arguments


def corpora_in(directory: Path) -> list[str]:
    return [corpus for corpus in CORPORA if (directory / f"{corpus}.tsv").exists()]


def compare_runs(corpora: list[str], old_directory: Path, new_directory: Path) -> int:
    """Compares the two runs corpus by corpus and prints the reports; the
    exit code. A corpus one run has no `<corpus>.tsv` for was never
    compared, and fails like a binary in one run only; when no corpus was
    compared at all, the comparison is an error (2), never a pass."""
    total_forbidden = 0
    compared_corpus_count = 0
    for corpus in corpora:
        missing_runs = [label for label, directory in (("earlier", old_directory), ("new", new_directory)) if not (directory / f"{corpus}.tsv").exists()]
        if missing_runs:
            print(f"== {corpus}: not compared, no {corpus}.tsv in the {' or the '.join(missing_runs)} run")
            total_forbidden += 1
            continue
        comparisons = compare_corpus(corpus, old_directory, new_directory)
        report, forbidden = comparison_report(
            corpus,
            comparisons,
            read_rows(old_directory / f"{corpus}.tsv"),
            read_rows(new_directory / f"{corpus}.tsv"),
        )
        print(report)
        total_forbidden += forbidden
        compared_corpus_count += 1
    if compared_corpus_count == 0:
        print(f"no corpus compared: neither {old_directory} nor {new_directory} holds a <corpus>.tsv the other does", file=sys.stderr)
        return 2
    if total_forbidden:
        print(
            f"{total_forbidden} forbidden change(s): lines that read as a type and now print a placeholder or another type, "
            "binaries that rendered cleanly before and do not now, are in one run only, or lack an interface, "
            "or corpora one run lacks",
            file=sys.stderr,
        )
        return 1
    return 0


def main(argv: list[str]) -> int:
    arguments = parse_arguments(argv)
    standalone_cache: dict = {}

    if arguments.list:
        for corpus in arguments.corpus:
            binaries = corpus_binaries(corpus, arguments.jobs, standalone_cache)
            for path in binaries:
                print(path)
            print(f"{corpus}: {len(binaries)} binaries", file=sys.stderr)
        return 0

    if arguments.cli is not None:
        arguments.output_directory.mkdir(parents=True, exist_ok=True)
        for corpus in arguments.corpus:
            binaries = corpus_binaries(corpus, arguments.jobs, standalone_cache)
            rows = run_corpus(corpus, binaries, arguments.cli, arguments.output_directory, arguments.jobs, arguments.timeout)
            print(summary_line(corpus, rows))
            for row in rows:
                if row.placeholders:
                    print(f"  {row.placeholders}\t{row.path}")

    if arguments.compare is None:
        return 0
    # Without --corpus, every corpus either run holds: one the new run
    # lacks is a corpus it failed to survey, not one to pass over.
    present = set(corpora_in(arguments.compare)) | set(corpora_in(arguments.output_directory))
    corpora = arguments.corpus or [corpus for corpus in CORPORA if corpus in present]
    return compare_runs(corpora, arguments.compare, arguments.output_directory)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
