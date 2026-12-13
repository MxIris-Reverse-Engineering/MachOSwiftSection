"""Disassembles every sample with `swift-section disassemble`.

For each function: the text an agent reads (`<address>.txt`, asked three
times; the three must be identical and the median wall time is kept), the
same text in the compact style (`<address>.compact.txt`, `--compact`, asked
three times the same way), and the function as JSON (`<address>.json`), whose
instructions carry the references and operand meanings the ground truth is
built from. A cache function is asked for by address alone, the way an agent
asks for it, so its targets are named across the whole cache.

Writes the median times to `timings.json` (aligned text) and
`compact-timings.json` (compact text).
"""
import os
import statistics
import subprocess
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import measurement_common as common  # noqa: E402

REPETITIONS = 3


def disassemble_repeatedly(sample, address, arguments):
    """The text `swift-section` prints for these arguments, which must be the
    same on every repetition, and the median wall time."""
    outputs = []
    durations = []
    for _ in range(REPETITIONS):
        started = time.perf_counter()
        completed = subprocess.run([common.SWIFT_SECTION] + arguments, capture_output=True, text=True)
        durations.append(time.perf_counter() - started)
        if completed.returncode != 0:
            raise SystemExit("%s %#x: exit code %d\n%s" % (sample["group"], address, completed.returncode, completed.stderr))
        outputs.append(completed.stdout)
    if len(set(outputs)) != 1:
        raise SystemExit("%s %#x: %d runs of %s printed different text" % (sample["group"], address, REPETITIONS, " ".join(arguments)))
    return outputs[0], statistics.median(durations)


def main():
    timings = {}
    compact_timings = {}
    for sample in common.load_samples():
        group = common.GROUPS_BY_IDENTIFIER[sample["group"]]
        address = common.parse_address(sample["address"])
        identifier = "%s %#x" % (sample["group"], address)
        arguments = ["disassemble"] + common.swift_section_input_arguments(group) + ["--function", "%#x" % address]

        text, seconds = disassemble_repeatedly(sample, address, arguments)
        compact_text, compact_seconds = disassemble_repeatedly(sample, address, arguments + ["--compact"])

        with open(common.sample_file("swift-section", sample["group"], address, ".txt"), "w") as file:
            file.write(text)
        with open(common.sample_file("swift-section", sample["group"], address, ".compact.txt"), "w") as file:
            file.write(compact_text)
        with open(common.sample_file("swift-section", sample["group"], address, ".json"), "w") as file:
            file.write(common.run_swift_section(arguments + ["--json"]))
        timings[identifier] = seconds
        compact_timings[identifier] = compact_seconds
        print("%-13s %#x  %5d lines  %.3f s  (compact %6d characters, %.3f s)" % (
            sample["group"], address, text.count("\n"), seconds, len(compact_text), compact_seconds,
        ))

    common.write_json(common.work_path("swift-section", "timings.json"), timings)
    common.write_json(common.work_path("swift-section", "compact-timings.json"), compact_timings)


if __name__ == "__main__":
    main()
