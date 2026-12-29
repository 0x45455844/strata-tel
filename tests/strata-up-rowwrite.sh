#!/bin/sh
# tests/strata-up-rowwrite.sh — gate for the served-window wiring in strata-up.
#
# What it protects: the unidirectional row-write (engines.md § Context window):
# the SERVED window — the engine's own /metrics answer (engine.max_context, the
# number the scout's /v1/models meta.n_ctx derives from) — lands in the models.json
# row this launch maintains, on every verified up. The number the launch
# CONFIGURED (CTX, the config's declared window) is never what the row carries:
# a request is not the engine's cap. An engine that has not answered leaves the
# row alone, loudly. Nothing here touches a real engine, a real key store, or
# the real ~/.pi/agent/models.json: strata-ctl, curl and pi are fakes in a
# fixture bin, and HOME / PI_CODING_AGENT_DIR point into the fixture.
#
# The writer's own behaviour is pinned in models-json-writer.sh; this gate pins
# what the LAUNCHER hands it — the read, the reuse, the cold-restart re-read,
# and the note paths.
#
# Run it after touching strata-up's step 2/2b/3 seam:
#
#     sh tests/strata-up-rowwrite.sh    # exits 0 and prints "ALL PASS"

set -u
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
repo=$(dirname -- "$here")
scratch=$(mktemp -d "${TMPDIR:-/tmp}/strata-up-rowwrite.XXXXXX") || exit 1
cleanup() { rm -rf "$scratch"; }
trap cleanup EXIT INT TERM

fail=0
ok() { echo "  ok   $1"; }
bad() { echo "  FAIL $1" >&2; fail=1; }

box=$scratch/box
mkdir -p "$box/home/strata-install" "$box/agent" "$box/bin"
cp "$repo/strata-up" "$box/bin/strata-up"
chmod +x "$box/bin/strata-up"

# The run config: model_name unsloth/A:Q4 declaring 131072. The served window
# the fake engine answers (FAKE_CTX) is a DIFFERENT number on purpose — the row
# must carry the engine's answer, never the config's declaration.
printf '{"model_name": "unsloth/A:Q4", "args": ["--max-context", "131072"], "vision": true}\n' \
    >"$box/home/strata-install/strata-testtag.json"

# fake strata-ctl: install-dir answers the fixture, key --show answers a fake
# key, up/restart are no-ops on the log, warm answers warm (exit 1) unless
# FAKE_WARM=cold — then it reports cold, raises the flag the curl fake reads
# (the engine is mapping the pack again: /metrics answers no context), and
# exits 0 so strata-up restarts it.
cat >"$box/bin/strata-ctl" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >>"$CTL_LOG"
case "$1" in
    install-dir) echo "$HOME/strata-install" ;;
    key)
        [ "${2:-}" = "--show" ] && { echo "faked-key"; exit 0; }
        exit 0 ;;
    warm)
        if [ "${FAKE_WARM:-}" = cold ]; then
            echo "cold: the expert pack was evicted while the Mac slept"
            touch "$HOME/cold-restart.flag"
            exit 0
        fi
        exit 1 ;;
    *) exit 0 ;;
esac
EOF

# fake curl: /v1/models answers FAKE_MODEL, /metrics answers FAKE_CTX (or no
# context at all once the cold-restart flag is up), /status answers idle.
cat >"$box/bin/curl" <<'EOF'
#!/bin/sh
url=""; out=""; fmt=""; prev=""
for a in "$@"; do
    case "$prev" in
        -o) out=$a; prev=""; continue ;;
        -w) fmt=$a; prev=""; continue ;;
        -H|-m) prev=""; continue ;;
    esac
    case "$a" in
        -o|-w|-H|-m) prev=$a ;;
        http*) url=$a ;;
    esac
done
answer() {
    if [ -n "$out" ]; then printf '%s\n' "$2" >"$out"; else printf '%s\n' "$2"; fi
    [ -z "$fmt" ] || printf '%s' "$fmt" | sed "s/%{http_code}/$1/"
}
case "$url" in
    */v1/models) answer 200 "{\"data\": [{\"id\": \"${FAKE_MODEL:-}\"}]}" ;;
    */metrics)
        if [ -e "$HOME/cold-restart.flag" ]; then
            answer 200 '{"engine": {}}'
        else
            answer 200 "{\"engine\": {\"max_context\": ${FAKE_CTX:-0}}}"
        fi ;;
    */status) answer 200 '{"busy": false, "queued": 0}' ;;
    */health) answer 200 'ok' ;;
esac
exit 0
EOF

cat >"$box/bin/pi" <<'EOF'
#!/bin/sh
printf '%s\n' "$@" >>"$PI_LOG"
exit 0
EOF
chmod +x "$box/bin/strata-ctl" "$box/bin/curl" "$box/bin/pi"

