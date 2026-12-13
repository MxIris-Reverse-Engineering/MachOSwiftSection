"""Builds the ground truth: the facts each sampled function's code states.

A fact is one of four kinds, the four the proposal counts:
- `call`: a `bl` or `b` to another function, keyed by the symbol it reaches
  (through any stub);
- `selector`: a message's selector — a `_objc_msgSend$<selector>` stub
  called, or a selector loaded for a classic send or as an argument;
- `string`: a C string or a constant `CFString`, keyed by its characters;
- `class`: an Objective-C class reference, keyed by the class's name.

No single tool is trusted. Two analyses state facts independently:
`swift-section`'s (the operand meanings and references of
`disassemble --json`) and IDA's disassembler (its code and data references
from each instruction — not the decompiler, which is what is measured). For
ControlCenter, `otool -tV`'s call annotations are a third voice for calls.
For every instruction and kind:
- both analyses state the same key → a fact (`agree`). A call both reach at
  the same final address is one fact even when the two name it differently:
  an address can carry several symbols (`_objc_release` and
  `_objc_release_x0`, functions identical code folding merged), and every one
  of them is a correct name (`aliases`). otool settles a disagreement about a
  call when it sides with one of them (`otool`);
- IDA also resolves a message send to the method it expects to run
  (`-[NSWindow windowRef]` beside `_objc_msgSend$windowRef`); that only
  corroborates the selector and is never a fact of its own;
- only swift-section states it, at an instruction IDA does not count as part
  of the function (a landing pad after the last `ret`, say) or about an
  address the database does not map (a selector string in libobjc, a stub
  the cache's builder shares between images) → a fact on swift-section's word
  alone (`single source: …`), listed in `single-source-facts.tsv` for spot
  checks;
- anything else — the two disagree, or only one states something IDA could
  have seen — needs a person: it goes to `needs-adjudication.tsv`, and stays
  out of the ground truth until `adjudications.tsv` (committed beside the
  scripts) says `accept <key>` or `reject` for it.

Writes `ground-truth.json`, `needs-adjudication.tsv` and
`single-source-facts.tsv` into the work directory.
"""
import collections
import os
import re
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import measurement_common as common  # noqa: E402

SELECTOR_SEGMENTS = ("methname", "OBJC_RO")
COMPLETING_MNEMONICS = (
    "add", "ldr", "ldrsw", "ldur", "ldp", "str", "stp", "stur", "ldrb", "ldrh", "ldrsb", "ldrsh", "strb", "strh",
)


def entry(key, target, resolved=None, corroborating=False):
    return {"key": key, "target": target, "resolved": resolved, "corroborating": corroborating}


# --- swift-section ------------------------------------------------------


def call_entry_from_meaning(meaning, target):
    """(kind, entry) for what a call reaches, or (None, reason)."""
    if "function" in meaning:
        name = meaning["function"].get("name")
        if not name:
            return None, "unnamed target"
        if common.parse_address(meaning["function"]["offset"]) != 0:
            return None, "branch into the middle of another function"
        return ("call", entry(common.canonical_symbol(name), target, common.parse_address(meaning["function"]["start"]))), None
    if "symbol" in meaning:
        if common.parse_address(meaning["symbol"]["offset"]) != 0:
            return None, "branch to a symbol plus an offset"
        return ("call", entry(common.canonical_symbol(meaning["symbol"]["name"]), target, target)), None
    if "stub" in meaning:
        stub_target = meaning["stub"]["target"]
        if "messageSend" in stub_target:
            return ("selector", entry(stub_target["messageSend"]["selector"], target)), None
        if "superMessageSend" in stub_target:
            return ("selector", entry(stub_target["superMessageSend"]["selector"], target)), None
        name, resolved = None, None
        if "function" in stub_target:
            name = stub_target["function"].get("name")
            resolved = common.parse_address(stub_target["function"]["address"])
        elif "importedSymbol" in stub_target:
            name = stub_target["importedSymbol"]
        if not name:
            return None, "stub to an unnamed target"
        selector = common.selector_of_stub(name)
        if selector is not None:
            return ("selector", entry(selector, target)), None
        return ("call", entry(common.canonical_symbol(name), target, resolved)), None
    return None, "call target is %s" % ",".join(sorted(meaning))


