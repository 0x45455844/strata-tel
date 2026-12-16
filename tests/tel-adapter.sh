#!/bin/sh
# tests/tel-adapter.sh — the adapter gate: strata-tel speaks the schema.
#
# The adapter (tel_schema.to_common, engine="strata") turns a /metrics dict
# into the 14 common fields through the SAME map the copied schema's
# validator pins — value-for-value against fixtures/strata_metrics.json — and render()
# carries the native dashboard AND the common block. The fixture is an idle
# dump: live.* nulls and the map's ABSENTs pin as "no value now" (None), so
# both readings are pinned, not just the busy ones. Mutations, both ways: a
# broken mapped path, a changed fixture value, and a render that lost its
# common block each fail the pins for the right reason. No engine, no server:
# the fixture is the surface.

set -u

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
repo=$(dirname -- "$here")
scratch=$(mktemp -d "${TMPDIR:-/tmp}/tel-adapter.XXXXXX")
trap 'rm -rf "$scratch"' EXIT INT TERM

fails=0
ok() { echo "  ok   — $1"; }
bad() { echo "  FAIL — $1"; fails=$((fails + 1)); }

cat >"$scratch/check.py" <<'PY'
"""Pin the adapter + render against ROOT. Usage: check.py ROOT
Exit 0 when every pin holds, 1 with one line per broken pin."""
import importlib.machinery, importlib.util, json, sys
from pathlib import Path

sys.dont_write_bytecode = True  # the gate must not leave __pycache__/ in the repo
root = Path(sys.argv[1])

def load(name, filename):
    loader = importlib.machinery.SourceFileLoader(name, str(root / filename))
    spec = importlib.util.spec_from_loader(name, loader)
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    return mod

st = load("strata_tel", "strata-tel")   # imports tel_schema from ROOT's dir
ts = st.tel_schema
metrics = json.loads((root / "fixtures" / "strata_metrics.json").read_text())

# The recorded fixture's values — literals on purpose: the pin is against
# the fixture, not against the adapter's own reading of it. None is a pin too:
# live.* nulls between generations and the map's ABSENTs all read "no value now".
EXPECTED = {
    "decode_tok_s": None,                # live.tok_s — null while idle
    "prefill_tok_s": None,               # live.prefill_tok_s_mean — null while idle
    "ttft_ms": None,                     # ABSENT: /metrics/prometheus histograms only
    "cache_hits": 1,
    "cache_reused_tokens": 8009,
    "memory_current_bytes": 1346420736,
    "memory_limit_bytes": 115448725504,
    "queue_waiting": 0,
    "requests_submitted": None,          # ABSENT: no submitted counter
    "requests_completed": 2,
    "requests_failed": None,             # ABSENT: no failure counter
    "decode_tokens_total": 262,
    "drafted_tokens": 156,
    "accepted_draft_tokens": 114,
}

fails = 0
def check(name, cond):
    global fails
    if cond:
        print(f"  ok   — {name}")
    else:
        print(f"  FAIL — {name}")
        fails += 1

common = ts.to_common(metrics, engine="strata")
check("the adapter emits every spine field", sorted(common) == sorted(ts.FIELD_NAMES))
for field, expected in EXPECTED.items():
    check(f"{field} = {expected} on the recorded fixture", common.get(field) == expected)

out = st.render(metrics)
check("render carries the native view", out.startswith("== strata ·"))
check("render carries the common view", "== common schema" in out)
block = out.split("== common schema", 1)[1] if "== common schema" in out else ""
for field in ts.FIELD_NAMES:
    check(f"the block speaks {field} — schema drift shows up here", field in block)
for pinned in [
    "decode_tok_s ?  prefill_tok_s ?  ttft_ms ?",
    "cache_hits 1  cache_reused_tokens 8009 tok",
    "memory_current_bytes 1.25 G  memory_limit_bytes 107.52 G",
    "queue_waiting 0",
    "requests_submitted ?  requests_completed 2  requests_failed ?",
    "decode_tokens_total 262 tok  drafted_tokens 156  accepted_draft_tokens 114",
]:
    check(f"the common block shows {pinned.split('  ')[0].split(' ')[0]} as pinned", pinned in out)

sys.exit(1 if fails else 0)
PY

echo "== the adapter + render pin against the recorded fixture =="
python3 "$scratch/check.py" "$repo" && ok "all 14 fields and the rendered block" \
    || bad "the pins broke on the unmutated repo"

mutate() {  # mutate NAME — copy the repo's pinned files into $scratch/NAME
    name=$1
    root="$scratch/$name"
    mkdir -p "$root/fixtures"
    cp "$repo/strata-tel" "$repo/tel_schema.py" "$root/"
    cp "$repo/fixtures/strata_metrics.json" "$root/fixtures/"
}

echo "== a broken mapped path turns the adapter pins red =="
mutate broken-path
python3 - "$scratch/broken-path/tel_schema.py" <<'PY'
import sys
p = sys.argv[1]
src = open(p).read()
assert '"requests_completed": {"path": "totals.requests"}' in src
open(p, "w").write(src.replace(
    '"requests_completed": {"path": "totals.requests"}',
    '"requests_completed": {"path": "totals.requests_BOGUS"}'))
PY
python3 "$scratch/check.py" "$scratch/broken-path" 2>/dev/null \
    && bad "a bogus requests_completed path passed the pins" \
    || ok "requests_completed pointed at a bogus path: red"

echo "== a changed fixture value turns the value pins red =="
mutate changed-fixture
python3 - "$scratch/changed-fixture/fixtures/strata_metrics.json" <<'PY'
import json, sys
p = sys.argv[1]
d = json.load(open(p))
d["totals"]["requests"] = 3   # the fixture moved; a literal pin must notice
json.dump(d, open(p, "w"))
PY
python3 "$scratch/check.py" "$scratch/changed-fixture" 2>/dev/null \
    && bad "totals.requests 2->3 in the fixture passed the literal pin" \
    || ok "totals.requests moved off the pinned literal: red"

echo "== a render that lost its common block turns the block pins red =="
mutate no-common-block
python3 - "$scratch/no-common-block/strata-tel" <<'PY'
import sys
p = sys.argv[1]
src = open(p).read()
assert '"== common schema",' in src
open(p, "w").write(src.replace('"== common schema",', '"== common schmea",'))
PY
python3 "$scratch/check.py" "$scratch/no-common-block" 2>/dev/null \
    && bad "a render without its common block passed" \
    || ok "the common block renamed away: red"

echo
[ $fails -eq 0 ] && echo "ALL PASS" || echo "FAILURES"
exit $fails