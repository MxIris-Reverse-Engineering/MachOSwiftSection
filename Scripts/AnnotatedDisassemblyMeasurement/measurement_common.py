"""Configuration and helpers shared by every script of the measurement.

The scripts run under two interpreters: the system `python3` (3.9) and the
Python of the IDA MCP plugin (3.11, which has `idapro`). This module is
imported by both, so it keeps to what 3.9 understands.
"""
import json
import os
import re
import subprocess

SCRIPT_DIRECTORY = os.path.dirname(os.path.abspath(__file__))
WORK_DIRECTORY = os.environ.get("ANNOTATED_DISASSEMBLY_MEASUREMENT_WORK", "/tmp/annotated-disassembly-measurement")
SWIFT_SECTION = os.environ.get("SWIFT_SECTION", "swift-section")
DYLD_SHARED_CACHE = os.environ.get(
    "ANNOTATED_DISASSEMBLY_MEASUREMENT_CACHE",
    "/Volumes/DyldSharedCaches/macOS/27.2/dyld_shared_cache_arm64e",
)
CACHE_DIRECTORY = os.path.dirname(DYLD_SHARED_CACHE)
CONTROL_CENTER = os.environ.get(
    "ANNOTATED_DISASSEMBLY_MEASUREMENT_CONTROL_CENTER",
    "/Volumes/RE/ControlCenter/27.2/ControlCenter",
)
SAMPLES_PATH = os.path.join(SCRIPT_DIRECTORY, "samples.json")
ADJUDICATIONS_PATH = os.path.join(SCRIPT_DIRECTORY, "adjudications.tsv")
STRUCTURAL_VERDICTS_PATH = os.path.join(SCRIPT_DIRECTORY, "structural-verdicts.tsv")

SAMPLE_SEED = 20261213

# Bytes from a function's start to the next function's start, the size
# `swift-section functions` reports. A third of the random picks comes from
# each range.
SIZE_RANGES = {
    "short": (16, 200),
    "medium": (200, 1200),
    "long": (1200, 6000),
}

# A picked function whose instructions are more than this share of `udf` and
# `.long` is data the compiler left in `__text` (a dyld cache carries no
# data-in-code ranges), and another one is drawn.
DATA_IN_TEXT_THRESHOLD = 0.25

# Addresses never picked, with the reason, filled in by hand when a pick turns
# out not to be comparable (IDA has no function there, say).
EXCLUDED_FUNCTIONS = {
    # "AppKit": {0x18a000000: "IDA has no function here"},
}

SAMPLE_GROUPS = [
    {
        "identifier": "AppKit",
        "description": "Objective-C methods of AppKit",
        "input": "cache",
        "image": "AppKit",
        "database": os.path.join(CACHE_DIRECTORY, "AppKit+UIKitCore+UIKitMacHelper+UpdateCycle.i64"),
        "language": "objc",
        "pinned": [
            {"shape": "returns NSRect in four floating-point registers", "name": "-[NSView convertRect:toView:]"},
            {"shape": "returns NSRect in four floating-point registers", "name": "-[NSWindow constrainFrameRect:toScreen:]"},
            {"shape": "@try/@catch", "callers_of": "_objc_begin_catch", "count": 2},
            {"shape": "seven or more arguments", "selector_colons_at_least": 5, "count": 2},
        ],
        "random_counts": {"short": 3, "medium": 3, "long": 3},
    },
    {
        "identifier": "SwiftUICore",
        "description": "Swift functions of SwiftUICore (macOS 27.2 has no SwiftUI database; SwiftUI's code lives mostly here)",
        "input": "cache",
        "image": "SwiftUICore",
        "database": os.path.join(CACHE_DIRECTORY, "SwiftUICore.i64"),
        "language": "swift",
        "pinned": [
            {"shape": "returns EdgeInsets in four floating-point registers", "name": "SwiftUI.EdgeInsets.init(_:edges:)"},
            {"shape": "returns CGRect in four floating-point registers", "name": "__C.CGRect.inset(by:layoutDirection:)"},
        ],
        "random_counts": {"short": 5, "medium": 4, "long": 4},
    },
    {
        "identifier": "Foundation",
        "description": "C functions of Foundation (macOS 27.2 has no CoreFoundation database)",
        "input": "cache",
        "image": "Foundation",
        "database": os.path.join(CACHE_DIRECTORY, "Foundation.i64"),
        "language": "c",
        "pinned": [
            {"shape": "@catch that unlocks and rethrows", "name": "__NSKeyValueObservationInfoCreateByRemoving"},
        ],
        "random_counts": {"short": 1, "medium": 2, "long": 1},
    },
    {
        "identifier": "ControlCenter",
        "description": "functions of ControlCenter, an app stripped of its local symbols (arm64e slice)",
        "input": "file",
        "image": CONTROL_CENTER,
        "database": os.path.join(os.path.dirname(CONTROL_CENTER), "ControlCenter.i64"),
        "language": "any",
        "pinned": [
            {"shape": "CGFloat getter whose last arithmetic Hex-Rays drops", "address": 0x1000EF31C},
        ],
        "random_counts": {"short": 1, "medium": 2, "long": 1},
    },
]

GROUPS_BY_IDENTIFIER = {group["identifier"]: group for group in SAMPLE_GROUPS}

# Names IDA makes up for an address nothing names. Such a name identifies
# nothing, so it is never a fact and never counts as naming one.
AUTOMATIC_NAME_PREFIXES = (
    "sub_", "loc_", "locret_", "nullsub_", "unk_", "byte_", "word_", "dword_",
    "qword_", "xmmword_", "off_", "stru_", "algn_", "def_", "jpt_", "j_sub_",
)

