"""Scores both readings against the ground truth and writes the report.

Length: characters and lines of what an agent reads — `swift-section
disassemble`'s text in both styles (aligned, and `--compact`), and Hex-Rays'
pseudocode as the MCP `decompile` tool returns it by default (with its
`/*0x…*/` line addresses), plus the whole JSON of every page the tool needs.
Tokens are approximated as characters / 4; the report says so.

Facts: every ground-truth fact is, in each reading, named correctly, named
wrongly or missing.
- swift-section: the fact's instruction line. Its own analysis must state the
  ground truth's key there, and the comment must show it. The aligned text is
  read through the JSON's line of each instruction; the compact text by the
  line starting with the fact's offset into the function (`+0x1c`), the
  fact's address less the function's start, with the same rule. The compact
  text is scored apart and changes neither of the other two scores.
- Hex-Rays: the decompiled tree's calls and objects. One referring to the
  fact's target address is judged by what Hex-Rays prints for it: the right
  name (any symbol of the address the call reaches counts), another name, or
  an address (`sub_…`, `MEMORY[…]`, `unk_…`) or IDA's made-up name of a
  string (`cfstr_…`), which names nothing and counts as missing. A fact no
  item refers to by address can still be matched by name to an item left
  over: Hex-Rays reached the same function another way, or wrote a
  `_objc_msgSend$<selector>` stub as `objc_msgSend(receiver, "<selector>")`.
  Strings, selectors and classes the pseudocode prints that no fact of the
  function accounts for are counted apart: that is where a name read from the
  wrong address would show.

Structural errors are found by hand: the script lists candidates —
an `objc_begin_catch` call the pseudocode lost, an Objective-C method whose
prototype has fewer arguments than its selector, floating-point registers
beyond the first written before a `ret` while the prototype returns at most
one, `d0` written before a `ret` while the prototype returns no floating-point
value, code after IDA's end of the function, a decompilation that failed — and
`structural-verdicts.tsv` (committed beside the scripts) records each
verdict, `confirmed` or `rejected`.

Writes `report.md`, `details.tsv` (one column per reading) and `structural-candidates.tsv` into the
work directory and prints the report.
"""
import collections
import json
import os
import re
import statistics
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import ground_truth  # noqa: E402
import measurement_common as common  # noqa: E402

KINDS = ("call", "selector", "string", "class")
OUTCOMES = ("correct", "wrong", "missing")
CATCH_ENTRY_POINTS = ("objc_begin_catch", "cxa_begin_catch")
FLOATING_POINT_RETURN_REGISTERS = {"d1", "d2", "d3", "s1", "s2", "s3", "v1", "v2", "v3", "q1", "q2", "q3"}
FIRST_FLOATING_POINT_RETURN_REGISTERS = {"d0", "s0", "v0", "q0"}
BLOCK_ENDING_MNEMONICS = ("b", "br", "braa", "brab", "braaz", "brabz", "ret", "retaa", "retab")
RETURN_MNEMONICS = ("ret", "retaa", "retab")
# IDA's made-up names for a string: `cfstr_EnableFocusIte`, `aAppleinternalL_2`.
STRING_AUTOMATIC_NAME = re.compile(r"&?(?:cfstr_|stru_|a[A-Z0-9])")
# The start of a compact line: the instruction's offset into the function,
# then a space and the mnemonic.
COMPACT_LINE_OFFSET = re.compile(r"\+0x([0-9a-f]+)(?: |$)")


# --- What each reading shows --------------------------------------------


def shows(kind, key, text):
    """Whether a piece of printed text names this fact's key."""
    if kind == "call":
        return bool(text.strip()) and not common.address_like(text) and not text.startswith(("unmapped", "indirect:"))
    if kind == "selector":
        sanitized = "objc_msgSend_" + key.replace(":", "_")
        return common.selector_pattern(key).search(text) is not None or re.search(re.escape(sanitized) + r"(?![A-Za-z0-9_])", text) is not None
    if kind == "string":
        prefix = common.escaped_like_source(key)[:30]
        return bool(prefix) and prefix in text
    return common.class_pattern(key).search(text) is not None


def agrees_with_fact(fact, key):
    return any(common.keys_agree(fact["kind"], alias, key) for alias in fact.get("aliases") or [fact["key"]])


