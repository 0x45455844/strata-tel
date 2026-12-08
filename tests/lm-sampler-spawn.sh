#!/bin/sh
# tests/lm-sampler-spawn.sh — the LM1 T3 gate: strata-up spawns the recorder.
#
# The ruling: the sampler is local to the *-up runs. strata-up is the strata
# side's spawn — once the engine is verified (steps 1, 2 and 2b done, every
# restart path run), the sampler is spawned detached BEFORE the models.json
# writer: the engine outlives this script even when that write fails, and a
# running engine is worth recording whether or not pi got its row. The sampler
# guards itself (a lock beside the observation file, one per engine+port —
# T2a, on pi-home main), so the spawn is unconditional and a second one exits
# at its door. The gates here: the spawn happens with the right argv, a DRY
# run never spawns, the launch's exit is untouched by the passenger (a dying
# sampler cannot fail the up — and strata-up ALWAYS execs pi, so the pin is
# that pi still runs), a MISSING sampler is a note on stderr and never a
# launch failure, and a mutated launcher whose spawn door never opens is red
# for the right reason.
#
# Nothing here touches a real engine, key store, or models.json: strata-ctl
# and curl are fakes in a fixture bin (the fake curl answers NOTHING — every
# ask is connection-refused, so the live probes read silence and no restart
# path can fire; the fake `warm` exits non-zero, because warm's zero branch
# RESTARTS the engine), HOME / STRATA_HOME / PI_CODING_AGENT_DIR point into
# the fixture, and the sampler is a fake that records its argv. The fake curl
# makes the box's resident engines structurally unreachable from this suite.
#
# The detached-spawn races this harness already knows about (T2b's first
# draft): every case gets its OWN sampler log path — a late write can never
# land in another case's file — and presence is an OBSERVED wait, never a
# sleep.

set -u

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
repo=$(dirname -- "$here")
scratch=$(mktemp -d "${TMPDIR:-/tmp}/lm-sampler-spawn.XXXXXX")
trap 'rm -rf "$scratch"' EXIT INT TERM

fails=0
ok() { echo "  ok   — $1"; }
bad() { echo "  FAIL — $1"; fails=$((fails + 1)); }

box=$scratch/box
export STRATA_HOME="$box/strata"
install="$STRATA_HOME/terminal"
mkdir -p "$install" "$box/home" "$box/agent" "$box/bin"
cp "$repo/strata-up" "$box/bin/strata-up"

# One run config: single-config resolution needs no question (step 0a) and
# picks this one (step 0b).
printf '{"model_name": "a/Fixture:V1"}\n' >"$install/strata-fixture.json"

cat >"$box/bin/strata-ctl" <<'EOF'
#!/bin/sh
# fake strata-ctl: records every call. `warm` exits NON-ZERO with no output —
# warm's zero branch restarts the engine, and the quiet path this suite walks
# is the non-zero one (no wake seen, nothing restarted).
printf '%s\n' "$*" >>"$CTL_LOG"
case "$1" in
    install-dir) printf '%s\n' "$STRATA_HOME/terminal"; exit 0 ;;
    key)
        if [ "${2:-}" = "--show" ]; then printf 'faked-key-for-tests\n'; exit 0; fi
        exit 0 ;;
    up|restart) exit 0 ;;
    warm) exit 1 ;;
    *) exit 0 ;;
esac
EOF

cat >"$box/bin/curl" <<'EOF'
#!/bin/sh
# fake curl: nobody home — every ask is connection-refused (curl's own code
# for it), so the live probes read silence: no model, no ctx, no state, and
# every restart path in step 2 stays unwalked by construction.
exit 7
EOF

cat >"$box/bin/fake-lm-sampler" <<'EOF'
#!/bin/sh
# the recorder stand-in: records the argv it was spawned with, one run per line
printf '%s\n' "$*" >>"$SAMPLER_LOG"
exit 0
EOF

cat >"$box/bin/pi" <<'EOF'
#!/bin/sh
# fake pi: records the argv it was exec'd with (strata-up ALWAYS ends here)
printf '%s\n' "$*" >>"$PI_LOG"
exit 0
EOF

chmod +x "$box/bin/strata-ctl" "$box/bin/curl" "$box/bin/fake-lm-sampler" "$box/bin/pi"

PORT=8298
LM_SAMPLER="$box/bin/fake-lm-sampler"
SUS="$box/bin/strata-up"
STRATA_UP_DRY=""

run() {
    rm -f "$box/ctl.log" "$box/pi.log" "$SAMPLER_LOG"
    env -i PATH="$box/bin:/usr/bin:/bin:/usr/sbin:/sbin" HOME="$box/home" \
        STRATA_HOME="$STRATA_HOME" PI_CODING_AGENT_DIR="$box/agent" \
        CTL_LOG="$box/ctl.log" PI_LOG="$box/pi.log" SAMPLER_LOG="$SAMPLER_LOG" \
        PORT="$PORT" LM_SAMPLER="$LM_SAMPLER" \
        ${STRATA_UP_DRY:+STRATA_UP_DRY="$STRATA_UP_DRY"} \
        sh "$SUS" </dev/null 2>&1
}
verbs() { [ -f "$box/ctl.log" ] && cat "$box/ctl.log"; }
sampler_log() { [ -f "$SAMPLER_LOG" ] && cat "$SAMPLER_LOG" || true; }