# seed_models_json <contextWindow-or-empty> — the served row, plus a sibling
# whose hand-typed window must survive every row-write.
seed_models_json() {
    python3 - "$1" "$box/agent/models.json" <<'PY'
import json, sys
win = int(sys.argv[1]) if sys.argv[1] else None
row = {"id": "unsloth/A:Q4", "reasoning": True, "input": ["text", "image"],
       "samplingParams": {"temperature": 0.5}}
if win is not None:
    row["contextWindow"] = win
sibling = {"id": "unsloth/OLD:Q3", "contextWindow": 999999}
json.dump({"providers": {"Strata": {
    "baseUrl": "http://127.0.0.1:8080/v1", "api": "openai-completions",
    "apiKey": "!$HOME/.local/bin/strata-ctl key --show 8080",
    "models": [row, sibling]}}}, open(sys.argv[2], "w"), indent=2)
PY
}
seed() { seed_models_json "$1"; }

# _run_up <ENV=val...> — one strata-up run: logs and the cold flag reset, the
# exit code lands where the assertions read it. env -u first: hermetic whatever
# the outer shell exports.
_run_up() {
    rm -f "$box/ctl.log" "$box/out" "$box/rc" "$box/pi.log" "$box/home/cold-restart.flag"
    ( cd "$box" \
      && env -u CTX HOME="$box/home" \
             PI_CODING_AGENT_DIR="$box/agent" \
             PATH="$box/bin:$PATH" \
             CTL_LOG="$box/ctl.log" PI_LOG="$box/pi.log" \
             PORT=8080 STRATA_MODEL=testtag STRATA_HOME="$box/home" \
             "$@" \
             sh "$box/bin/strata-up" --continue ) >"$box/out" 2>&1
    echo "$?" >"$box/rc"
}

# row_ctx <id> — the row's contextWindow as a string, or NOROW.
row_ctx() {
    python3 -c "
import json,sys
cfg = json.load(open(sys.argv[1]))
rows = cfg['providers']['Strata']['models']
print(next((str(m.get('contextWindow')) for m in rows if m['id'] == sys.argv[2]), 'NOROW'))" \
        "$box/agent/models.json" "$1"
}

MODEL="unsloth/A:Q4"

echo "== the served window lands: the engine's answer, not the config's =="
seed ""
_run_up FAKE_MODEL="$MODEL" FAKE_CTX=262144
[ "$(row_ctx "$MODEL")" = "262144" ] \
    && ok "the row carries /metrics' 262144, not the config's declared 131072" \
    || bad "row-write: row ctx=$(row_ctx "$MODEL") out=$(cat "$box/out")"
grep -q "runs ctx 262144, the config says 131072" "$box/out" \
    && ok "…and the drift note says pi is sized to the live window" \
    || bad "drift note missing: $(cat "$box/out")"
grep -q "contextWindow None -> 262144" "$box/out" \
    && ok "…and the launch says what it wrote" \
    || bad "writer line missing: $(cat "$box/out")"
[ -s "$box/pi.log" ] \
    && ok "…and pi is exec'd on it" \
    || bad "pi never ran: $(cat "$box/out")"
[ "$(row_ctx "unsloth/OLD:Q3")" = "999999" ] \
    && ok "…while the sibling's hand-typed window survives" \
    || bad "sibling window: $(row_ctx "unsloth/OLD:Q3")"

echo "== an agreeing row is untouched =="
_run_up FAKE_MODEL="$MODEL" FAKE_CTX=262144
grep -q "already 262144 — untouched" "$box/out" \
    && ok "a second up says the window already agrees" \
    || bad "untouched line missing: $(cat "$box/out")"
[ "$(row_ctx "$MODEL")" = "262144" ] \
    && ok "…and the value is as it was" \
    || bad "value after rerun: $(row_ctx "$MODEL")"

echo "== an engine that has not answered leaves the row alone, loudly =="
seed 200000
_run_up FAKE_MODEL="$MODEL" FAKE_CTX=0
grep -q "the engine answered no context (/metrics); models.json row untouched" "$box/out" \
    && ok "the silent engine is named, and the row is declared untouched" \
    || bad "note missing: $(cat "$box/out")"
[ "$(row_ctx "$MODEL")" = "200000" ] \
    && ok "…and the row's window is as the author left it" \
    || bad "row ctx after silence: $(row_ctx "$MODEL")"

echo "== a cold restart re-reads: the stale number does not land =="
# FAKE_CTX says 262144 before the restart; the cold restart puts the engine
# back to mapping the pack (/metrics answers nothing). The row must keep the
# author's number — reusing step 2's stale read would write 262144 here.
seed 200000
_run_up FAKE_MODEL="$MODEL" FAKE_CTX=262144 FAKE_WARM=cold
grep -q "restart" "$box/ctl.log" \
    && ok "the cold engine was restarted" \
    || bad "no restart in ctl.log: $(cat "$box/ctl.log")"
grep -q "the engine answered no context (/metrics); models.json row untouched" "$box/out" \
    && ok "…the post-restart read is the one that counts: still no answer, row untouched" \
    || bad "post-restart note missing: $(cat "$box/out")"
[ "$(row_ctx "$MODEL")" = "200000" ] \
    && ok "…and the stale 262144 never landed" \
    || bad "stale window landed: $(row_ctx "$MODEL")"

echo
[ $fail -eq 0 ] && echo "ALL PASS" || echo "FAILED"
exit $fail
