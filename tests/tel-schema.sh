#!/bin/sh
# tests/tel-schema.sh — the schema gate: the common telemetry schema's validator is
# green against the recorded fixture, and it FAILS when it should — a broken
# path, a dropped mapping, and a stale ABSENT (the engine grew the metric
# without the schema moving) each turn the validator red. No engine, no
# server: the fixture is the surface.

set -u

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
repo=$(dirname -- "$here")
scratch=$(mktemp -d "${TMPDIR:-/tmp}/tel-schema.XXXXXX")
trap 'rm -rf "$scratch"' EXIT INT TERM

fails=0
ok() { echo "  ok   — $1"; }
bad() { echo "  FAIL — $1"; fails=$((fails + 1)); }

cat >"$scratch/run.py" <<'PY'
"""Run the validator against a root; exit 0 green, 1 red. Usage: run.py ROOT [ENGINE...]"""
import importlib.machinery, importlib.util, sys
sys.dont_write_bytecode = True  # the gate must not leave __pycache__/ in the repo
spec = importlib.util.spec_from_file_location("tel_schema", sys.argv[1] + "/tel_schema.py")
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
from pathlib import Path
root = Path(sys.argv[2])
engines = sys.argv[3:] or list(mod.ENGINES)
findings = [f for e in engines for f in mod.check(e, root)]
for f in findings:
    print("FINDING:", f)
sys.exit(0 if not findings else 1)
PY

V() { root=$repo; if [ $# -ge 1 ]; then root=$1; shift; fi; python3 "$scratch/run.py" "$repo" "$root" "$@"; }

echo "== the validator is green against the recorded fixture =="
out=$(V 2>&1) && ok "coverage-or-ABSENT on every field" \
               || bad "validator red on the recorded fixture: $out"

echo "== a broken mapped path turns the validator red =="
rm -rf "$scratch/mut"; cp -R "$repo/fixtures" "$scratch/mut"
python3 - "$scratch/mut/strata_metrics.json" <<'PY'
import json, sys
p = sys.argv[1]
d = json.load(open(p))
del d["live"]["tok_s"]
json.dump(d, open(p, "w"))
PY
V "$scratch/mut" strata >/dev/null 2>&1 \
    && bad "a missing live.tok_s passed" \
    || ok "decode_tok_s with its source deleted: red"

echo "== a dropped mapping turns the validator red =="
cat >"$scratch/drop.py" <<'PY'
import importlib.machinery, importlib.util, sys
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("tel_schema", sys.argv[1] + "/tel_schema.py")
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
del mod.ENGINES["strata"]["map"]["cache_hits"]
sys.exit(0 if not mod.check("strata") else 1)
PY
python3 "$scratch/drop.py" "$repo" >/dev/null 2>&1 \
    && bad "a field with no mapping at all passed" \
    || ok "cache_hits unmapped: red"

echo "== a stale ABSENT turns the validator red =="
rm -rf "$scratch/mut2"; cp -R "$repo/fixtures" "$scratch/mut2"
python3 - "$scratch/mut2/strata_metrics.json" <<'PY'
import json, sys
p = sys.argv[1]
d = json.load(open(p))
d["ttft_ms"] = {"p50": 12.0}   # the engine grew TTFT; the schema must notice
json.dump(d, open(p, "w"))
PY
V "$scratch/mut2" strata >/dev/null 2>&1 \
    && bad "the engine growing a ttft key passed under the ABSENT declaration" \
    || ok "engine grew ttft_ms while the field says ABSENT: red"

echo
[ $fails -eq 0 ] && echo "ALL PASS" || echo "FAILURES"
exit $fails
