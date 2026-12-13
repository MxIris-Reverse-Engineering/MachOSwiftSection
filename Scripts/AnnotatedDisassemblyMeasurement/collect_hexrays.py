"""Decompiles every sample with Hex-Rays, as the idalib MCP server would.

Run with the Python of the `ida-pro-mcp` plugin, which has `idapro` and the
plugin's own package (`run_all.sh` finds it), and `IDADIR` set to IDA's
`Contents/MacOS`. It must run after `collect_swift_section.py`: it also
describes, in IDA's terms, every address `swift-section` printed.

Each database is opened as an APFS clone made beside it (`cp -c`) and closed
without saving, then the clone is deleted, so the database itself is never
written — the MCP server would save it on close. It is opened without auto
analysis and without building caches, as the `reverse-engineering` skill
opens a large database.

For each function, `<address>.json` under `hexrays/` holds:
- `pages`: what the MCP `decompile` tool returns with its default arguments,
  page by page (500 lines a page, references on the first), built with the
  plugin's own functions, so the text is the text an agent reads;
- `codeWithoutAddresses`: the same pseudocode with `include_addresses=false`;
- `calls`, `objects`, `stringLiterals`: every call, global object and string
  literal of the decompiled tree, with the address it refers to and the text
  Hex-Rays prints for it, and `itemAddresses`, what IDA knows about each of
  those addresses;
- `references`: IDA's code and data references from every instruction of the
  function (the disassembler's analysis, not the decompiler's), each target
  described — for a stub, with what the slot it jumps through holds, which
  is how the ground truth keys IDA's side of a call;
- `ourAddresses`: the same description of every address `swift-section`
  printed, and `siteFunctions`, the IDA function holding each of its
  instructions;
- the prototype, the function's bounds in IDA, and the decompilation time.
"""
import os
import shutil
import subprocess
import sys
import time

import idapro  # noqa: F401  (must come before every ida_* module)
import ida_auto
import ida_bytes
import ida_funcs
import ida_hexrays
import ida_idaapi
import ida_lines
import ida_name
import ida_segment
import idautils

from ida_pro_mcp.ida_mcp import api_analysis as plugin_analysis
from ida_pro_mcp.ida_mcp import utils as plugin_utilities

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import measurement_common as common  # noqa: E402

PAGE_LINES = 500  # the tool's default max_lines
CLONE_PREFIX = ".annotated-disassembly-measurement-"
STRING_SEGMENT_WORDS = ("cstring", "methname", "OBJC_RO", "classname", "methtype", "ustring")
POINTER_SEGMENT_WORDS = ("got", "selrefs", "classrefs", "superrefs", "protorefs")


def hexadecimal(address):
    return None if address is None or address == ida_idaapi.BADADDR else "%#x" % address


def segment_name(address):
    segment = ida_segment.getseg(address)
    return ida_segment.get_segm_name(segment) if segment else None


def read_c_string(address, limit=512):
    raw = ida_bytes.get_bytes(address, limit) or b""
    end = raw.find(b"\0")
    if end <= 0:
        return None
    return raw[:end].decode("utf-8", errors="replace")


def strlit_contents(address):
    flags = ida_bytes.get_flags(address)
    if ida_bytes.is_strlit(flags):
        raw = ida_bytes.get_strlit_contents(address, -1, 0)
        if raw:
            return raw.decode("utf-8", errors="replace")
    return None


def constant_string_contents(address):
    """A `__cfstring` record: isa, flags, characters, length. A flags low byte
    of 0xd0 means UTF-16 characters."""
    flags = ida_bytes.get_qword(address + 8)
    characters = ida_bytes.get_qword(address + 16)
    length = ida_bytes.get_qword(address + 24)
    if not ida_bytes.is_mapped(characters) or length > 1 << 16:
        return None
    if flags & 0xFF == 0xD0:
        raw = ida_bytes.get_bytes(characters, length * 2) or b""
        return raw.decode("utf-16-le", errors="replace")
    raw = ida_bytes.get_bytes(characters, length) or b""
    return raw.decode("utf-8", errors="replace")


def describe_shallow(address):
    description = {"address": hexadecimal(address), "mapped": bool(ida_bytes.is_mapped(address))}
    if not description["mapped"]:
        return description
    description["name"] = ida_name.get_ea_name(address) or None
    description["shortName"] = ida_name.get_short_name(address) or None
    description["segment"] = segment_name(address)
    function = ida_funcs.get_func(address)
    description["functionStart"] = hexadecimal(function.start_ea) if function else None
    segment = description["segment"] or ""
    contents = strlit_contents(address)
    if contents is None and any(word in segment for word in STRING_SEGMENT_WORDS):
        contents = read_c_string(address)
    if contents is not None:
        description["string"] = contents
    if "__cfstring" in segment or (description["name"] or "").startswith("cfstr_"):
        description["constantString"] = constant_string_contents(address)
    return description


