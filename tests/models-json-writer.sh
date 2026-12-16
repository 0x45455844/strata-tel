#!/bin/sh
# tests/models-json-writer.sh — gate for the models.json writer inside strata-up.
#
# What it protects: the row pi resolves its Strata model from. The contract in
# two sentences — strata-up keeps ONE provider per port and ENSURES the ONE
# model the run config names in it (add-if-missing: appended when absent, kept
# as written when present, and no row is ever dropped), and the ENSURE path
# states the CONTEXT of nothing: sampling is server-side (shared settings).
# The context-window ruling (engines.md § Context window) amends the regime at
# the LAUNCH level: the served window — the engine's own /metrics answer,
# machine-written on every verified up — lands in the row this launch
# maintains (case 8). Everything else in the file is the author's,
# and a launch must leave it alone.
#
# Three failures it exists to catch, all silent:
#   * a dropped sibling row: a launch that serves one model must not delete the
#     rows other authors tuned — one ling spin replaced two qwen rows away and
#     they were restored by hand from git;
#   * the ENSURE path writing a `contextWindow` into a row (case 1): every row
#     this writer creates is loopback by construction, so every one of them is
#     a row the scout probes and re-registers at startup — a HAND-TYPED number
#     there is the wrong place for the window. The context-window ruling amends
#     the regime at the LAUNCH level: the post-up write (case 8) states the
#     SERVED window — the engine's own answer, machine-written on every
#     verified up — which is the fact the scout re-probes from the same
#     endpoint. The ensure silence stands.
#   * a provider adopted by PORT ALONE (case 7): on a box that declares a remote
#     engine under the same port number, that is another Mac's entry, and writing
#     through it swaps in this box's key and deletes a hand-authored row.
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
# silent <label> <needle>  — the line must NOT be there
silent() { case "$out" in *"$2"*) bad "$1 — output was: $out";; *) ok "$1";; esac; }

# ------------------------------------------------------------- the writer ----
# Extracted, not copied: a second copy of the writer is a second answer, and the
# suite would then pin a file nobody runs. The marker is PYWRITER and not PYEOF
# because strata-up has a second python heredoc (the run-config reader), and a
# range that lands on the wrong one would test the wrong code in silence.
sed -n "/<<'PYWRITER'/,/^PYWRITER$/p" "$up" | sed '1d;$d' > "$t/writer.py" || exit 1
[ -s "$t/writer.py" ] || { echo "  FAIL no PYWRITER writer found in strata-up"; exit 1; }
blocks=$(grep -c "PYWRITER" "$up")
expect "the extraction window is the whole writer (one PYWRITER block)" "$blocks" "2"

