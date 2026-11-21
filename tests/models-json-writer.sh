#!/bin/sh
# tests/models-json-writer.sh — gate for the models.json writer inside strata-up.
#
# What it protects: the row pi resolves its Strata model from. The contract in
# two sentences — strata-up keeps ONE provider per port and ONE model in it, the
# model the run config names, and it states the CONTEXT of nothing: sampling is
# server-side (shared settings), the window is probed. Everything else in the
# file is the author's, and a launch must leave it alone.
#
# Two failures it exists to catch, both silent:
#   * a second model in the array: pi would offer an id the port cannot serve;
#   * a `contextWindow` in the row (case 1): every row this writer creates is
#     loopback by construction, so every one of them is a row the scout probes and
#     re-registers at startup — see the case for why a number here is the wrong
#     place for the window.
#
# Run it after touching the PYWRITER block in strata-up:
#
#     npm test                          # every suite in this repo
#     sh tests/models-json-writer.sh    # just this one; exits 0 and prints "ALL PASS"
#
# No engine, no pi, no box state: the writer is extracted from the script and run
# against fixture files in a throwaway directory.

set -u

repo=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
up="$repo/strata-up"

t=$(mktemp -d "${TMPDIR:-/tmp}/strata-models-json-writer.XXXXXX") || exit 1
cleanup() { rm -rf "$t"; }
trap cleanup EXIT INT TERM

fail=0
ok()     { echo "  ok   $1"; }
bad()    { echo "  FAIL $1"; fail=1; }
# expect <label> <actual> <want>
expect() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 — got [$2] want [$3]"; fi; }
# says <label> <needle>   (against $out from the last writer call)
says()   { case "$out" in *"$2"*) ok "$1";; *) bad "$1 — output was: $out";; esac; }

# ------------------------------------------------------------- the writer ----
# Extracted, not copied: a second copy of the writer is a second answer, and the
# suite would then pin a file nobody runs. The marker is PYWRITER and not PYEOF
# because strata-up has a second python heredoc (the run-config reader), and a
# range that lands on the wrong one would test the wrong code in silence.
sed -n "/<<'PYWRITER'/,/^PYWRITER$/p" "$up" | sed '1d;$d' > "$t/writer.py" || exit 1
[ -s "$t/writer.py" ] || { echo "  FAIL no PYWRITER writer found in strata-up"; exit 1; }
blocks=$(grep -c "PYWRITER" "$up")
expect "the extraction window is the whole writer (one PYWRITER block)" "$blocks" "2"

run_writer() {  # run_writer <file> <provider> <model> <port> <key-ref> <vision>
	out=$(python3 "$t/writer.py" "$1" "$2" "$3" "$4" "$5" "$6" 2>&1) \
		|| { bad "writer exited: $out"; return; }
}