def stub_slot(address):
    """The pointer slot a stub's first instructions load, if any."""
    for offset in range(0, 16, 4):
        for target in idautils.DataRefsFrom(address + offset):
            if any(word in (segment_name(target) or "") for word in POINTER_SEGMENT_WORDS) or not ida_funcs.get_func(target):
                return target
    return None


def describe(address):
    """What IDA knows about an address; for a pointer slot, what the slot
    holds; for a stub, what the slot it jumps through holds (one hop each)."""
    description = describe_shallow(address)
    if not description["mapped"]:
        return description
    segment = description.get("segment") or ""
    name = description.get("name") or ""
    if "stub" in segment or "island" in segment or name.startswith("j_"):
        slot = stub_slot(address)
        if slot is not None:
            description["stubSlot"] = hexadecimal(slot)
            description["stubSlotPointee"] = describe_shallow(ida_bytes.get_qword(slot) & 0xFFFFFFFFFFFF)
    if any(word in segment for word in POINTER_SEGMENT_WORDS) or name.startswith(("selRef_", "classRef_")) or name.endswith("_ptr"):
        value = ida_bytes.get_qword(address)
        description["pointerValue"] = hexadecimal(value)
        description["pointee"] = describe_shallow(value & 0xFFFFFFFFFFFF)
    return description


def printed(expression, decompiled):
    try:
        return ida_lines.tag_remove(expression.print1(decompiled))
    except Exception as error:  # the text is evidence only; a failure is recorded, not fatal
        return "<print failed: %s>" % error


class ItemCollector(ida_hexrays.ctree_visitor_t):
    def __init__(self, decompiled):
        ida_hexrays.ctree_visitor_t.__init__(self, ida_hexrays.CV_FAST)
        self.decompiled = decompiled
        self.calls = []
        self.objects = []
        self.string_literals = []

    def visit_expr(self, expression):
        if expression.op == ida_hexrays.cot_call:
            callee = expression.x
            self.calls.append({
                "address": hexadecimal(expression.ea),
                "calleeObject": hexadecimal(callee.obj_ea) if callee.op == ida_hexrays.cot_obj else None,
                "calleeText": printed(callee, self.decompiled),
                "argumentCount": expression.a.size() if expression.a is not None else 0,
            })
        elif expression.op == ida_hexrays.cot_obj:
            self.objects.append({
                "address": hexadecimal(expression.ea),
                "object": hexadecimal(expression.obj_ea),
                "text": printed(expression, self.decompiled),
            })
        elif expression.op == ida_hexrays.cot_str:
            self.string_literals.append({"address": hexadecimal(expression.ea), "text": printed(expression, self.decompiled)})
        return 0


def mcp_pages(address, code, references):
    pages = []
    offset = 0
    while True:
        page, line_count, total_lines, more = plugin_analysis._paginate_decompile_code(code, offset, PAGE_LINES)
        result = {
            "addr": "%#x" % address,
            "code": page,
            "line_count": line_count,
            "total_lines": total_lines,
            "truncated": offset > 0 or more,
            "cursor": {"next": offset + line_count} if more else {"done": True},
        }
        if offset == 0 and references:
            plugin_analysis._attach_decompile_refs(result, references)
        pages.append(result)
        if not more or line_count == 0:
            return pages
        offset += line_count


def our_addresses(sample):
    address = common.parse_address(sample["address"])
    document = common.load_json(common.sample_file("swift-section", sample["group"], address, ".json"))
    sites = []
    targets = set()
    for function in document["functions"]:
        for instruction in function["instructions"]:
            sites.append(common.parse_address(instruction["address"]))
            if instruction.get("operandAddress"):
                targets.add(common.parse_address(instruction["operandAddress"]["address"]))
    return sites, sorted(targets)