def ours_outcome(fact, ours, lines):
    entries = ours.get((common.parse_address(fact["site"]), fact["kind"]))
    if not entries:
        return "missing"
    if not agrees_with_fact(fact, entries[0]["key"]):
        return "wrong"
    comment = ground_truth.comment_of(lines.get(fact["site"], ""))
    return "correct" if shows(fact["kind"], fact["key"], comment) else "missing"


def compact_lines_by_offset(text, function_start):
    """Each instruction line of the compact text by the offset it starts
    with. The header, the one line starting otherwise, must name the function
    start the offsets count from."""
    lines = text.splitlines()
    header = lines[0] if lines else ""
    if re.search(r"(?<![0-9a-fx])%#x(?![0-9a-f])" % function_start, header) is None:
        raise SystemExit("compact text does not start at %#x: %r" % (function_start, header))
    by_offset = {}
    for line in lines[1:]:
        match = COMPACT_LINE_OFFSET.match(line)
        if match:
            by_offset[int(match.group(1), 16)] = line
    return by_offset


def compact_outcome(fact, ours, function_start, compact_lines):
    """The fact as the compact text shows it: the analysis is the JSON's, as
    for the aligned text; the comment is the one on the line starting with
    the fact's offset."""
    entries = ours.get((common.parse_address(fact["site"]), fact["kind"]))
    if not entries:
        return "missing"
    if not agrees_with_fact(fact, entries[0]["key"]):
        return "wrong"
    line = compact_lines.get(common.parse_address(fact["site"]) - function_start)
    if line is None:
        return "missing"
    return "correct" if shows(fact["kind"], fact["key"], ground_truth.comment_of(line)) else "missing"


def mention(address, kind, key, text, resolved=None, symbol=None):
    return {"address": address, "kind": kind, "key": key, "text": text, "resolved": resolved, "symbol": symbol}


def callee_mention(address, description, text):
    """What a call in the pseudocode names, judged by IDA's name for its
    callee — the name Hex-Rays prints — or by the printed text when the
    callee is no object (a helper such as `objc_release`)."""
    name = description.get("name") or ("" if address else text.strip())
    if not address and (name.startswith("__") or re.fullmatch(r"[av]\d+", name)):
        return mention(address, "call", None, text)  # an intrinsic (`__break`) or a call through a local
    selector = common.objc_method_selector(name)
    if selector is None:
        selector = common.stub_selector(name, description.get("segment"))
    if selector is not None:
        return mention(address, "selector", selector, text, symbol=common.canonical_symbol(name))
    if not name or common.is_automatic_name(name) or not re.fullmatch(r"[A-Za-z_$][\w$.:]*", common.canonical_symbol(name) or "-"):
        return mention(address, "call", None, text)
    pointee = description.get("stubSlotPointee") or {}
    resolved = pointee.get("address") or address
    return mention(address, "call", common.canonical_symbol(name), text, resolved, common.canonical_symbol(name))


def hexrays_mentions(record):
    descriptions = record.get("itemAddresses", {})
    mentions = []
    callees = set()
    for call in record.get("calls", []):
        address = call["calleeObject"]
        if address is not None:
            callees.add((address, call["calleeText"]))
        mentions.append(callee_mention(address, descriptions.get(address) or {} if address else {}, call["calleeText"]))
    for item in record.get("objects", []):
        if item["object"] is None or (item["object"], item["text"]) in callees:
            continue
        fact = ground_truth.ida_data_fact(descriptions.get(item["object"]) or {})
        if fact:
            mentions.append(mention(item["object"], fact[0], fact[1], item["text"]))
    for literal in record.get("stringLiterals", []):
        text = literal["text"]
        if text.startswith("\"") and text.endswith("\""):
            mentions.append(mention(None, "string", text[1:-1], text))
    return mentions