def class_of_meaning(meaning):
    """The class an operand's meaning names — the class itself, or a slot
    (GOT, class or superclass reference) holding it — or None."""
    held = meaning.get("pointerSlot", {}).get("target", meaning)
    if "objectiveCClass" in held:
        return held["objectiveCClass"]["name"]
    return common.class_of_symbol(held.get("importedSymbol") or "")


def comment_of(text):
    index = text.find(";")
    return text[index + 1:].strip() if index >= 0 else ""


def swift_section_facts(document):
    """Entries keyed by (site, kind)."""
    function = document["functions"][0]
    start = common.parse_address(function["function"]["address"])
    end = start + function["function"]["size"]
    facts = collections.defaultdict(list)
    notes = collections.Counter()
    mnemonics = {}
    for instruction in function["instructions"]:
        site = common.parse_address(instruction["address"])
        mnemonics[site] = instruction["mnemonic"]
        if instruction["mnemonic"] == "adrp":
            continue  # its page address is completed, and commented, by a later instruction
        operand = instruction.get("operandAddress")
        target = common.parse_address(operand["address"]) if operand else None
        comment = comment_of(instruction["text"])

        if instruction["mnemonic"] in ("bl", "b") and operand and operand["role"] in ("callTarget", "branchTarget"):
            if not start <= target < end:
                result, reason = call_entry_from_meaning(operand["meaning"], target)
                if result:
                    facts[(site, result[0])].append(result[1])
                else:
                    notes["swift-section: " + reason] += 1

        selectors_in_comment = re.findall(r'selector "([^"]*)"', comment)
        for selector in selectors_in_comment:
            if (site, "selector") not in facts:
                facts[(site, "selector")].append(entry(selector, target))

        if operand and not selectors_in_comment:
            meaning = operand["meaning"]
            characters = meaning.get("cString", meaning.get("constantString"))
            if characters is not None:
                facts[(site, "string")].append(entry(characters, target))
        if operand:
            class_name = class_of_meaning(operand["meaning"])
            if class_name:
                facts[(site, "class")].append(entry(class_name, target))
        for reference in instruction.get("references", []):
            reference_target = reference["target"]
            if "objectiveCClass" in reference_target and (site, "class") not in facts:
                facts[(site, "class")].append(entry(reference_target["objectiveCClass"]["name"], target))
            characters = reference_target.get("cString", reference_target.get("constantString"))
            if characters is not None and not selectors_in_comment and (site, "string") not in facts:
                facts[(site, "string")].append(entry(characters, target))
    return facts, notes, mnemonics, (start, end)


# --- IDA ----------------------------------------------------------------


def ida_code_fact(description):
    """(kind, key, resolved address) for a code reference's target, or None.
    A stub is keyed by what the slot it jumps through holds in IDA's
    database; the name IDA gives the stub itself is what Hex-Rays prints,
    and is judged in score.py, not trusted here."""
    name = description.get("name") or ""
    segment = description.get("segment") or ""
    selector = common.stub_selector(name, segment)
    if selector is not None:
        return ("selector", selector, None)
    pointee = description.get("stubSlotPointee") or {}
    resolved = common.parse_address(pointee.get("address") or description["address"])
    if pointee.get("name") and not common.is_automatic_name(pointee["name"]):
        name = pointee["name"]
    if common.is_automatic_name(name):
        return None
    selector = common.selector_of_stub(name)
    if selector is not None:
        return ("selector", selector, None)
    return ("call", common.canonical_symbol(name), resolved)