# get <file> <python expression rooted at the document>
get() { python3 -c "
import json,sys
print(json.dumps(eval('json.load(open(sys.argv[1]))'+sys.argv[2]), sort_keys=True))" "$1" "$2"; }

write_fixture() {  # write_fixture <file> <literal python dict for providers>
	python3 -c "
import json,sys
json.dump({'providers':$2}, open(sys.argv[1],'w'), indent=2)" "$1"
}

# --- 1. the window belongs to the probe, not to this script -----------------
# A row carries `contextWindow` exactly when nothing probes it
# (ext-scout `models-json-bootstrap.md`). A row this script CREATES is loopback by
# construction — the create path writes `http://127.0.0.1:$PORT` — and the scout
# dials Strata every startup (`/v1/status` context, `/v1/models` meta.n_ctx) and
# replaces a probed provider's whole model list, so a number written here is read
# only before the first probe. pi's compaction is driven by the model's window:
# too small and the session compacts early, too big and it dies on a
# context-length error. The re-point path tests no origin at all — it finds the
# row by port suffix — so the rule it obeys is the origin-free one: never state
# the window, neither on a loopback row (the probe owns it) nor on a remote one
# (its author does).
#
# THE GATE for roadmap G1c: `CTX=128k strata-up` still dials the engine — the
# `--max-context` write and the ctx-drift notes are strata-up's job — but the row
# it writes carries no number. The launcher knows the context it configured; it
# does not own the row's window.
win="$t/window.json"
run_writer "$win" Strata "unsloth/A:Q4" 8080 'REF' 1
expect "a created row carries NO contextWindow" \
	"$(get "$win" "['providers']['Strata']['models'][0].get('contextWindow')")" "null"
expect "…and no maxTokens either" \
	"$(get "$win" "['providers']['Strata']['models'][0].get('maxTokens')")" "null"
expect "…and the launcher hands the writer no context number to write" \
	"$(grep 'MODELS_JSON' "$up" | grep -c CTX)" "0"
expect "…and the launcher never assigns the field (the four prose hits aside)" \
	"$(grep -cF '["contextWindow"]' "$up")" "0"

# The dial itself stays: `CTX` is what gets the engine to serve the window in the
# first place, so a suite that only checks the row would pass a launch that
# forgot to configure the server too.
[ "$(grep -c 'CTX="\${CTX:-}"' "$up")" = 1 ] && dial=yes || dial=no
expect "the CTX dial is still there (the launcher still configures the engine)" "$dial" "yes"
says "and the writer still says it wrote no sampling" "no samplingParams"

# The other half of the same silence: this script neither states the window nor
# wipes one. A row that had none must still have none after a re-point — the
# create path is not the only one that writes a row.
plain="$t/window-plain.json"
write_fixture "$plain" "{'Strata':{'baseUrl':'http://127.0.0.1:8080/v1','apiKey':'k','models':[\
{'id':'unsloth/A:Q4','samplingParams':{'temperature':0.5}}]}}"
run_writer "$plain" Strata "unsloth/A:Q4" 8080 k 1
expect "a launch adds no window to a row that had none" \
	"$(get "$plain" "['providers']['Strata']['models'][0].get('contextWindow')")" "null"

# And it does not wipe one either: deleting a hand-typed number would delete
# whoever typed it. The numbers here are deliberately odd — a fixture that
# happened to match a launcher's own default would pass even if the writer wrote
# a window in.
typed="$t/window-typed.json"
write_fixture "$typed" "{'Strata':{'baseUrl':'http://127.0.0.1:8080/v1','apiKey':'k','models':[\
{'id':'unsloth/A:Q4','contextWindow':200000,'maxTokens':4096}]}}"
run_writer "$typed" Strata "unsloth/A:Q4" 8080 k 1
expect "a launch leaves a hand-typed window alone" \
	"$(get "$typed" "['providers']['Strata']['models'][0].get('contextWindow')")" "200000"
expect "…and the hand-typed maxTokens" \
	"$(get "$typed" "['providers']['Strata']['models'][0].get('maxTokens')")" "4096"
says "…and the launch says the number in the row is the author's, not its own" \
	"kept as written"

# --- 2. a fresh box: the provider, the reference, one stub row --------------
f="$t/fresh.json"
run_writer "$f" Strata "unsloth/A:Q4" 8080 '!$HOME/.local/bin/strata-ctl key --show 8080' 1
expect "creates the provider on the loopback origin" \
	"$(get "$f" "['providers']['Strata']['baseUrl']")" '"http://127.0.0.1:8080/v1"'
expect "stores the key REFERENCE, never the secret" \
	"$(get "$f" "['providers']['Strata']['apiKey']")" '"!$HOME/.local/bin/strata-ctl key --show 8080"'
expect "one stub row, reasoning and vision input included" \
	"$(get "$f" "['providers']['Strata']['models']")" \
	'[{"id": "unsloth/A:Q4", "input": ["text", "image"], "reasoning": true}]'
says "and says what it wrote" "provider Strata ->"

# `vision` shapes a stub this launch CREATES; it does not rewrite an entry that
# is already there — the scout re-states modality from the live server anyway, so
# a launch is not the place to edit someone's row.
run_writer "$f" Strata "unsloth/A:Q4" 8080 k 0
expect "a later text-only launch does not rewrite the row it found" \
	"$(get "$f" "['providers']['Strata']['models'][0]['input']")" '["text", "image"]'

# --- 3. one model per provider ----------------------------------------------
# The array is pi's model list: a second entry is a model the port cannot serve,
# and a session that switches to it gets a dead id. So the array is rebuilt
# around the launch's model — and what it drops is printed in full, because a
# hand-tuned entry has to be copy-pasteable back.
one="$t/one-model.json"
write_fixture "$one" "{'Strata':{'baseUrl':'http://127.0.0.1:8080/v1','apiKey':'k','models':[\
{'id':'unsloth/A:Q4','samplingParams':{'temperature':0.5}},\
{'id':'unsloth/OLD:Q3','samplingParams':{'temperature':1.0}}]}}"
run_writer "$one" Strata "unsloth/A:Q4" 8080 k 1
expect "the launch keeps exactly ONE row, the model it served" \
	"$(get "$one" "['providers']['Strata']['models']")" \
	'[{"id": "unsloth/A:Q4", "samplingParams": {"temperature": 0.5}}]'
says "…and prints the dropped row in full, so it can be pasted back" \
	'"temperature": 1.0'

# A launch of a DIFFERENT weight replaces the row: the tuned fields of the old
# weight's entry do not follow the new id (they were tuned for another model).
swap="$t/swap.json"
write_fixture "$swap" "{'Strata':{'baseUrl':'http://127.0.0.1:8080/v1','apiKey':'k','models':[\
{'id':'unsloth/A:Q4','samplingParams':{'temperature':0.5}}]}}"
run_writer "$swap" Strata "unsloth/B:Q6" 8080 k 1
expect "a swap writes a clean stub for the new weight" \
	"$(get "$swap" "['providers']['Strata']['models']")" \
	'[{"id": "unsloth/B:Q6", "input": ["text", "image"], "reasoning": true}]'
says "…and says what it removed" "no longer lists"

# --- 4. a steady state changes nothing --------------------------------------
before=$(get "$swap" "['providers']")
run_writer "$swap" Strata "unsloth/B:Q6" 8080 k 1
expect "a launch that changes nothing leaves the providers unchanged" \
	"$(get "$swap" "['providers']")" "$before"

# --- 5. .bak is the pre-first-edit file, not the last one -------------------
bak="$t/bak.json"
write_fixture "$bak" "{'Strata':{'baseUrl':'http://127.0.0.1:8080/v1','apiKey':'k','models':[{'id':'unsloth/ORIGINAL:Q1'}]}}"
run_writer "$bak" Strata "unsloth/SECOND:Q2" 8080 k 1
run_writer "$bak" Strata "unsloth/THIRD:Q3" 8080 k 1
expect "the .bak keeps what was there before the FIRST change" \
	"$(get "$bak.bak" "['providers']['Strata']['models'][0]['id']")" '"unsloth/ORIGINAL:Q1"'
expect "…while the live row names the newest weight" \
	"$(get "$bak" "['providers']['Strata']['models'][0]['id']")" '"unsloth/THIRD:Q3"'

# --- 6. the provider is the one already pointing at the port ----------------
adopt="$t/adopt.json"
write_fixture "$adopt" "{'strata-local':{'baseUrl':'http://localhost:8080/v1','apiKey':'old','models':[{'id':'unsloth/A:Q4'}]}}"
run_writer "$adopt" Strata "unsloth/A:Q4" 8080 'REF' 1
expect "an existing provider on the port is adopted, not duplicated" \
	"$(get "$adopt" "['providers'].keys().__len__()")" "1"
expect "…its baseUrl spelling left as the author wrote it" \
	"$(get "$adopt" "['providers']['strata-local']['baseUrl']")" '"http://localhost:8080/v1"'
expect "…and its key reference refreshed" \
	"$(get "$adopt" "['providers']['strata-local']['apiKey']")" '"REF"'
says "…and the launch says which name it took" "adopting the existing provider 'strata-local'"

# A declared entry of the launcher's own name pointing at ANOTHER port is a
# different server: it keeps its entry and the launch adds one beside it.
clash="$t/clash.json"
write_fixture "$clash" "{'Strata':{'baseUrl':'http://127.0.0.1:8090/v1','apiKey':'k','models':[{'id':'other/port'}]}}"
run_writer "$clash" Strata "unsloth/A:Q4" 8080 k 1
expect "a declared Strata on another port is not clobbered" \
	"$(get "$clash" "['providers']['Strata']['models'][0]['id']")" '"other/port"'
expect "…and this port gets its own entry" \
	"$(get "$clash" "['providers']['Strata:8080']['models'][0]['id']")" '"unsloth/A:Q4"'
says "…with a warning naming both" "points at port 8090"

echo
[ $fail -eq 0 ] && echo "ALL PASS" || echo "FAILED"
exit $fail