def score_hexrays(facts, record):
    """Outcome per fact (same order), and the mentions no fact accounts for."""
    mentions = hexrays_mentions(record)
    used = [False] * len(mentions)
    outcomes = [None] * len(facts)
    abbreviated = [False] * len(facts)

    def refers_to_fact(candidate, fact):
        if candidate["address"] is None or candidate["address"] != fact["target"]:
            return False
        # A selector stub Hex-Rays names wrongly reads as a call to that name.
        return candidate["kind"] in ("call", "selector") if fact["kind"] in ("call", "selector") else True

    def names_fact(candidate, fact):
        if not shows(fact["kind"], fact["key"], candidate["text"]):
            return False
        if fact["kind"] == "call":
            if candidate["symbol"] is None:
                return False
            # Any symbol of the address the call reaches is a correct name.
            return agrees_with_fact(fact, candidate["symbol"]) or (candidate["resolved"] is not None and candidate["resolved"] == fact.get("resolved"))
        return True

    # 1. By the address the fact is about.
    for fact_index, fact in enumerate(facts):
        for mention_index, candidate in enumerate(mentions):
            if used[mention_index] or not refers_to_fact(candidate, fact):
                continue
            used[mention_index] = True
            if names_fact(candidate, fact):
                outcomes[fact_index] = "correct"
            elif common.address_like(candidate["text"]):
                outcomes[fact_index] = "missing"
            elif fact["kind"] == "string" and STRING_AUTOMATIC_NAME.match(candidate["text"]):
                outcomes[fact_index] = "missing"
                abbreviated[fact_index] = True
            else:
                outcomes[fact_index] = "wrong"
            break

    # 2. By name, for a fact no item refers to by address.
    for fact_index, fact in enumerate(facts):
        if outcomes[fact_index] is not None:
            continue
        for mention_index, candidate in enumerate(mentions):
            if used[mention_index]:
                continue
            # Hex-Rays turns a `_objc_msgSend$<selector>` stub into
            # `objc_msgSend(receiver, "<selector>")`: the literal names it.
            selector_as_literal = fact["kind"] == "selector" and candidate["kind"] == "string"
            direct_method_call = fact["kind"] == "call" and candidate["kind"] == "selector"
            if candidate["kind"] != fact["kind"] and not selector_as_literal and not direct_method_call:
                continue
            if selector_as_literal:
                if shows("selector", fact["key"], candidate["text"]):
                    used[mention_index] = True
                    outcomes[fact_index] = "correct"
                    break
                continue
            name = candidate["symbol"] if fact["kind"] == "call" else candidate["key"]
            if name is not None and agrees_with_fact(fact, name) and shows(fact["kind"], fact["key"], candidate["text"]):
                used[mention_index] = True
                outcomes[fact_index] = "correct"
                break
        if outcomes[fact_index] is None:
            outcomes[fact_index] = "missing"

    # Strings, selectors and classes the pseudocode prints that no fact of the
    # function accounts for: where a name from the wrong address would show.
    unexplained = [
        candidate for mention_index, candidate in enumerate(mentions)
        if not used[mention_index] and candidate["key"] is not None and candidate["kind"] in ("string", "selector", "class")
        and not any(fact["kind"] in (candidate["kind"], "selector") and agrees_with_fact(fact, candidate["key"]) for fact in facts)
    ]
    return outcomes, abbreviated, unexplained


# --- Structural candidates -----------------------------------------------


def destinations(instruction):
    operands = [operand.strip() for operand in instruction["operands"].split(",")]
    count = 2 if instruction["mnemonic"] in ("ldp", "ldnp") else 1
    return {operand.split(".")[0] for operand in operands[:count]}


def writes_floating_point_return(instructions, registers):
    """Whether one of these registers is written in the straight run of
    code before some `ret`."""
    for index, instruction in enumerate(instructions):
        if instruction["mnemonic"] not in RETURN_MNEMONICS:
            continue
        for previous in reversed(instructions[max(0, index - 16):index]):
            # A branch ends the straight run; a call does too, since a value
            # set before it is an argument, and the call returns its own.
            if previous["mnemonic"] in BLOCK_ENDING_MNEMONICS or previous["mnemonic"].startswith(("b.", "bl", "cb", "tb")):
                break
            if destinations(previous) & registers:
                return True
    return False


