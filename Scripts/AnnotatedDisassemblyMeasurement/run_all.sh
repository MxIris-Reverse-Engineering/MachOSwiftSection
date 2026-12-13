#!/bin/zsh
# Measures swift-section's annotated disassembly against Hex-Rays pseudocode
# on the same functions. See README.md.
#   SWIFT_SECTION=<binary> ./run_all.sh
set -euo pipefail
SCRIPTS=${0:A:h}
export ANNOTATED_DISASSEMBLY_MEASUREMENT_WORK=${ANNOTATED_DISASSEMBLY_MEASUREMENT_WORK:-/tmp/annotated-disassembly-measurement}
export IDADIR=${IDADIR:-"/Applications/IDA Professional 9.4.app/Contents/MacOS"}
IDA_PYTHON=${IDA_PYTHON:-$(print -l ~/.claude/plugins/cache/mrexodia/ida-pro-mcp/*/.venv/bin/python(N) | tail -1)}
if [[ -z $IDA_PYTHON ]]; then
  print -u2 "No ida-pro-mcp plugin Python found; set IDA_PYTHON."
  exit 1
fi
mkdir -p $ANNOTATED_DISASSEMBLY_MEASUREMENT_WORK

[[ -f $SCRIPTS/samples.json ]] || /usr/bin/python3 -I $SCRIPTS/select_samples.py
/usr/bin/python3 -I $SCRIPTS/collect_swift_section.py
$IDA_PYTHON -I $SCRIPTS/collect_hexrays.py
/usr/bin/python3 -I $SCRIPTS/ground_truth.py
/usr/bin/python3 -I $SCRIPTS/score.py
