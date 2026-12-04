#!/bin/sh
# tests/key-refusal.sh — gate for READING the live server without minting.
#
# What it protects: `strata-up` probed the live engine with `strata-ctl key
# <port>` — the MINTING reader, which strikes a key file when none exists. A
# probe that creates a secret breaks the store's one rule (only the launch
# mints, because only the launch hands the server the key), and it made the
# dangerous state unreachable: with the engine live but its key file absent
# (started by hand, or launched before the file existed), the struck key was
# never handed to the server, every authenticated probe 401'd, and a refusal
# read exactly like an empty port. The script's own context path says "silence
# is not a report of idle" — but a minted-key refusal never even reached that
# verdict, and the launch went on to offer switch verbs for an engine it could
# not see. So: read with `key --show`, answer `refused` as its own verdict, and
# show no verb that acts on the engine.
#
# Three behaviours are pinned together:
#
#   * engine live + key file absent -> the launch answers `refused`, exits
#     non-zero, and its output names no restart verb — and it sends no
#     authenticated probe with a key it does not hold (the engine logs every
#     request it refuses, so a guessed empty bearer would show up there);
#   * silence keeps its OWN answer: nothing on the port is not a refusal, so
#     `refused` names the refused probe rather than anything unreadable (and a
#     keyless launch on a quiet box still mints nothing);
#   * the read mints NOTHING — no key file appears in the store afterwards
#     (the positive half: `strata-ctl up` for a server it starts still mints,
#     and that is the launcher's own act, out of this fixture's reach);
#   * engine live + key file present -> the adoption path runs and ADOPTS the
#     live model — the refusal is specific to the missing key, not a blanket
#     "no probing" that would pass this fixture by never getting anywhere.
#
# Run it after touching the key read / the refusal check in strata-up, or
# do_key / api_key_for in strata-ctl:
#
#     npm test                      # every suite in this repo
#     sh tests/key-refusal.sh       # just this one; exits 0 and prints "ALL PASS"
#
# No real engine is started: a python stand-in answers /health unauthenticated,
# serves the authenticated routes only to a bearer matching its keyring file
# (re-read per request), and logs every request it refuses. Everything runs
# against a throwaway HOME, PI_CODING_AGENT_DIR and STRATA_HOME, and the real
# strata-ctl is the reader under test — its own launch guard (no $STRATA_HOME)
# is what stops any start.

set -u

repo=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
up="$repo/strata-up"

t=$(mktemp -d "${TMPDIR:-/tmp}/strata-key-refusal.XXXXXX") || exit 1
cleanup() {
    kill "${engine_pid:-}" 2>/dev/null
    rm -rf "$t"
}
trap cleanup EXIT INT TERM

export HOME="$t/home"
mkdir -p "$HOME" "$t/pi"
export PI_CODING_AGENT_DIR="$t/pi"

# The shell's own values are not evidence.
unset MODEL STRATA_MODEL CTX STRATA_API_KEY STRATA_UP_DRY STRATA_UP_WAIT

# A fake 0.2.16 install: two run configs, so the no-tty adoption path — the one
# that reads the live model — is the path under test.
export STRATA_HOME="$t/strata"
install="$STRATA_HOME/terminal"
mkdir -p "$install/serve"
: > "$install/serve/server.py"
printf '{\n  "exe": "/nonexistent/strata",\n  "model_name": "m-a",\n  "port": 0\n}\n' > "$install/strata-m-a.json"
printf '{\n  "exe": "/nonexistent/strata",\n  "model_name": "m-b",\n  "port": 0\n}\n' > "$install/strata-m-b.json"

KEYS="$HOME/Library/Application Support/Strata/api-keys"
keyring="$t/keyring"; : > "$keyring"

port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()') || exit 1

cat > "$t/engine.py" <<'PY'
import http.server, sys

class H(http.server.BaseHTTPRequestHandler):
    def _reply(self, code, payload):
        body = payload.encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        try:
            want = open(sys.argv[2]).read().strip()
        except OSError:
            want = ""
        auth = self.headers.get("Authorization") or ""
        if self.path == "/health":
            return self._reply(200, '{"status":"ok"}')
        if want and auth == "Bearer " + want:
            if self.path.startswith("/v1/models"):
                return self._reply(200, '{"data":[{"id":"m-a"}]}')
            if self.path == "/metrics":
                return self._reply(200, '{"engine":{"max_context":65536}}')
            if self.path == "/status":
                return self._reply(200, '{"busy":false,"queued":0}')
            return self._reply(200, '{}')
        # Every REFUSED request is recorded, so a test can tell "the client probed
        # and was refused" apart from "the client never probed" — a verdict earned
        # by silence about nothing is not a verdict.
        try:
            with open(sys.argv[3], "a") as seen:
                seen.write(f"{self.path} {auth}\n")
        except OSError:
            pass
        return self._reply(401, '{"error":{"message":"Invalid API key"}}')

    def log_message(self, *a):
        pass