def structural_candidates(sample, document, record, facts, hexrays_outcomes):
    candidates = []
    if "error" in record:
        candidates.append(("decompilation failed", record["error"]))
        return candidates
    for fact, outcome in zip(facts, hexrays_outcomes):
        if fact["kind"] == "call" and fact["key"] in CATCH_ENTRY_POINTS and outcome == "missing":
            candidates.append(("@catch lost", "%s at %s is not in the pseudocode" % (fact["key"], fact["site"])))
    display_name = sample.get("displayName") or ""
    if display_name[:2] in ("-[", "+[") and " " in display_name:
        expected = 2 + display_name.split(" ", 1)[1].count(":")
        if record.get("argumentCount", expected) < expected:
            candidates.append(("signature truncated", "%d arguments in %s; the selector needs %d" % (record["argumentCount"], record.get("prototype"), expected)))
    instructions = document["functions"][0]["instructions"]
    return_type = record.get("returnType") or ""
    if writes_floating_point_return(instructions, FLOATING_POINT_RETURN_REGISTERS) and record.get("returnTypeSize", 0) < 16:
        candidates.append(("floating-point return collapsed", "returns %s (%s bytes); the code sets more than d0 before a ret" % (return_type, record.get("returnTypeSize"))))
    elif writes_floating_point_return(instructions, FIRST_FLOATING_POINT_RETURN_REGISTERS) and not any(word in return_type for word in ("double", "float", "CGFloat", "Rect", "Point", "Size", "__n128")):
        candidates.append(("floating-point return lost", "returns %s; the code sets d0 before a ret" % return_type))
    ida_end = common.parse_address(record["idaFunction"]["end"])
    chunks = [(common.parse_address(start), common.parse_address(end)) for start, end in record["idaFunction"]["chunks"]]
    outside = [fact for fact in facts if not any(start <= common.parse_address(fact["site"]) < end for start, end in chunks)]
    if outside:
        candidates.append(("code outside IDA's function", "%d facts after IDA's end %s, from %s" % (len(outside), record["idaFunction"]["end"], outside[0]["site"])))
    return candidates


def load_structural_verdicts():
    verdicts = {}
    if not os.path.exists(common.STRUCTURAL_VERDICTS_PATH):
        return verdicts
    for line in open(common.STRUCTURAL_VERDICTS_PATH):
        if line.startswith("#") or not line.strip():
            continue
        group, function, check, verdict, *note = line.rstrip("\n").split("\t")
        if group != "group":
            verdicts[(group, function, check)] = verdict
    return verdicts


# --- Report ---------------------------------------------------------------


def percentage(part, whole):
    return "%.1f%%" % (100.0 * part / whole) if whole else "-"


def ratio(part, whole):
    return "%.2f×" % (float(part) / whole) if whole else "-"