def ida_data_fact(description):
    """(kind, key) for a data reference's target, or None."""
    name = description.get("name") or ""
    segment = description.get("segment") or ""
    pointee = description.get("pointee") or {}
    if description.get("constantString") is not None:
        return ("string", description["constantString"])
    if name.startswith("selRef_") or (pointee.get("string") is not None and any(word in (pointee.get("segment") or "") for word in SELECTOR_SEGMENTS)):
        return ("selector", pointee.get("string") or name[len("selRef_"):])
    if description.get("string") is not None:
        kind = "selector" if any(word in segment for word in SELECTOR_SEGMENTS) else "string"
        return (kind, description["string"])
    for candidate in (pointee.get("name") or "", name):
        class_name = common.class_of_symbol(candidate)
        if class_name:
            return ("class", class_name)
    return None


def ida_facts(record, function_range, mnemonics):
    facts = collections.defaultdict(list)
    code_references_by_site = collections.defaultdict(list)
    for reference in record.get("references", []):
        site = common.parse_address(reference["site"])
        target = common.parse_address(reference["target"])
        if reference["type"] == "code":
            if not function_range[0] <= target < function_range[1]:
                code_references_by_site[site].append((target, reference["description"]))
            continue
        fact = ida_data_fact(reference["description"])
        if not fact:
            continue
        # IDA puts a reference on an `adrp` as well as on the instruction that
        # completes it, or on the `adrp` alone; swift-section on the
        # completing instruction. Move it there.
        if mnemonics.get(site) == "adrp":
            following = [candidate for candidate in sorted(mnemonics) if site < candidate <= site + 20 and mnemonics[candidate] in COMPLETING_MNEMONICS]
            if not following:
                continue
            site = following[0]
        if not any(common.keys_agree(fact[0], existing["key"], fact[1]) for existing in facts[(site, fact[0])]):
            facts[(site, fact[0])].append(entry(fact[1], target))

    for site, references in code_references_by_site.items():
        # A send IDA has resolved carries two references: the stub, and the
        # method IDA expects to run. The method only corroborates.
        is_send = len(references) > 1
        for target, description in references:
            method_selector = common.objc_method_selector(description.get("name") or "")
            if method_selector is not None and is_send:
                facts[(site, "selector")].append(entry(method_selector, target, corroborating=True))
                continue
            fact = ida_code_fact(description)
            if fact:
                facts[(site, fact[0])].append(entry(fact[1], target, fact[2]))
    return facts


# --- otool (standalone files) -------------------------------------------


def otool_facts():
    listing_path = common.work_path("ControlCenter.otool")
    if not os.path.exists(listing_path):
        with open(listing_path, "w") as file:
            subprocess.run(["otool", "-arch", "arm64e", "-tV", common.CONTROL_CENTER], stdout=file, check=True)
    facts = collections.defaultdict(list)
    pattern = re.compile(r"^([0-9a-f]{16})\s+(bl|b)\s+(\S+)(?:\s*;\s*(.*))?$")
    for line in open(listing_path):
        match = pattern.match(line.strip())
        if not match:
            continue
        site = int(match.group(1), 16)
        operand, comment = match.group(3), match.group(4) or ""
        if comment.startswith("symbol stub for: "):
            name = comment[len("symbol stub for: "):].split()[0]
        elif comment.startswith("Objc message: "):
            selector = re.search(r"\[\S+ ([^\]]+)\]", comment)
            if selector:
                facts[(site, "selector")].append(entry(selector.group(1), None))
            continue
        elif not operand.startswith("0x"):
            name = operand
        else:
            continue
        selector = common.selector_of_stub(name)
        if selector is not None:
            facts[(site, "selector")].append(entry(selector, None))
        else:
            facts[(site, "call")].append(entry(common.canonical_symbol(name), None))
    return facts


# --- Merging -------------------------------------------------------------