run_writer() {  # run_writer <file> <provider> <model> <port> <key-ref> <vision> [served-ctx]
	if [ "$#" -ge 7 ]; then
		out=$(python3 "$t/writer.py" "$1" "$2" "$3" "$4" "$5" "$6" "$7" 2>&1) \
			|| { bad "writer exited: $out"; return; }
	else
		out=$(python3 "$t/writer.py" "$1" "$2" "$3" "$4" "$5" "$6" 2>&1) \
			|| { bad "writer exited: $out"; return; }
	fi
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
# context-length error. The re-point path finds its row by LOOPBACK HOST and port
# (case 7), so loopback rows are the only rows it can reach at all — and the rule
# it obeys is the origin-free one anyway: never state a window. A row that
# already carries one was typed by its author, and this script has no business
# with it whichever machine the row points at.
#
# THE GATE for roadmap G1c, as the context-window ruling amends it:
# `CTX=128k strata-up` still dials the engine — the ctx write (the flag the
# config names) and the ctx-drift notes are strata-up's job — but the
# configured number never reaches the row. What the row may carry is the
# SERVED window only: the engine's own /metrics answer, machine-written on
# every verified up (case 8). A configured CTX is a request, not the
# engine's cap.
win="$t/window.json"
run_writer "$win" Strata "unsloth/A:Q4" 8080 'REF' 1
expect "a created row carries NO contextWindow" \
	"$(get "$win" "['providers']['Strata']['models'][0].get('contextWindow')")" "null"
expect "…and no maxTokens either" \
	"$(get "$win" "['providers']['Strata']['models'][0].get('maxTokens')")" "null"
expect "…and the only context number the launcher hands the writer is the engine's own read" \
	"$(grep -c 'SERVED_CTX="\$LIVE_CTX"' "$up")" "1"
expect "…the writer call carries that served read" \
	"$(grep 'MODELS_JSON' "$up" | grep -cF '"$SERVED_CTX"')" "1"
expect "…and no line hands the writer the configured dial" \
	"$(grep 'MODELS_JSON' "$up" | grep -cF '"$CTX"')" "0"
expect "…and the writer assigns the field on exactly one path — the served one" \
	"$(grep -cF '["contextWindow"]' "$up")" "1"

# The dial itself stays: `CTX` is what gets the engine to serve the window in the
# first place, so a suite that only checks the row would pass a launch that
# forgot to configure the server too.
[ "$(grep -c 'CTX="\${CTX:-}"' "$up")" = 1 ] && dial=yes || dial=no
expect "the CTX dial is still there (the launcher still configures the engine)" "$dial" "yes"
says "and the writer still says it wrote no sampling" "no samplingParams"

# The other half of the same silence: this script neither states the window nor
# wipes one. A row that had none must still have none after a re-point — the
# create path is not the only one that writes a row. (The served call, case 8,
# is the one exception, and only on the row that names the served id.)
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

# --- 3. add-if-missing, never delete ----------------------------------------
# The array is pi's model list AND the file is tracked: a launch serves one
# model, it does not own the list. The served model's row is ensured — kept
# exactly as found when present — and every sibling stays as written, tuned
# fields and all. (The old rule rebuilt the array around the launch's model and
# printed the dropped rows for copy-back; that announced the loss but was the
# loss.)
one="$t/one-model.json"
write_fixture "$one" "{'Strata':{'baseUrl':'http://127.0.0.1:8080/v1','apiKey':'k','models':[\
{'id':'unsloth/A:Q4','samplingParams':{'temperature':0.5}},\
{'id':'unsloth/OLD:Q3','samplingParams':{'temperature':1.0}}]}}"
run_writer "$one" Strata "unsloth/A:Q4" 8080 k 1
expect "the launch keeps EVERY row, the served one's tuned fields as written" \
	"$(get "$one" "['providers']['Strata']['models']")" \
	'[{"id": "unsloth/A:Q4", "samplingParams": {"temperature": 0.5}}, {"id": "unsloth/OLD:Q3", "samplingParams": {"temperature": 1.0}}]'
silent "…and says nothing about dropping, because there is no dropping" "no longer lists"

# A launch of a DIFFERENT weight appends its stub beside the old row: the tuned
# fields stay with the id their author tuned them for.
swap="$t/swap.json"
write_fixture "$swap" "{'Strata':{'baseUrl':'http://127.0.0.1:8080/v1','apiKey':'k','models':[\
{'id':'unsloth/A:Q4','samplingParams':{'temperature':0.5}}]}}"
run_writer "$swap" Strata "unsloth/B:Q6" 8080 k 1
expect "a swap appends a clean stub for the new weight beside the old row" \
	"$(get "$swap" "['providers']['Strata']['models']")" \
	'[{"id": "unsloth/A:Q4", "samplingParams": {"temperature": 0.5}}, {"id": "unsloth/B:Q6", "input": ["text", "image"], "reasoning": true}]'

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
expect "…while the live array keeps the original and appends each new weight" \
	"$(get "$bak" "['providers']['Strata']['models']")" \
	'[{"id": "unsloth/ORIGINAL:Q1"}, {"id": "unsloth/SECOND:Q2", "input": ["text", "image"], "reasoning": true}, {"id": "unsloth/THIRD:Q3", "input": ["text", "image"], "reasoning": true}]'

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
says "…with a warning naming what it refused" "is not this port's engine"

# --- 7. a port number does not identify a machine ---------------------------
# The match is by port, and a suffix match on `:8080` also matches
# `http://100.90.65.49:8080/v1`: another Mac's engine, on the same number, on a
# box that runs both. Adopting it wrote that provider's apiKey with THIS box's
# local key reference (so every request to the remote engine authenticates with a
# key it was never handed) and replaced its one model row with a local id, which
# the remote server 404s. Measured before the fix: the remote entry came back as
# `{'apiKey': 'REF', 'models': [{'id': 'unsloth/A:Q4', …}]}`.
remote="$t/remote.json"
write_fixture "$remote" "{'Strata2':{'baseUrl':'http://100.90.65.49:8080/v1','apiKey':'remote-key','models':[{'id':'other/Mac','contextWindow':262144,'maxTokens':16384}]}}"
run_writer "$remote" Strata "unsloth/A:Q4" 8080 'local-ref' 1
silent "…so it is not adopted: no 'adopting' note in the launch output" "adopting"
expect "…so its key reference is untouched" \
	"$(get "$remote" "['providers']['Strata2']['apiKey']")" '"remote-key"'
expect "…its hand-authored row survives, window and all" \
	"$(get "$remote" "['providers']['Strata2']['models']")" \
	'[{"contextWindow": 262144, "id": "other/Mac", "maxTokens": 16384}]'
expect "…and the launch puts its own row on the loopback origin instead" \
	"$(get "$remote" "['providers']['Strata']['baseUrl']")" '"http://127.0.0.1:8080/v1"'
expect "…created with no window of its own" \
	"$(get "$remote" "['providers']['Strata']['models'][0].get('contextWindow')")" "null"

# The same machine, named: an entry pointing at the local engine through another
# loopback spelling IS this port's engine, and is adopted rather than duplicated.
for host in localhost 127.0.0.1 ::1; do
	case "$host" in *:*) url="http://[$host]:8080/v1";; *) url="http://$host:8080/v1";; esac
	loc="$t/local-$host.json"
	write_fixture "$loc" "{'old-name':{'baseUrl':'$url','apiKey':'k','models':[{'id':'unsloth/A:Q4'}]}}"
	run_writer "$loc" Strata "unsloth/A:Q4" 8080 'REF' 1
	expect "a loopback spelling ($host) is still this port's engine" \
		"$(get "$loc" "['providers'].keys().__len__()")" "1"