SWIFT_DISPLAY_EXCLUSIONS = (
    "outlined", "metadata accessor", "value witness", "merged ", "thunk", "metaclass",
    "type metadata", "protocol conformance descriptor",
)


def work_path(*components):
    return os.path.join(WORK_DIRECTORY, *components)


def sample_file(kind, group_identifier, address, suffix):
    directory = work_path(kind, group_identifier)
    os.makedirs(directory, exist_ok=True)
    return os.path.join(directory, "%#x%s" % (address, suffix))


def load_json(path):
    with open(path) as file:
        return json.load(file)


def write_json(path, value):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as file:
        json.dump(value, file, indent=1, sort_keys=True)
        file.write("\n")


def load_samples():
    return load_json(SAMPLES_PATH)["samples"]


def swift_section_input_arguments(group):
    if group["input"] == "cache":
        return ["--dyld-shared-cache", DYLD_SHARED_CACHE]
    return [group["image"], "-a", "arm64e"]


def run_swift_section(arguments):
    completed = subprocess.run([SWIFT_SECTION] + arguments, capture_output=True, text=True)
    if completed.returncode != 0:
        raise SystemExit("swift-section %s failed with exit code %d:\n%s" % (" ".join(arguments), completed.returncode, completed.stderr))
    return completed.stdout


def parse_address(text):
    return int(text, 16) if isinstance(text, str) else text


# --- Names --------------------------------------------------------------


def canonical_symbol(name):
    """A symbol's spelling with what the two tools add stripped: IDA's `j_`
    (thunk) and `imp_` (import) prefixes and every leading underscore (IDA
    drops one in places, Mach-O adds one)."""
    while True:
        stripped = name.lstrip("_")
        for prefix in ("j_", "imp_"):
            if stripped.startswith(prefix):
                name = stripped[len(prefix):]
                break
        else:
            return stripped


def objc_method_selector(name):
    """The selector of an Objective-C method name, `-[NSView frame]` or
    `+[NSColor(Extras) redColor]`, or None."""
    match = re.fullmatch(r"[-+]\[\S+ ([^\]]+)\]", name or "")
    return match.group(1) if match else None


def stub_selector(name, segment):
    """The selector a message-send stub sends, by the stub's name: the
    linker's `_objc_msgSend$<selector>`, or IDA's `sel_<selector>` for an
    entry of `__objc_stubs`."""
    selector = selector_of_stub(name)
    if selector is not None:
        return selector
    if name.startswith("sel_") and "objc_stubs" in (segment or ""):
        return name[len("sel_"):]
    return None


def class_of_symbol(name):
    """The class an `_OBJC_CLASS_$_<class>` symbol names; IDA calls a slot
    holding it `_OBJC_CLASS_$_<class>_ptr` (`_ptr_0` …) and a class
    reference `classRef_<class>`."""
    for prefix in ("_OBJC_CLASS_$_", "classRef_"):
        if name.startswith(prefix):
            return re.sub(r"_ptr(?:_\d+)?$", "", name[len(prefix):])
    return None


def is_automatic_name(name):
    return name is None or name == "" or canonical_symbol(name).startswith(AUTOMATIC_NAME_PREFIXES) or name.startswith(AUTOMATIC_NAME_PREFIXES)


def selector_of_stub(name):
    """The selector a `_objc_msgSend$<selector>` stub sends, or None."""
    canonical = canonical_symbol(name)
    if canonical.startswith("objc_msgSend$"):
        return canonical[len("objc_msgSend$"):]
    return None


def call_keys_agree(truth_key, other_key):
    """Whether another tool's call target names the same symbol. IDA appends
    `_0`, `_1` … to a name it has already given another address."""
    if other_key == truth_key:
        return True
    return re.fullmatch(re.escape(truth_key) + r"_\d+", other_key) is not None


def string_prefix(text, length=40):
    return text[:length]


def strings_agree(first, second):
    shorter = min(len(first), len(second), 40)
    return shorter > 0 and first[:shorter] == second[:shorter]


def keys_agree(kind, first, second):
    if kind == "call":
        return call_keys_agree(first, second) or call_keys_agree(second, first)
    if kind == "string":
        return strings_agree(first, second)
    return first == second


def escaped_like_source(text):
    """A string as a C or Objective-C literal spells it, which is how both
    tools print it."""
    escapes = {"\n": "\\n", "\r": "\\r", "\t": "\\t", "\"": "\\\"", "\\": "\\\\"}
    return "".join(escapes.get(character, character) for character in text)


def selector_pattern(selector):
    """A selector standing alone: neither more name characters nor a colon on
    either side, so `start` does not match `startAnimation:`. IDA spells the
    colons of a selector in a symbol as underscores in places."""
    spellings = {re.escape(selector), re.escape(selector.replace(":", "_"))}
    return re.compile(r"(?<![A-Za-z0-9_:])(?:%s)(?![A-Za-z0-9:])" % "|".join(sorted(spellings)))


def identifier_pattern(name):
    return re.compile(r"(?<![A-Za-z0-9_$])%s(?![A-Za-z0-9_$])" % re.escape(name))


def class_pattern(name):
    """A class name as either tool prints it: `NSView`, `class NSView`, or
    IDA's `OBJC_CLASS___NSView`, `_OBJC_CLASS_$_NSView_ptr`, `classRef_NSView`."""
    return re.compile(
        r"(?:(?<![A-Za-z0-9_$])|OBJC_CLASS___|OBJC_CLASS_\$_|classRef_)%s(?:_ptr(?:_\d+)?)?(?![A-Za-z0-9_$])" % re.escape(name)
    )


def address_like(text):
    """Text that shows an address instead of a name."""
    stripped = text.strip().lstrip("&*(")
    return stripped.startswith(("MEMORY[", "0x")) or is_automatic_name(stripped.split("(")[0].split("[")[0])