def load_adjudications():
    adjudications = {}
    if not os.path.exists(common.ADJUDICATIONS_PATH):
        return adjudications
    for line in open(common.ADJUDICATIONS_PATH):
        if line.startswith("#") or not line.strip():
            continue
        group, function, site, kind, verdict, key, *note = line.rstrip("\n").split("\t")
        if group == "group":
            continue
        adjudications[(group, function, site, kind)] = (verdict, key)
    return adjudications


def same_final_address(first, second):
    return first["resolved"] is not None and first["resolved"] == second["resolved"]


def hexadecimal(address):
    return "%#x" % address if address is not None else None


def merge(sample, ours, ida, otool, site_functions, our_addresses, ida_function_start, adjudications, pending, single_source, mnemonics):
    facts = []
    group, function = sample["group"], sample["address"]
    for site, kind in sorted(set(ours) | set(ida)):
        site_text = "%#x" % site
        swift_section_entry = (ours.get((site, kind)) or [None])[0]
        ida_entries = ida.get((site, kind), [])
        if swift_section_entry is None and all(ida_entry["corroborating"] for ida_entry in ida_entries):
            continue
        stating_entries = [ida_entry for ida_entry in ida_entries if not ida_entry["corroborating"]]
        ida_entry = next((candidate for candidate in ida_entries if swift_section_entry and common.keys_agree(kind, swift_section_entry["key"], candidate["key"])), None)
        if ida_entry is None and swift_section_entry is not None and kind == "call":
            ida_entry = next((candidate for candidate in stating_entries if same_final_address(swift_section_entry, candidate)), None)
        if ida_entry is None and stating_entries:
            ida_entry = stating_entries[0]
        otool_entry = (otool.get((site, kind)) or [None])[0]
        anchor = swift_section_entry or ida_entry
        fact = {
            "site": site_text, "kind": kind,
            "target": hexadecimal(anchor["target"]), "resolved": hexadecimal(anchor["resolved"]),
            "swiftSection": swift_section_entry["key"] if swift_section_entry else None,
            "ida": ida_entry["key"] if ida_entry else None,
            "otool": otool_entry["key"] if otool_entry else None,
        }
        fact["aliases"] = sorted({key for key in (fact["swiftSection"], fact["ida"]) if key is not None})

        adjudication = adjudications.get((group, function, site_text, kind))
        if adjudication:
            verdict, key = adjudication
            if verdict == "accept":
                facts.append(dict(fact, key=key, aliases=[key], basis="adjudicated"))
            continue

        if swift_section_entry is not None and ida_entry is not None:
            if common.keys_agree(kind, swift_section_entry["key"], ida_entry["key"]):
                facts.append(dict(fact, key=swift_section_entry["key"], basis="agree"))
                continue
            if kind == "call" and same_final_address(swift_section_entry, ida_entry):
                facts.append(dict(fact, key=swift_section_entry["key"], basis="agree (one address, two names)"))
                continue
            if otool_entry is not None and kind == "call":
                if common.keys_agree(kind, otool_entry["key"], swift_section_entry["key"]):
                    facts.append(dict(fact, key=swift_section_entry["key"], aliases=[swift_section_entry["key"]], basis="otool"))
                    continue
                if common.keys_agree(kind, otool_entry["key"], ida_entry["key"]):
                    facts.append(dict(fact, key=ida_entry["key"], aliases=[ida_entry["key"]], basis="otool"))
                    continue
            pending.append((group, function, site_text, kind, "the two disagree", fact))
            continue

        if swift_section_entry is not None:
            if otool_entry is not None and common.keys_agree(kind, otool_entry["key"], swift_section_entry["key"]):
                facts.append(dict(fact, key=swift_section_entry["key"], basis="otool"))
                continue
            if site_functions.get(site_text) != ida_function_start:
                accepted = dict(fact, key=swift_section_entry["key"], basis="single source: IDA does not count the instruction in this function")
                facts.append(accepted)
                single_source.append((group, function, accepted))
                continue
            description = our_addresses.get(fact["target"]) or {}
            if not description.get("mapped", True):
                accepted = dict(fact, key=swift_section_entry["key"], basis="single source: the IDA database does not map the target")
                facts.append(accepted)
                single_source.append((group, function, accepted))
                continue
            pending.append((group, function, site_text, kind, "only swift-section states it", fact))
            continue

        if otool_entry is not None and common.keys_agree(kind, otool_entry["key"], ida_entry["key"]):
            facts.append(dict(fact, key=ida_entry["key"], basis="otool"))
            continue
        pending.append((group, function, site_text, kind, "only IDA states it", fact))
    return merged_with_completing_loads(facts, mnemonics)