def main():
    truth = common.load_json(common.work_path("ground-truth.json"))
    timings = common.load_json(common.work_path("swift-section", "timings.json"))
    compact_timings = common.load_json(common.work_path("swift-section", "compact-timings.json"))
    verdicts = load_structural_verdicts()
    pending_count = sum(1 for _ in open(common.work_path("needs-adjudication.tsv"))) - 1

    totals = collections.defaultdict(lambda: collections.Counter())
    by_kind = collections.defaultdict(lambda: collections.Counter())
    bases = collections.Counter()
    ours_seconds, compact_seconds, hexrays_seconds, database_open_seconds = [], [], [], {}
    details = []
    candidates_rows = []
    unexplained_rows = []
    excluded = []
    starts_elsewhere = []

    for sample in common.load_samples():
        identifier = "%s %s" % (sample["group"], sample["address"])
        entry = truth[identifier]
        if entry.get("excluded"):
            excluded.append((identifier, entry["excluded"]))
            continue
        address = common.parse_address(sample["address"])
        document = common.load_json(common.sample_file("swift-section", sample["group"], address, ".json"))
        record = common.load_json(common.sample_file("hexrays", sample["group"], address, ".json"))
        ours_text = open(common.sample_file("swift-section", sample["group"], address, ".txt")).read()
        compact_text = open(common.sample_file("swift-section", sample["group"], address, ".compact.txt")).read()
        ours, _, _, _ = ground_truth.swift_section_facts(document)
        lines = {instruction["address"]: instruction["text"] for instruction in document["functions"][0]["instructions"]}
        function_start = common.parse_address(document["functions"][0]["function"]["address"])
        compact_lines = compact_lines_by_offset(compact_text, function_start)
        facts = entry["facts"]

        pages = record.get("pages", [])
        hexrays_code = "\n".join(page["code"] for page in pages)
        hexrays_json = sum(len(json.dumps(page)) for page in pages)
        for counter in (totals["all"], totals[sample["group"]]):
            counter["functions"] += 1
            counter["ours characters"] += len(ours_text)
            counter["ours lines"] += ours_text.count("\n")
            counter["compact characters"] += len(compact_text)
            counter["compact lines"] += compact_text.count("\n")
            counter["hexrays characters"] += len(hexrays_code)
            counter["hexrays lines"] += hexrays_code.count("\n") + (1 if hexrays_code else 0)
            counter["hexrays characters without addresses"] += len(record.get("codeWithoutAddresses") or "")
            counter["hexrays json characters"] += hexrays_json
            counter["hexrays calls"] += len(pages)
        ours_seconds.append(timings[identifier])
        compact_seconds.append(compact_timings[identifier])
        if "decompileSeconds" in record:
            hexrays_seconds.append(record["decompileSeconds"])
        database_open_seconds[record.get("database")] = record.get("databaseOpenSeconds")

        if not record["idaFunction"]["startsHere"]:
            starts_elsewhere.append((identifier, record["idaFunction"]["start"], record["idaFunction"]["name"]))
        hexrays_outcomes, abbreviated, unexplained = score_hexrays(facts, record)
        totals["all"]["hexrays abbreviated strings"] += sum(abbreviated)
        for fact, hexrays_outcome in zip(facts, hexrays_outcomes):
            outcome = ours_outcome(fact, ours, lines)
            compact = compact_outcome(fact, ours, function_start, compact_lines)
            bases[fact["basis"].split(":")[0]] += 1
            for counter in (totals["all"], totals[sample["group"]]):
                counter["facts"] += 1
                counter["ours " + outcome] += 1
                counter["compact " + compact] += 1
                counter["hexrays " + hexrays_outcome] += 1
            by_kind[fact["kind"]]["facts"] += 1
            by_kind[fact["kind"]]["ours " + outcome] += 1
            by_kind[fact["kind"]]["hexrays " + hexrays_outcome] += 1
            details.append((sample["group"], sample["address"], fact["site"], fact["kind"], fact["key"], fact["basis"], outcome, compact, hexrays_outcome))
        for candidate in unexplained:
            totals["all"]["hexrays unexplained names"] += 1
            totals[sample["group"]]["hexrays unexplained names"] += 1
            unexplained_rows.append((sample["group"], sample["address"], candidate["kind"], candidate["key"], candidate["text"], candidate["address"]))

        for check, evidence in structural_candidates(sample, document, record, facts, hexrays_outcomes):
            verdict = "confirmed" if check == "decompilation failed" else verdicts.get((sample["group"], sample["address"], check), "unreviewed")
            candidates_rows.append((sample["group"], sample["address"], sample.get("displayName") or "", check, verdict, evidence))
            totals["all"]["structural " + verdict] += 1
            totals[sample["group"]]["structural " + verdict] += 1

    report = []
    if pending_count > 0:
        report.append("**%d facts await adjudication and are left out** (`needs-adjudication.tsv`); these numbers are not final.\n" % pending_count)
    all_totals = totals["all"]
    report.append("## Summary (%d functions; tokens are approximated as characters / 4)\n" % all_totals["functions"])
    report.append("| | swift-section disassemble | swift-section disassemble --compact | Hex-Rays through MCP decompile |")
    report.append("|---|---|---|---|")
    report.append("| characters | %d | %d | %d (%d without line addresses) |" % (all_totals["ours characters"], all_totals["compact characters"], all_totals["hexrays characters"], all_totals["hexrays characters without addresses"]))
    report.append("| characters against Hex-Rays with line addresses | %s | %s | 1.00× |" % (ratio(all_totals["ours characters"], all_totals["hexrays characters"]), ratio(all_totals["compact characters"], all_totals["hexrays characters"])))
    report.append("| approximate tokens | %d | %d | %d |" % (all_totals["ours characters"] // 4, all_totals["compact characters"] // 4, all_totals["hexrays characters"] // 4))
    report.append("| characters of the whole tool response | %d | %d | %d (%d calls) |" % (all_totals["ours characters"], all_totals["compact characters"], all_totals["hexrays json characters"], all_totals["hexrays calls"]))
    report.append("| lines | %d | %d | %d |" % (all_totals["ours lines"], all_totals["compact lines"], all_totals["hexrays lines"]))
    for outcome in OUTCOMES:
        report.append("| facts %s | %d (%s) | %d (%s) | %d (%s) |" % (
            outcome, all_totals["ours " + outcome], percentage(all_totals["ours " + outcome], all_totals["facts"]),
            all_totals["compact " + outcome], percentage(all_totals["compact " + outcome], all_totals["facts"]),
            all_totals["hexrays " + outcome], percentage(all_totals["hexrays " + outcome], all_totals["facts"]),
        ))
    report.append("| of the missing: strings shown only by IDA's made-up name (`cfstr_…`) | - | - | %d |" % all_totals["hexrays abbreviated strings"])
    report.append("| strings, selectors and classes printed that no fact accounts for | - | - | %d |" % all_totals["hexrays unexplained names"])
    report.append("| structural errors | - | - | %d confirmed, %d unreviewed, %d rejected |" % (all_totals["structural confirmed"], all_totals["structural unreviewed"], all_totals["structural rejected"]))
    report.append("| median seconds per function | %.3f (a process per call, cache opened each time) | %.3f (the same) | %.3f (decompilation only; opening the databases: %s) |" % (
        statistics.median(ours_seconds) if ours_seconds else 0, statistics.median(compact_seconds) if compact_seconds else 0,
        statistics.median(hexrays_seconds) if hexrays_seconds else 0,
        ", ".join("%s %.0f s" % (os.path.basename(path), seconds) for path, seconds in database_open_seconds.items() if seconds is not None),
    ))
    report.append("\nCompact text, facts found on the line at their offset: %d correct, %d wrong, %d missing of %d." % (
        all_totals["compact correct"], all_totals["compact wrong"], all_totals["compact missing"], all_totals["facts"],
    ))
    report.append("\nGround truth: %d facts — %s.\n" % (all_totals["facts"], ", ".join("%s %d" % item for item in sorted(bases.items()))))

    report.append("## By group\n")
    report.append("| group | functions | characters (ours / compact / Hex-Rays) | correct (ours / Hex-Rays) | wrong | missing | compact (correct / wrong / missing) | structural (confirmed / unreviewed) |")
    report.append("|---|---|---|---|---|---|---|---|")
    for group in common.SAMPLE_GROUPS:
        counter = totals[group["identifier"]]
        report.append("| %s | %d | %d / %d / %d | %d / %d of %d | %d / %d | %d / %d | %d / %d / %d | %d / %d |" % (
            group["identifier"], counter["functions"], counter["ours characters"], counter["compact characters"], counter["hexrays characters"],
            counter["ours correct"], counter["hexrays correct"], counter["facts"], counter["ours wrong"], counter["hexrays wrong"],
            counter["ours missing"], counter["hexrays missing"],
            counter["compact correct"], counter["compact wrong"], counter["compact missing"],
            counter["structural confirmed"], counter["structural unreviewed"],
        ))

    report.append("\n## By kind of fact\n")
    report.append("| kind | facts | correct (ours / Hex-Rays) | wrong | missing |")
    report.append("|---|---|---|---|---|")
    for kind in KINDS:
        counter = by_kind[kind]
        report.append("| %s | %d | %d / %d | %d / %d | %d / %d |" % (
            kind, counter["facts"], counter["ours correct"], counter["hexrays correct"],
            counter["ours wrong"], counter["hexrays wrong"], counter["ours missing"], counter["hexrays missing"],
        ))

    report.append("\n## Structural candidates\n")
    for row in candidates_rows:
        report.append("- %s %s `%s` — %s (%s): %s" % (row[0], row[1], row[2], row[3], row[4], row[5]))
    if starts_elsewhere:
        report.append("\n## Functions IDA starts elsewhere (Hex-Rays decompiled IDA's function holding the address)\n")
        for identifier, start, name in starts_elsewhere:
            report.append("- %s: IDA's function starts at %s (%s)" % (identifier, start, name))
    if excluded:
        report.append("\n## Excluded functions\n")
        for identifier, reason in excluded:
            report.append("- %s: %s" % (identifier, reason))

    text = "\n".join(report) + "\n"
    with open(common.work_path("report.md"), "w") as file:
        file.write(text)
    ground_truth.write_tsv(common.work_path("details.tsv"), ["group", "function", "site", "kind", "key", "basis", "swift-section", "swift-section compact", "Hex-Rays"], details)
    ground_truth.write_tsv(common.work_path("structural-candidates.tsv"), ["group", "function", "name", "check", "verdict", "evidence"], candidates_rows)
    ground_truth.write_tsv(common.work_path("hexrays-unexplained-names.tsv"), ["group", "function", "kind", "key", "printed", "address"], unexplained_rows)
    print(text)


if __name__ == "__main__":
    main()