done

# And a declared entry of the launcher's own name that is REMOTE on the SAME port
# is refused, not overwritten: the name is taken by something this launch does
# not own, so the local engine gets one beside it.
same="$t/same-port-remote.json"
write_fixture "$same" "{'Strata':{'baseUrl':'http://100.90.65.49:8080/v1','apiKey':'remote-key','models':[{'id':'other/Mac'}]}}"
run_writer "$same" Strata "unsloth/A:Q4" 8080 'local-ref' 1
expect "a remote entry named 'Strata' keeps its entry on the same port" \
	"$(get "$same" "['providers']['Strata']['apiKey']")" '"remote-key"'
expect "…and the local engine is written beside it" \
	"$(get "$same" "['providers']['Strata:8080']['baseUrl']")" '"http://127.0.0.1:8080/v1"'

# Both names taken and neither is this port's: the launch stops with a name in
# its mouth rather than picking one to destroy.
double="$t/double.json"
write_fixture "$double" "{'Strata':{'baseUrl':'http://100.90.65.49:8080/v1','apiKey':'a','models':[]},\
'Strata:8080':{'baseUrl':'http://100.90.65.49:8080/v1','apiKey':'b','models':[]}}"
before=$(shasum "$double" | cut -d' ' -f1)
out=$(python3 "$t/writer.py" "$double" Strata "unsloth/A:Q4" 8080 'local-ref' 1 2>&1); rc=$?
expect "a launch with nowhere to write exits non-zero" "$([ $rc -ne 0 ] && echo yes || echo no)" "yes"
says "…naming both entries it refused" "refusing to overwrite either"
expect "…and leaves models.json byte-identical" \
	"$(shasum "$double" | cut -d' ' -f1)" "$before"

