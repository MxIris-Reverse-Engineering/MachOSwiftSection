"""Disassembles every sample with `swift-section disassemble`.

For each function: the text an agent reads (`<address>.txt`, asked three
times; the three must be identical and the median wall time is kept) and the
same function as JSON (`<address>.json`), whose instructions carry the
references and operand meanings the ground truth is built from. A cache
function is asked for by address alone, the way an agent asks for it, so its
targets are named across the whole cache.
"""
import os
import statistics
import subprocess
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import measurement_common as common  # noqa: E402

REPETITIONS = 3


def main():
    timings = {}
    for sample in common.load_samples():
        group = common.GROUPS_BY_IDENTIFIER[sample["group"]]
        address = common.parse_address(sample["address"])
        arguments = ["disassemble"] + common.swift_section_input_arguments(group) + ["--function", "%#x" % address]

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
            raise SystemExit("%s %#x: three runs printed different text" % (sample["group"], address))

        with open(common.sample_file("swift-section", sample["group"], address, ".txt"), "w") as file:
            file.write(outputs[0])
        with open(common.sample_file("swift-section", sample["group"], address, ".json"), "w") as file:
            file.write(common.run_swift_section(arguments + ["--json"]))
        timings["%s %#x" % (sample["group"], address)] = statistics.median(durations)
        print("%-13s %#x  %5d lines  %.3f s" % (sample["group"], address, outputs[0].count("\n"), statistics.median(durations)))

    common.write_json(common.work_path("swift-section", "timings.json"), timings)


if __name__ == "__main__":
    main()
