#!/usr/bin/env python3
"""Unit tests for the accessor thunk survey's counting and comparison.

Run with:

    python3 Scripts/AccessorThunkSurvey/test_survey.py

Standard library only. The survey's verdict — "no line that read as a type
prints a placeholder or another type now" — is acceptance evidence for the
runtime-built-thunk-types proposal, so the comparison must not be able to
pass over a change it never classified. These tests drive it over
hand-written interfaces instead of rendering real binaries.
"""

from __future__ import annotations

import contextlib
import importlib.util
import io
import sys
import tempfile
import unittest
from pathlib import Path

SURVEY_PATH = Path(__file__).resolve().parent / "survey.py"


def load_survey():
    specification = importlib.util.spec_from_file_location("accessor_thunk_survey", SURVEY_PATH)
    module = importlib.util.module_from_spec(specification)
    # Registered before running: `dataclasses` looks the module up by name.
    sys.modules[specification.name] = module
    specification.loader.exec_module(module)
    return module


SURVEY = load_survey()


class CountTextTests(unittest.TestCase):
    def test_counts_lines_and_occurrences_separately(self) -> None:
        text = "\n".join([
            "struct A {",
            "    let a: accessor function at 12",
            "    let b: (accessor function at 20, accessor function at 24)",
            "    let c: @_opaqueReturnTypeOf(\"$s1A\", 0)",
            "    // macOS 15.1 or later: SwiftUI.Text",
            "}",
        ])
        counts = SURVEY.count_text(text)
        self.assertEqual(counts.placeholder_lines, 2)
        self.assertEqual(counts.placeholders, 3)
        self.assertEqual(counts.opaque_return_type_lines, 1)
        self.assertEqual(counts.branch_comment_lines, 1)


class SurveyRowTests(unittest.TestCase):
    def test_reads_a_row_the_first_survey_wrote(self) -> None:
        line = "/Applications/Paste.app/Contents/MacOS/Paste\tarm64\t0\t41\t118\t123\t0\t9"
        row = SURVEY.SurveyRow.from_tsv_line(line)
        self.assertEqual(row.placeholders, 123)
        self.assertEqual(row.tsv_line(), line)

    def test_a_skipped_row_round_trips(self) -> None:
        line = "/Applications/Downie 4.app/Contents/MacOS/Downie 4\tx86_64\tSKIP\t0\t0\t0\t0\t0"
        self.assertEqual(SURVEY.SurveyRow.from_tsv_line(line).tsv_line(), line)

    def test_a_short_row_is_rejected(self) -> None:
        with self.assertRaises(ValueError):
            SURVEY.SurveyRow.from_tsv_line("/Applications/A.app/Contents/MacOS/A\tarm64\t0")