# --- 8. The post-up row-write: the SERVED window, machine-written -----------
# The amendment to case 1's regime: the launcher hands the writer the window
# the engine itself answered (/metrics engine.max_context — the number the
# scout's /v1/models meta.n_ctx derives from) — never the CTX it configured.
# It lands in the row this launch maintains (the ensured one by construction),
# replacing whatever it carried: on a probed row the window is the engine's to
# state (ext-scout models-json-bootstrap.md § Who may state the context window).
# Everything else — the hand-authored sampling, maxTokens, the sibling rows —
# stays as written. The scout re-probes the same fact at session start; two
# writers, one source, the same number.
served="$t/served.json"
write_fixture "$served" "{'Strata':{'baseUrl':'http://127.0.0.1:8080/v1','apiKey':'k','models':[\
{'id':'unsloth/A:Q4','samplingParams':{'temperature':0.5}},\
{'id':'unsloth/OLD:Q3','contextWindow':999999}]}}"
run_writer "$served" Strata "unsloth/A:Q4" 8080 k 1 262144
expect "the served window lands in the row that names the served id" \
	"$(get "$served" "['providers']['Strata']['models'][0]['contextWindow']")" "262144"
expect "…and the hand-authored sampling still survives it" \
	"$(get "$served" "['providers']['Strata']['models'][0]['samplingParams']")" \
	'{"temperature": 0.5}'
expect "…the sibling row's hand-typed window is untouched" \
	"$(get "$served" "['providers']['Strata']['models'][1]['contextWindow']")" "999999"
says "…and says what it wrote" "contextWindow None -> 262144"

# A fresh box: the call ensures the stub row AND lands the window in one write —
# the served row exists by construction, so there is no note-and-skip path here
# (a writer that ran BEFORE the engine was up would need one for a row it cannot
# read; strata-up's runs after, so the served value is already in hand).
fresh_served="$t/served-fresh.json"
run_writer "$fresh_served" Strata "unsloth/A:Q4" 8080 k 1 262144
expect "a fresh box gets the stub row AND the served window in one write" \
	"$(get "$fresh_served" "['providers']['Strata']['models'][0]['contextWindow']")" "262144"

# A stale or hand-typed window on the SERVED row is replaced: the write IS the
# enforcement — pi's compaction never disagrees with the engine's cap.
stale="$t/served-stale.json"
write_fixture "$stale" "{'Strata':{'baseUrl':'http://127.0.0.1:8080/v1','apiKey':'k','models':[\
{'id':'unsloth/A:Q4','contextWindow':200000,'maxTokens':4096}]}}"
run_writer "$stale" Strata "unsloth/A:Q4" 8080 k 1 262144
expect "a hand-typed window on the served row is replaced by the engine's answer" \
	"$(get "$stale" "['providers']['Strata']['models'][0]['contextWindow']")" "262144"
expect "…while maxTokens — not this writer's to state — survives" \
	"$(get "$stale" "['providers']['Strata']['models'][0]['maxTokens']")" "4096"
says "…and says so" "contextWindow 200000 -> 262144"

# An agreeing window changes nothing.
run_writer "$served" Strata "unsloth/A:Q4" 8080 k 1 262144
says "an agreeing served window says untouched" "already 262144 — untouched"
expect "…and leaves the value as it is" \
	"$(get "$served" "['providers']['Strata']['models'][0]['contextWindow']")" "262144"

# The engine answered nothing (the empty arg is the launcher's note path): the
# row is left exactly as the ensure path finds it, window and all.
silent_row="$t/served-silent.json"
write_fixture "$silent_row" "{'Strata':{'baseUrl':'http://127.0.0.1:8080/v1','apiKey':'k','models':[\
{'id':'unsloth/A:Q4','contextWindow':200000}]}}"
run_writer "$silent_row" Strata "unsloth/A:Q4" 8080 k 1 ""
expect "an empty served arg states no window" \
	"$(get "$silent_row" "['providers']['Strata']['models'][0]['contextWindow']")" "200000"
says "…and says the number in the row is the author's, not its own" "kept as written"

# A non-numeric arg is the same silence: nothing the engine did not answer.
bad_arg="$t/served-bad.json"
write_fixture "$bad_arg" "{'Strata':{'baseUrl':'http://127.0.0.1:8080/v1','apiKey':'k','models':[\
{'id':'unsloth/A:Q4'}]}}"
run_writer "$bad_arg" Strata "unsloth/A:Q4" 8080 k 1 "256k"
expect "a non-numeric served arg states no window" \
	"$(get "$bad_arg" "['providers']['Strata']['models'][0].get('contextWindow')")" "null"

echo
[ $fail -eq 0 ] && echo "ALL PASS" || echo "FAILED"
exit $fail