wait_for_sampler() {
    i=0
    while [ ! -s "$SAMPLER_LOG" ] && [ "$i" -lt 40 ]; do sleep 0.05; i=$((i + 1)); done
}

echo "== A: a cold up spawns the recorder with the right argv =="
LM_SAMPLER="$box/bin/fake-lm-sampler"; SUS="$box/bin/strata-up"; STRATA_UP_DRY=""; SAMPLER_LOG="$box/sampler-a.log"
out=$(run); rc=$?
[ "$rc" -eq 0 ] && ok "exit 0" || bad "exit $rc: $out"
verbs | grep -q '^up '"$PORT" && ok "the engine came up (the spawn rides a verified up)" \
                              || bad "no up verb: $(verbs | tr '\n' ';')"
wait_for_sampler
[ "$(sampler_log)" = "--engine strata --port $PORT" ] \
    && ok "spawned with engine+port (the argv the sampler's own contract pins)" \
    || bad "sampler argv: '$(sampler_log)'"
[ -f "$box/pi.log" ] && grep -q -- '--model a/Fixture:V1' "$box/pi.log" \
    && ok "the launch finished its whole arc — pi was exec'd on the resolved model" \
    || bad "pi never ran: $(cat "$box/pi.log" 2>/dev/null)"
python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); p=d["providers"]["Strata"]; sys.exit(0 if p["models"][0]["id"]=="a/Fixture:V1" else 1)' \
    "$box/agent/models.json" 2>/dev/null \
    && ok "models.json carries the run config's model (step 3 ran after the spawn)" \
    || bad "models.json missing or wrong"

echo "== B: a DRY run never spawns — it stops before the engine is touched =="
LM_SAMPLER="$box/bin/fake-lm-sampler"; SUS="$box/bin/strata-up"; STRATA_UP_DRY=1; SAMPLER_LOG="$box/sampler-b.log"
out=$(run); rc=$?
[ "$rc" -eq 0 ] && ok "exit 0" || bad "exit $rc: $out"
case "$out" in *STRATA_UP_DRY*) ok "the dry choice printed";; *) bad "no dry line: $out";; esac
# The dry path still asks the two READ-ONLY ctl questions on the way (the
# install dir and the key) — what it must never do is touch the ENGINE.
verbs | grep -qE '^(up|restart) ' && bad "dry run touched the engine: $(verbs | tr '\n' ';')" \
                                  || ok "no server verb — the engine was not touched"
[ ! -f "$SAMPLER_LOG" ] && ok "nothing spawned (the dry path is far upstream of the spawn)" \
                        || bad "a dry run spawned the recorder: '$(sampler_log)'"

echo "== C: a missing sampler is a note, never a launch failure =="
LM_SAMPLER="$box/no-such-sampler"; SUS="$box/bin/strata-up"; STRATA_UP_DRY=""; SAMPLER_LOG="$box/sampler-c.log"
out=$(run); rc=$?
[ "$rc" -eq 0 ] && ok "the launch completed (the note did not fail it)" || bad "exit $rc: $out"
case "$out" in *"recorder not spawned"*) ok "the note names what is missing and that the engine is unaffected";; *) bad "no note: $out";; esac
[ -f "$box/pi.log" ] && ok "pi still ran — the passenger's absence is no reason to strand the session" \
                     || bad "pi never ran"

echo "== D: a sampler that dies at birth cannot fail the launch =="
cat >"$box/bin/dying-sampler" <<'EOF'
#!/bin/sh
exit 7
EOF
chmod +x "$box/bin/dying-sampler"
LM_SAMPLER="$box/bin/dying-sampler"; SUS="$box/bin/strata-up"; STRATA_UP_DRY=""; SAMPLER_LOG="$box/sampler-d.log"
out=$(run); rc=$?
[ "$rc" -eq 0 ] && ok "exit 0 — the passenger died, the engine and the session are fine" || bad "exit $rc: $out"
[ -f "$box/pi.log" ] && ok "pi still ran" || bad "pi never ran"

echo "== E: mutation — a launcher whose spawn never fires is red =="
sed 's/\[ -x "\$LM_SAMPLER" \]/[ -x "$LM_SAMPLER-mutated" ]/' "$repo/strata-up" >"$box/bin/strata-up-mutated"
chmod +x "$box/bin/strata-up-mutated"
cmp -s "$repo/strata-up" "$box/bin/strata-up-mutated" \
    && bad "the mutation changed nothing — a green here would be an alibi" \
    || ok "the mutation applied (the spawn's door never opens)"
LM_SAMPLER="$box/bin/fake-lm-sampler"; SUS="$box/bin/strata-up-mutated"; STRATA_UP_DRY=""; SAMPLER_LOG="$box/sampler-e.log"
out=$(run); rc=$?
[ "$rc" -eq 0 ] && ok "the mutated launcher still launches (the defect is silent by design)" || bad "exit $rc: $out"
[ ! -f "$SAMPLER_LOG" ] \
    && ok "nothing was spawned — case A's pin fails on exactly this, for the right reason" \
    || bad "the mutated launcher spawned anyway: '$(sampler_log)'"

echo
if [ "$fails" -eq 0 ]; then
    echo "lm-sampler-spawn: ALL PASS"
else
    echo "lm-sampler-spawn: $fails FAILURE(S)" >&2
    exit 1
fi