class CorpusRuleTests(unittest.TestCase):
    def test_third_party_is_what_lives_under_applications(self) -> None:
        self.assertTrue(SURVEY.is_third_party("/Applications/Arc.app/Contents/MacOS/Arc"))
        self.assertFalse(SURVEY.is_third_party("/System/Applications/Music.app/Contents/MacOS/Music"))
        self.assertFalse(SURVEY.is_third_party("/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder"))

    def test_a_versioned_framework_names_its_binary_under_versions_a(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            framework = Path(directory) / "SwiftUI.framework"
            (framework / "Versions" / "A").mkdir(parents=True)
            self.assertEqual(SURVEY.framework_image_path(str(framework)), str(framework / "Versions" / "A" / "SwiftUI"))

    def test_a_shallow_framework_names_its_binary_at_the_top(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            framework = Path(directory) / "Shallow.framework"
            framework.mkdir()
            self.assertEqual(SURVEY.framework_image_path(str(framework)), str(framework / "Shallow"))

    def test_arm64e_is_preferred_then_arm64(self) -> None:
        path = "/Applications/A.app/Contents/MacOS/A"
        self.assertEqual(SURVEY.interface_arguments("third-party", path, ["x86_64", "arm64", "arm64e"]), ("arm64e", ["interface", "-a", "arm64e", path]))
        self.assertEqual(SURVEY.interface_arguments("third-party", path, ["x86_64", "arm64"]), ("arm64", ["interface", "-a", "arm64", path]))

    def test_a_binary_without_an_arm_slice_is_skipped(self) -> None:
        self.assertEqual(SURVEY.interface_arguments("third-party", "/Applications/A.app/Contents/MacOS/A", ["x86_64"]), ("x86_64", None))

    def test_a_cache_image_is_read_out_of_the_host_cache(self) -> None:
        path = "/System/Library/Frameworks/SwiftUI.framework/Versions/A/SwiftUI"
        self.assertEqual(SURVEY.interface_arguments("cache", path), ("cache", ["interface", "--uses-system-dyld-shared-cache", "-p", path]))

    def test_output_names_flatten_the_path(self) -> None:
        self.assertEqual(SURVEY.output_name("/Applications/CleanShot X.app/Contents/MacOS/CleanShot X"), "Applications_CleanShot_X.app_Contents_MacOS_CleanShot_X")


class ClassificationTests(unittest.TestCase):
    def test_a_placeholder_becoming_a_type_is_resolved(self) -> None:
        self.assertEqual(SURVEY.classify_pair("let a: accessor function at 12", "let a: Swift.Int"), SURVEY.RESOLVED)

    def test_one_of_two_placeholders_resolving_is_resolved(self) -> None:
        self.assertEqual(SURVEY.classify_pair("(accessor function at 1, accessor function at 2)", "(Swift.Int, accessor function at 2)"), SURVEY.RESOLVED)

    def test_an_opaque_type_expanding_is_resolved(self) -> None:
        self.assertEqual(SURVEY.classify_pair('typealias Body = @_opaqueReturnTypeOf("$s1A", 0) __<A>', "typealias Body = SwiftUI.Text"), SURVEY.RESOLVED)

    def test_a_type_becoming_an_unexpanded_opaque_type_is_regressed(self) -> None:
        self.assertEqual(SURVEY.classify_pair("typealias Body = SwiftUI.Text", 'typealias Body = @_opaqueReturnTypeOf("$s1A", 0) __<A>'), SURVEY.REGRESSED)

    def test_a_type_becoming_a_placeholder_is_regressed(self) -> None:
        self.assertEqual(SURVEY.classify_pair("let a: Swift.Int", "let a: accessor function at 12"), SURVEY.REGRESSED)

    def test_a_type_becoming_another_type_is_retyped(self) -> None:
        self.assertEqual(SURVEY.classify_pair("let a: Swift.Int", "let a: Swift.String"), SURVEY.RETYPED)

    def test_a_placeholder_that_stays_is_still_a_placeholder(self) -> None:
        self.assertEqual(SURVEY.classify_pair("let a: accessor function at 12", "let a: accessor function at 16"), SURVEY.STILL_PLACEHOLDER)

    def test_a_type_changing_beside_a_placeholder_that_stays_is_retyped(self) -> None:
        # The same number of placeholders on both sides used to make any
        # such line a placeholder still, whatever else changed on it.
        self.assertEqual(
            SURVEY.classify_pair("let a: (Swift.Int, accessor function at 12)", "let a: (Swift.String, accessor function at 12)"),
            SURVEY.RETYPED,
        )
        self.assertEqual(
            SURVEY.classify_pair('func f(_: @_opaqueReturnTypeOf("$s1A", 0) __<A>, b: Swift.Int)', 'func f(_: @_opaqueReturnTypeOf("$s1A", 0) __<A>, b: Swift.Bool)'),
            SURVEY.RETYPED,
        )

    def test_a_type_changing_beside_a_placeholder_that_resolves_is_retyped(self) -> None:
        self.assertEqual(
            SURVEY.classify_pair("let a: (Swift.Int, accessor function at 12)", "let a: (Swift.String, Swift.Bool)"),
            SURVEY.RETYPED,
        )

    def test_a_placeholder_resolving_to_a_type_with_an_unread_reference_is_still_a_placeholder(self) -> None:
        self.assertEqual(
            SURVEY.classify_pair("let a: accessor function at 12", 'let a: Box<@_opaqueReturnTypeOf("$s1A", 0) __>'),
            SURVEY.STILL_PLACEHOLDER,
        )

    def test_an_opaque_type_with_generic_arguments_is_masked_whole(self) -> None:
        self.assertEqual(
            SURVEY.classify_pair('typealias Body = @_opaqueReturnTypeOf("$s1A", 0) __<(A) -> B, C<D>> // x', "typealias Body = SwiftUI.Text // x"),
            SURVEY.RESOLVED,
        )

    def test_text_between_placeholders_must_reappear_in_order(self) -> None:
        old_line = "f(accessor function at 1, x: A, y: accessor function at 2)"
        self.assertEqual(SURVEY.classify_pair(old_line, "f(Swift.Int, x: A, y: Swift.Bool)"), SURVEY.RESOLVED)
        self.assertEqual(SURVEY.classify_pair(old_line, "f(Swift.Int, y: Swift.Bool)"), SURVEY.RETYPED)
        self.assertEqual(SURVEY.classify_pair(old_line, "g(Swift.Int, x: A, y: Swift.Bool)"), SURVEY.RETYPED)

    def test_unpaired_lines_are_added_or_removed(self) -> None:
        changes = SURVEY.classify_hunks([(["old one", "old two"], ["new one"]), ([], ["// macOS 15.1 or later: A"])])
        self.assertEqual([change.category for change in changes], [SURVEY.RETYPED, SURVEY.REMOVED, SURVEY.ADDED])

    def test_parses_every_kind_of_hunk(self) -> None:
        diff_text = "\n".join(["2c2,3", "< a", "---", "> b", "> c", "5a7", "> d", "9d10", "< e"])
        self.assertEqual(SURVEY.parse_normal_diff(diff_text), [(["a"], ["b", "c"]), ([], ["d"]), (["e"], [])])


class CompareTests(unittest.TestCase):
    """Two hand-written result directories, compared the way `--compare`
    compares them."""

    def setUp(self) -> None:
        self.temporary_directory = tempfile.TemporaryDirectory()
        root = Path(self.temporary_directory.name)
        self.old_directory = root / "old"
        self.new_directory = root / "new"

    def tearDown(self) -> None:
        self.temporary_directory.cleanup()

    def write_run(self, directory: Path, interfaces: dict[str, str], exit_codes: dict[str, str] | None = None) -> None:
        (directory / "outputs").mkdir(parents=True)
        rows = []
        for path, text in interfaces.items():
            (directory / "outputs" / f"{SURVEY.output_name(path)}.swift").write_text(text)
            counts = SURVEY.count_text(text)
            exit_code = (exit_codes or {}).get(path, "0")
            rows.append(SURVEY.SurveyRow(path, "arm64", exit_code, 1, counts.placeholder_lines, counts.placeholders, counts.opaque_return_type_lines, counts.branch_comment_lines))
        (directory / "third-party.tsv").write_text("".join(row.tsv_line() + "\n" for row in rows))

    def compare(self) -> tuple[list, str, int]:
        comparisons = SURVEY.compare_corpus("third-party", self.old_directory, self.new_directory)
        report, forbidden = SURVEY.comparison_report(
            "third-party",
            comparisons,
            SURVEY.read_rows(self.old_directory / "third-party.tsv"),
            SURVEY.read_rows(self.new_directory / "third-party.tsv"),
        )
        return comparisons, report, forbidden

    def run_main(self, extra_arguments: list[str] | None = None) -> int:
        with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
            return SURVEY.main((extra_arguments or []) + ["--output-directory", str(self.new_directory), "--compare", str(self.old_directory)])

    def run_main_capturing(self) -> tuple[int, str]:
        output = io.StringIO()
        with contextlib.redirect_stdout(output), contextlib.redirect_stderr(io.StringIO()):
            exit_code = SURVEY.main(["--output-directory", str(self.new_directory), "--compare", str(self.old_directory)])
        return exit_code, output.getvalue()

    def test_resolved_placeholders_pass(self) -> None:
        self.write_run(self.old_directory, {"/Applications/A.app/Contents/MacOS/A": "let a: accessor function at 12\nlet b: Swift.Int\n"})
        self.write_run(self.new_directory, {"/Applications/A.app/Contents/MacOS/A": "let a: Swift.Bool\nlet b: Swift.Int\n"})
        comparisons, report, forbidden = self.compare()
        self.assertEqual(forbidden, 0)
        self.assertEqual([change.category for change in comparisons[0].changes], [SURVEY.RESOLVED])
        self.assertIn("1 -> 0", report)
        self.assertEqual(self.run_main(), 0)

    def test_a_regressed_line_fails_and_is_printed(self) -> None:
        self.write_run(self.old_directory, {"/Applications/A.app/Contents/MacOS/A": "let b: Swift.Int\n"})
        self.write_run(self.new_directory, {"/Applications/A.app/Contents/MacOS/A": "let b: accessor function at 4\n"})
        _, report, forbidden = self.compare()
        self.assertEqual(forbidden, 1)
        self.assertIn("- let b: Swift.Int", report)
        self.assertEqual(self.run_main(), 1)

    def test_a_retyped_line_fails(self) -> None:
        self.write_run(self.old_directory, {"/Applications/A.app/Contents/MacOS/A": "let b: Swift.Int\n"})
        self.write_run(self.new_directory, {"/Applications/A.app/Contents/MacOS/A": "let b: Swift.String\n"})
        self.assertEqual(self.compare()[2], 1)
        self.assertEqual(self.run_main(), 1)

    def test_an_unchanged_binary_is_not_listed(self) -> None:
        self.write_run(self.old_directory, {"/Applications/A.app/Contents/MacOS/A": "let b: Swift.Int\n"})
        self.write_run(self.new_directory, {"/Applications/A.app/Contents/MacOS/A": "let b: Swift.Int\n"})
        self.assertEqual(self.compare()[0], [])

    def test_a_binary_only_in_the_new_run_fails(self) -> None:
        self.write_run(self.old_directory, {"/Applications/A.app/Contents/MacOS/A": "let b: Swift.Int\n"})
        self.write_run(self.new_directory, {
            "/Applications/A.app/Contents/MacOS/A": "let b: Swift.Int\n",
            "/Applications/B.app/Contents/MacOS/B": "let c: Swift.Int\n",
        })
        comparisons, report, forbidden = self.compare()
        self.assertEqual([(comparison.path, comparison.note) for comparison in comparisons], [("/Applications/B.app/Contents/MacOS/B", "only in the new run")])
        self.assertEqual(forbidden, 1)
        self.assertIn("/Applications/B.app/Contents/MacOS/B: only in the new run", report)
        self.assertEqual(self.run_main(), 1)

    def test_a_binary_only_in_the_old_run_fails(self) -> None:
        self.write_run(self.old_directory, {
            "/Applications/A.app/Contents/MacOS/A": "let b: Swift.Int\n",
            "/Applications/B.app/Contents/MacOS/B": "let c: accessor function at 4\n",
        })
        self.write_run(self.new_directory, {"/Applications/A.app/Contents/MacOS/A": "let b: Swift.Int\n"})
        self.assertEqual(self.compare()[2], 1)
        self.assertEqual(self.run_main(), 1)

    def test_a_crash_with_fewer_placeholders_fails(self) -> None:
        # Cut short by the crash, the interface prints fewer placeholders —
        # what a resolved one looks like.
        path = "/Applications/A.app/Contents/MacOS/A"
        self.write_run(self.old_directory, {path: "let a: accessor function at 12\nlet b: accessor function at 16\n"})
        self.write_run(self.new_directory, {path: "let a: accessor function at 12\n"}, exit_codes={path: "139"})
        comparisons, report, forbidden = self.compare()
        self.assertEqual([comparison.note for comparison in comparisons], ["exit code 0 -> 139"])
        self.assertEqual(forbidden, 1)
        self.assertIn("failed: exit code 0 -> 139", report)
        self.assertEqual(self.run_main(), 1)

    def test_a_timeout_with_no_line_changes_fails(self) -> None:
        path = "/Applications/A.app/Contents/MacOS/A"
        self.write_run(self.old_directory, {path: "let b: Swift.Int\n"})
        self.write_run(self.new_directory, {path: "let b: Swift.Int\n"}, exit_codes={path: str(SURVEY.TIMED_OUT_EXIT_CODE)})
        comparisons, _, forbidden = self.compare()
        self.assertEqual([comparison.note for comparison in comparisons], ["exit code 0 -> 124"])
        self.assertEqual(forbidden, 1)
        self.assertEqual(self.run_main(), 1)

    def test_a_missing_interface_fails(self) -> None:
        path = "/Applications/A.app/Contents/MacOS/A"
        self.write_run(self.old_directory, {path: "let b: Swift.Int\n"})
        self.write_run(self.new_directory, {path: "let b: Swift.Int\n"})
        (self.new_directory / "outputs" / f"{SURVEY.output_name(path)}.swift").unlink()
        comparisons, _, forbidden = self.compare()
        self.assertEqual([comparison.failure for comparison in comparisons], ["interface missing from a run"])
        self.assertEqual(forbidden, 1)
        self.assertEqual(self.run_main(), 1)

    def test_a_binary_failing_in_both_runs_is_no_new_failure(self) -> None:
        path = "/Applications/A.app/Contents/MacOS/A"
        self.write_run(self.old_directory, {path: "let b: Swift.Int\n"}, exit_codes={path: "139"})
        self.write_run(self.new_directory, {path: "let b: Swift.Int\n"}, exit_codes={path: "139"})
        self.assertEqual(self.compare()[0], [])
        self.assertEqual(self.run_main(), 0)

    def test_a_binary_failing_in_both_runs_with_a_different_output_fails(self) -> None:
        # Crashing earlier this time cuts the interface shorter: the lost
        # lines read as removed and the placeholder count only looks lower.
        path = "/Applications/A.app/Contents/MacOS/A"
        self.write_run(self.old_directory, {path: "let a: accessor function at 12\nlet b: accessor function at 16\n"}, exit_codes={path: "139"})
        self.write_run(self.new_directory, {path: "let a: accessor function at 12\n"}, exit_codes={path: "139"})
        comparisons, report, forbidden = self.compare()
        self.assertEqual([comparison.failure for comparison in comparisons], ["failed in both runs with a different interface"])
        self.assertEqual(forbidden, 1)
        self.assertIn("failed: failed in both runs with a different interface", report)
        self.assertEqual(self.run_main(), 1)

    def test_a_binary_that_renders_now_is_listed_but_passes(self) -> None:
        path = "/Applications/A.app/Contents/MacOS/A"
        self.write_run(self.old_directory, {path: "let b: Swift.Int\n"}, exit_codes={path: "139"})
        self.write_run(self.new_directory, {path: "let b: Swift.Int\n"})
        comparisons, _, forbidden = self.compare()
        self.assertEqual([comparison.note for comparison in comparisons], ["exit code 139 -> 0"])
        self.assertEqual(forbidden, 0)
        self.assertEqual(self.run_main(), 0)


    def test_a_corpus_only_in_the_earlier_run_fails(self) -> None:
        # Only the new run's corpora were compared: a corpus it failed to
        # survey was passed over, and the comparison passed.
        path = "/Applications/A.app/Contents/MacOS/A"
        self.write_run(self.old_directory, {path: "let b: Swift.Int\n"})
        self.write_run(self.new_directory, {path: "let b: Swift.Int\n"})
        (self.old_directory / "system.tsv").write_text("")
        exit_code, output = self.run_main_capturing()
        self.assertEqual(exit_code, 1)
        self.assertIn("== system: not compared, no system.tsv in the new run", output)

    def test_a_corpus_only_in_the_new_run_fails(self) -> None:
        path = "/Applications/A.app/Contents/MacOS/A"
        self.write_run(self.old_directory, {path: "let b: Swift.Int\n"})
        self.write_run(self.new_directory, {path: "let b: Swift.Int\n"})
        (self.new_directory / "cache.tsv").write_text("")
        self.assertEqual(self.run_main(), 1)

    def test_a_named_corpus_missing_from_a_run_fails(self) -> None:
        path = "/Applications/A.app/Contents/MacOS/A"
        self.write_run(self.old_directory, {path: "let b: Swift.Int\n"})
        self.write_run(self.new_directory, {path: "let b: Swift.Int\n"})
        self.assertEqual(self.run_main(["--corpus", "third-party", "--corpus", "system"]), 1)

    def test_nothing_compared_is_an_error(self) -> None:
        # A new run directory that does not exist, or holds no corpus,
        # compared nothing and passed.
        path = "/Applications/A.app/Contents/MacOS/A"
        self.write_run(self.old_directory, {path: "let b: Swift.Int\n"})
        self.assertEqual(self.run_main(), 2)
        self.new_directory.mkdir()
        self.assertEqual(self.run_main(), 2)
        self.write_run(self.new_directory, {path: "let b: Swift.Int\n"})
        self.assertEqual(self.run_main(["--corpus", "system"]), 2)


class ArgumentTests(unittest.TestCase):
    def parse_error(self, argv: list[str]) -> None:
        with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
            SURVEY.parse_arguments(argv)

    def test_more_than_eight_jobs_are_refused(self) -> None:
        self.parse_error(["--corpus", "cache", "--list", "--jobs", "9"])

    def test_a_survey_needs_a_corpus(self) -> None:
        self.parse_error(["--cli", "/usr/bin/true", "--output-directory", "/tmp/unused"])

    def test_nothing_to_do_is_refused(self) -> None:
        self.parse_error(["--output-directory", "/tmp/unused"])


if __name__ == "__main__":
    unittest.main()