def merged_with_completing_loads(facts, mnemonics):
    """An address built by one instruction and loaded through by a later one
    (`add x8, x8, #slot; ldr x0, [x8]`) is one reference, though both lines
    carry it: a load's fact is dropped when an `add` or `adr` at most 12 bytes
    before it built the same target for the same key."""
    kept = []
    for fact in sorted(facts, key=lambda item: common.parse_address(item["site"])):
        site = common.parse_address(fact["site"])
        builder = next((
            other for other in reversed(kept)
            if other["kind"] == fact["kind"] and other["target"] == fact["target"] and other["key"] == fact["key"]
            and 0 < site - common.parse_address(other["site"]) <= 12
        ), None)
        if (
            builder is not None and fact["kind"] != "call"
            and mnemonics.get(common.parse_address(builder["site"])) in ("add", "adr") and (mnemonics.get(site) or "").startswith("ldr")
        ):
            continue
        kept.append(fact)
    return kept


def write_tsv(path, header, rows):
    with open(path, "w") as file:
        file.write("\t".join(header) + "\n")
        for row in rows:
            file.write("\t".join("" if value is None else str(value).replace("\t", " ").replace("\n", "\\n") for value in row) + "\n")


def main():
    adjudications = load_adjudications()
    otool = otool_facts() if any(sample["group"] == "ControlCenter" for sample in common.load_samples()) else {}
    pending = []
    single_source = []
    truth = {}
    for sample in common.load_samples():
        address = common.parse_address(sample["address"])
        document = common.load_json(common.sample_file("swift-section", sample["group"], address, ".json"))
        record = common.load_json(common.sample_file("hexrays", sample["group"], address, ".json"))
        ours, notes, mnemonics, function_range = swift_section_facts(document)
        if "idaFunction" not in record:
            truth["%s %s" % (sample["group"], sample["address"])] = {"excluded": record.get("error"), "facts": []}
            continue
        ida = ida_facts(record, function_range, mnemonics)
        sample_otool = {key: value for key, value in otool.items() if function_range[0] <= key[0] < function_range[1]} if sample["group"] == "ControlCenter" else {}
        facts = merge(
            sample, ours, ida, sample_otool, record.get("siteFunctions", {}), record.get("ourAddresses", {}),
            record["idaFunction"]["start"], adjudications, pending, single_source, mnemonics,
        )
        truth["%s %s" % (sample["group"], sample["address"])] = {"facts": facts, "notes": dict(notes)}

    common.write_json(common.work_path("ground-truth.json"), truth)
    write_tsv(
        common.work_path("needs-adjudication.tsv"),
        ["group", "function", "site", "kind", "why", "swift-section", "IDA", "otool", "target"],
        [(group, function, site, kind, why, fact["swiftSection"], fact["ida"], fact["otool"], fact["target"]) for group, function, site, kind, why, fact in pending],
    )
    write_tsv(
        common.work_path("single-source-facts.tsv"),
        ["group", "function", "site", "kind", "key", "basis", "target"],
        [(group, function, fact["site"], fact["kind"], fact["key"], fact["basis"], fact["target"]) for group, function, fact in single_source],
    )
    fact_count = sum(len(function_truth["facts"]) for function_truth in truth.values())
    print("%d facts in %d functions; %d single-source; %d awaiting adjudication (needs-adjudication.tsv)" % (fact_count, len(truth), len(single_source), len(pending)))


if __name__ == "__main__":
    main()