def collect(sample):
    address = common.parse_address(sample["address"])
    record = {"group": sample["group"], "address": "%#x" % address}
    function = ida_funcs.get_func(address)
    if function is None:
        record["error"] = "IDA has no function at this address"
        return record
    record["idaFunction"] = {
        "start": hexadecimal(function.start_ea),
        "end": hexadecimal(function.end_ea),
        "name": ida_funcs.get_func_name(function.start_ea),
        "startsHere": function.start_ea == address,
        "chunks": [[hexadecimal(chunk_start), hexadecimal(chunk_end)] for chunk_start, chunk_end in idautils.Chunks(function.start_ea)],
    }

    failure = ida_hexrays.hexrays_failure_t()
    started = time.perf_counter()
    decompiled = ida_hexrays.decompile(address, failure)
    record["decompileSeconds"] = time.perf_counter() - started
    if not decompiled:
        record["error"] = "decompilation failed: %s at %s" % (failure.str, hexadecimal(failure.errea))
    else:
        code, error = plugin_utilities.decompile_function_safe(address, include_addresses=True)
        code_without_addresses, _ = plugin_utilities.decompile_function_safe(address, include_addresses=False)
        references = plugin_analysis._collect_decompile_refs(decompiled)
        record["pages"] = mcp_pages(address, code or "", references)
        record["codeWithoutAddresses"] = code_without_addresses
        if error:
            record["error"] = error
        collector = ItemCollector(decompiled)
        collector.apply_to(decompiled.body, None)
        record["calls"] = collector.calls
        record["objects"] = collector.objects
        record["stringLiterals"] = collector.string_literals
        item_addresses = {call["calleeObject"] for call in collector.calls if call["calleeObject"]}
        item_addresses |= {item["object"] for item in collector.objects if item["object"]}
        record["itemAddresses"] = {item_address: describe(int(item_address, 16)) for item_address in sorted(item_addresses)}
        function_type = decompiled.type
        return_type = function_type.get_rettype()
        record["prototype"] = str(function_type)
        record["argumentCount"] = function_type.get_nargs()
        record["returnType"] = str(return_type)
        record["returnTypeSize"] = return_type.get_size()

    references = []
    for site in idautils.FuncItems(function.start_ea):
        for target in idautils.CodeRefsFrom(site, False):
            if not ida_funcs.func_contains(function, target):
                references.append({"site": hexadecimal(site), "target": hexadecimal(target), "type": "code", "description": describe(target)})
        for target in idautils.DataRefsFrom(site):
            references.append({"site": hexadecimal(site), "target": hexadecimal(target), "type": "data", "description": describe(target)})
    record["references"] = references

    sites, targets = our_addresses(sample)
    record["ourAddresses"] = {hexadecimal(target): describe(target) for target in targets}
    site_functions = {}
    for site in sites:
        holder = ida_funcs.get_func(site)
        site_functions[hexadecimal(site)] = hexadecimal(holder.start_ea) if holder else None
    record["siteFunctions"] = site_functions
    return record


def file_state(path):
    status = os.stat(path)
    return (status.st_size, status.st_mtime_ns)


def run_database(database, samples):
    state_before = file_state(database)
    clone_directory = os.path.join(os.path.dirname(database), CLONE_PREFIX + str(os.getpid()))
    os.mkdir(clone_directory)
    clone = os.path.join(clone_directory, os.path.basename(database))
    try:
        subprocess.run(["cp", "-c", database, clone], check=True)
        started = time.perf_counter()
        if idapro.open_database(clone, False) != 0:
            raise SystemExit("could not open %s" % clone)
        open_seconds = time.perf_counter() - started
        try:
            if not ida_hexrays.init_hexrays_plugin():
                raise SystemExit("Hex-Rays is not available")
            analysis_finished = bool(ida_auto.auto_is_ok())
            for sample in samples:
                record = collect(sample)
                record["database"] = database
                record["databaseOpenSeconds"] = open_seconds
                record["autoAnalysisFinished"] = analysis_finished
                common.write_json(common.sample_file("hexrays", sample["group"], common.parse_address(sample["address"]), ".json"), record)
                print("%-13s %s  %s" % (sample["group"], sample["address"], record.get("error") or "%d pages" % len(record.get("pages", []))))
        finally:
            idapro.close_database(False)
    finally:
        if os.path.basename(clone_directory).startswith(CLONE_PREFIX):
            shutil.rmtree(clone_directory)
    if file_state(database) != state_before:
        raise SystemExit("%s changed while the measurement ran" % database)


def main():
    samples_by_database = {}
    for sample in common.load_samples():
        database = common.GROUPS_BY_IDENTIFIER[sample["group"]]["database"]
        samples_by_database.setdefault(database, []).append(sample)
    for database, samples in samples_by_database.items():
        print("opening a clone of %s" % database)
        run_database(database, samples)


if __name__ == "__main__":
    main()
