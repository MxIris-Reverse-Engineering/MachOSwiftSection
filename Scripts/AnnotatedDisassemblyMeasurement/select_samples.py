"""Picks the functions the measurement reads and writes `samples.json`.

Every pick is seeded and drawn from a `swift-section functions` listing sorted
by address, so a rerun over the same cache and files picks the same
functions. The pinned shapes of each group (see `measurement_common`) come
first; the rest is drawn from each size range. A pick that disassembles to
mostly `udf` or `.long` is data in `__text` and is replaced by the next draw.

`samples.json` is meant to be committed: later runs read it and do not pick
again (`run_all.sh` calls this script only when the file is missing).
"""
import json
import os
import random
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import measurement_common as common  # noqa: E402


def listing(group):
    arguments = ["functions"] + common.swift_section_input_arguments(group) + ["--json"]
    if group["input"] == "cache":
        arguments += ["--in-image", group["image"]]
    output = common.run_swift_section(arguments)
    with open(common.work_path("listings", group["identifier"] + ".json"), "w") as file:
        file.write(output)
    rows = json.loads(output)["functions"]
    for row in rows:
        row["address"] = common.parse_address(row["address"])
    return sorted(rows, key=lambda row: row["address"])


def objc_selector(display_name):
    if display_name and display_name[:2] in ("-[", "+[") and display_name.endswith("]"):
        return display_name[2:-1].split(" ", 1)[1] if " " in display_name else None
    return None


def matches_language(row, language):
    name = row.get("name")
    display_name = row.get("displayName") or ""
    is_objc = objc_selector(display_name) is not None
    is_swift = name is not None and name.startswith(("_$s", "$s"))
    if language == "objc":
        return is_objc
    if language == "swift":
        return is_swift and not any(word in display_name for word in common.SWIFT_DISPLAY_EXCLUSIONS)
    if language == "c":
        return (
            name is not None and not is_swift and not is_objc and row.get("nameSource") == "symbol"
            and "_block_invoke" not in name and ".cold." not in name and not name.startswith("_OUTLINED_FUNCTION")
        )
    return True


def stratum(size):
    for name, (lower, upper) in common.SIZE_RANGES.items():
        if lower <= size < upper:
            return name
    return None


def is_data_in_text(group, address):
    arguments = ["disassemble"] + common.swift_section_input_arguments(group) + ["--function", "%#x" % address]
    lines = common.run_swift_section(arguments).splitlines()[1:]
    if not lines:
        return True
    data_lines = sum(1 for line in lines if len(line.split()) > 1 and line.split()[1] in ("udf", ".long"))
    return data_lines / len(lines) > common.DATA_IN_TEXT_THRESHOLD


def callers_of(group, symbol):
    arguments = ["refs"] + common.swift_section_input_arguments(group) + ["--symbol", symbol, "--json"]
    if group["input"] == "cache":
        arguments += ["--in-image", group["image"]]
    references = json.loads(common.run_swift_section(arguments))["references"]
    return {common.parse_address(reference["function"]["address"]) for reference in references}


def draw(random_generator, candidates, count, group, taken, description):
    shuffled = list(candidates)
    random_generator.shuffle(shuffled)
    picks = []
    excluded = common.EXCLUDED_FUNCTIONS.get(group["identifier"], {})
    for row in shuffled:
        if len(picks) == count:
            break
        if row["address"] in taken or row["address"] in excluded:
            continue
        if is_data_in_text(group, row["address"]):
            print("  skipped %#x: mostly udf or .long" % row["address"])
            continue
        picks.append(row)
        taken.add(row["address"])
    if len(picks) < count:
        raise SystemExit("%s: only %d of %d functions for %s" % (group["identifier"], len(picks), count, description))
    return picks


def sample_record(group, row, shape, size_stratum):
    return {
        "group": group["identifier"],
        "address": "%#x" % row["address"],
        "size": row["size"],
        "name": row.get("name"),
        "displayName": row.get("displayName"),
        "nameSource": row.get("nameSource"),
        "shape": shape,
        "stratum": size_stratum or stratum(row["size"]) or "outside the ranges",
    }


def main():
    random_generator = random.Random(common.SAMPLE_SEED)
    version = common.run_swift_section(["--version"]).strip()
    samples = []
    for group in common.SAMPLE_GROUPS:
        print("%s: listing functions" % group["identifier"])
        rows = listing(group)
        rows_by_address = {row["address"]: row for row in rows}
        language_rows = [row for row in rows if matches_language(row, group["language"])]
        taken = set()

        for pin in group["pinned"]:
            if "name" in pin:
                found = [row for row in rows if pin["name"] in (row.get("name"), row.get("displayName"))]
                if len(found) != 1:
                    raise SystemExit("%s: %d functions named %s" % (group["identifier"], len(found), pin["name"]))
                taken.add(found[0]["address"])
                samples.append(sample_record(group, found[0], pin["shape"], None))
            elif "address" in pin:
                if pin["address"] not in rows_by_address:
                    raise SystemExit("%s: no function starts at %#x" % (group["identifier"], pin["address"]))
                taken.add(pin["address"])
                samples.append(sample_record(group, rows_by_address[pin["address"]], pin["shape"], None))
            elif "callers_of" in pin:
                callers = callers_of(group, pin["callers_of"])
                candidates = [row for row in language_rows if row["address"] in callers and stratum(row["size"])]
                for row in draw(random_generator, candidates, pin["count"], group, taken, pin["shape"]):
                    samples.append(sample_record(group, row, pin["shape"], None))
            elif "selector_colons_at_least" in pin:
                candidates = [
                    row for row in language_rows
                    if objc_selector(row.get("displayName")).count(":") >= pin["selector_colons_at_least"] and stratum(row["size"])
                ]
                for row in draw(random_generator, candidates, pin["count"], group, taken, pin["shape"]):
                    samples.append(sample_record(group, row, pin["shape"], None))

        for size_stratum, count in group["random_counts"].items():
            candidates = [row for row in language_rows if stratum(row["size"]) == size_stratum]
            for row in draw(random_generator, candidates, count, group, taken, size_stratum):
                samples.append(sample_record(group, row, None, size_stratum))
        print("%s: %d functions" % (group["identifier"], sum(1 for sample in samples if sample["group"] == group["identifier"])))

    common.write_json(common.SAMPLES_PATH, {
        "seed": common.SAMPLE_SEED,
        "swiftSectionVersion": version,
        "dyldSharedCache": common.DYLD_SHARED_CACHE,
        "controlCenter": common.CONTROL_CENTER,
        "samples": samples,
    })
    print("wrote %s: %d functions" % (common.SAMPLES_PATH, len(samples)))


if __name__ == "__main__":
    os.makedirs(common.work_path("listings"), exist_ok=True)
    main()