http.server.HTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
PY

python3 "$t/engine.py" "$port" "$keyring" "$t/seen" >/dev/null 2>&1 &
engine_pid=$!
i=0
until curl -sf -m 1 "http://127.0.0.1:$port/health" >/dev/null 2>&1; do
    i=$((i + 1)); [ $i -gt 50 ] && { echo "the fake engine never came up on :$port" >&2; exit 1; }
    sleep 0.1
done

fails=0
ok()  { printf '  ok   %s\n' "$1"; }
bad() { printf '  FAIL %s\n' "$1"; printf '%s\n' "$2" | sed 's/^/         | /'; fails=$((fails + 1)); }

echo "== refused: engine live, key file absent =="
out=$(PORT="$port" sh "$up" </dev/null >"$t/a.out" 2>&1); rc=$?
out=$(cat "$t/a.out")
if [ $rc -eq 0 ]; then
    bad "strata-up exited 0 with no key to read the live engine by" "$out"
else
    ok "the launch stops (exit $rc) instead of proceeding blind"
fi
case "$out" in *refused*) ok "the answer names the verdict: refused";; *) bad "no 'refused' in the answer" "$out";; esac
case "$out" in *restart*) bad "the refusal shows a restart verb" "$out";; *) ok "no restart verb in the answer";; esac
if [ -e "$KEYS/$port" ]; then
    bad "the read MINTED a key file ($KEYS/$port exists)" "$out"
else
    ok "the read minted nothing (no key file in the store)"
fi
if [ -e "$t/pi/models.json" ]; then
    bad "the refused launch still wrote models.json" "$(cat "$t/pi/models.json")"
else
    ok "nothing was written to models.json on the refused path"
fi
# What the refusal must NOT do is guess: with no key in hand the launch stops at
# the unauthenticated liveness read, so the engine sees no authenticated attempt
# at all. A probe with an empty bearer would land here too and read the same.
if [ -s "$t/seen" ]; then
    bad "the launch probed with a key it does not hold" "$(cat "$t/seen")"
else
    ok "no authenticated probe was attempted without a key"
fi

echo "== the read is fixed, not the verdict: with the key present, adoption runs =="
printf 'sk-test-key\n' > "$keyring"
mkdir -p "$KEYS"
printf 'sk-test-key\n' > "$KEYS/$port"
chmod 600 "$KEYS/$port"
# DRY: the adoption read is the subject, and the dry run stops right after the
# choice — past it the script would write models.json and exec pi.
out=$(PORT="$port" STRATA_UP_DRY=1 sh "$up" </dev/null >"$t/b.out" 2>&1); rc=$?
out=$(cat "$t/b.out")
if [ $rc -ne 0 ]; then
    bad "the readable-engine run failed (exit $rc)" "$out"
fi
case "$out" in
    *"serves m-a"*STRATA_MODEL=m-a*) ok "the live model is read and adopted (STRATA_MODEL=m-a)" ;;
    *) bad "the adoption path did not run with a readable engine" "$out" ;;
esac
case "$out" in *refused*) bad "the readable engine still reads as refused" "$out";; *) ok "refused is specific to the missing key";; esac

echo "== silence is its own answer: nothing on the port is NOT a refusal =="
# The other half of "distinctly": a keyless client facing an empty port must not
# reach the refusal verdict, or `refused` is just a second word for "nothing I can
# read" and the row's whole claim is unmade. Dead port, still no key file.
silent_port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()') || exit 1
out=$(PORT="$silent_port" sh "$up" </dev/null >"$t/c.out" 2>&1); rc=$?
out=$(cat "$t/c.out")
if [ $rc -eq 0 ]; then
    bad "the launch exited 0 with no engine and no key" "$out"
fi
case "$out" in
    *refused*) bad "an empty port read as refused — the verdict is not distinct from silence" "$out" ;;
    *"answers nothing"*) ok 'an empty port answers with its own verdict, not refused' ;;
    *) bad "the empty port took neither verdict" "$out" ;;
esac
if [ -e "$KEYS/$silent_port" ]; then
    bad "a keyless launch minted on a quiet box ($KEYS/$silent_port exists)" "$out"
else
    ok "a keyless launch on a quiet box minted nothing either"
fi

echo
if [ $fails -ne 0 ]; then
    echo "FAILED ($fails)"
    exit 1
fi
echo "ALL PASS"
