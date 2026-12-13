#!/bin/sh
# tests/ctx-apply.sh — gate for the CTX= ladder: the order beats the declared
# window AND user_args, and the rewrite survives the server's capture.
#
# What it protects: `CTX=<n>` is a standing order, and two things used to undo
# it. The server merges user_args over args at every start (for the same flag
# the person's value wins), so a context flag left in user_args served the old
# window over the order — measured: the ling32 config's user_args --ctx 262144
# served 256k over a CTX=128k rewrite. And strata-up read the config's declared
# window off --max-context alone, so a config naming --ctx (Ling-3.2-Air's
# engine exits 2 on --max-context) read as "" and the drift check that sizes pi
# never fired. So apply_run_config strips the context family from user_args
# when CTX= is given, stamps args_written with its rewrite (user_args.py asks
# exactly this of every writer that changes args: unstamped, the server's
# capture() folds the rewrite back as a hand edit), and strata-up's reader
# (read_cfg_ctx) follows the config's own spelling.
#
# Run it after touching apply_run_config's CTX block or read_cfg_ctx:
#
#     npm test                          # every suite in this repo
#     sh tests/ctx-apply.sh             # just this one; exits 0 and prints "ALL PASS"
#
# No engine, no port, no box state: apply_run_config's and read_cfg_ctx's
# python is extracted from the scripts (a copy would be a second answer) and
# run against fixture configs in a throwaway directory.

set -u

repo=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
ctl="$repo/strata-ctl"
up="$repo/strata-up"

t=$(mktemp -d "${TMPDIR:-/tmp}/strata-ctx-apply.XXXXXX") || exit 1
cleanup() { rm -rf "$t"; }
trap cleanup EXIT INT TERM

fail=0
ok()     { echo "  ok   $1"; }
bad()    { echo "  FAIL $1"; fail=1; }
# expect <label> <actual> <want>
expect() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 — got [$2] want [$3]"; fi; }
# says <label> <needle>   (against $out from the last apply call)
says()   { case "$out" in *"$2"*) ok "$1";; *) bad "$1 — output was: $out";; esac; }

# ----------------------------------------------------------- the extraction ---
# The heredoc of a named function, found by its start line so a same-marker
# heredoc in another function cannot leak in.
extract_heredoc() {  # extract_heredoc <script> <fn-startswith> <marker> <out>
	python3 - "$1" "$2" "$3" "$4" <<'XEOF'
import sys
script, fn, marker, out = sys.argv[1:5]
lines = open(script).read().splitlines(keepends=True)
try:
    start = next(i for i, l in enumerate(lines) if l.startswith(fn))
except StopIteration:
    sys.exit(f"no function starting {fn!r} in {script}")
try:
    hs = next(i for i in range(start, len(lines)) if f"<<'{marker}'" in lines[i])
except StopIteration:
    sys.exit(f"no <<'{marker}' heredoc inside {fn}")
try:
    he = next(i for i in range(hs + 1, len(lines)) if lines[i].rstrip("\n") == marker)
except StopIteration:
    sys.exit(f"unterminated {marker} heredoc")
open(out, "w").writelines(lines[hs + 1:he])
XEOF
}
extract_heredoc "$ctl" 'apply_run_config()' PYEOF "$t/apply.py" \
	|| { echo "  FAIL no apply_run_config heredoc found in strata-ctl"; exit 1; }
extract_heredoc "$up" 'read_cfg_ctx()' PYCTX "$t/readctx.py" \
	|| { echo "  FAIL no read_cfg_ctx heredoc found in strata-up"; exit 1; }
[ -s "$t/apply.py" ] && [ -s "$t/readctx.py" ] || { echo "  FAIL empty extraction"; exit 1; }

# jget <file> <python expression rooted at the document>
jget() { python3 -c "
import json,sys
print(json.dumps(eval('json.load(open(sys.argv[1]))'+sys.argv[2]), sort_keys=True))" "$1" "$2"; }
# The expression above is a SUFFIX of the loaded document — an ['args'] inside
# it is a list literal, not the document — so the two document-shaped
# assertions get their own readers.
# jflag <file> <flag> — the value the flag holds in args (None when absent)
jflag() { python3 -c '
import json,sys
args = json.load(open(sys.argv[1]))["args"]
flag = sys.argv[2]
print(json.dumps(args[args.index(flag) + 1] if flag in args else None))' "$1" "$2"; }
# jstamped <file> — is args_written equal to args (the rewrite was stamped)
jstamped() { python3 -c '
import json,sys
c = json.load(open(sys.argv[1]))
print(json.dumps(c["args"] == c.get("args_written")))' "$1"; }

# --- apply_run_config: CTX= strips user_args and stamps the rewrite ----------
mkcfg() {  # mkcfg <file> <model_name> <args-json> <user_args-json|->
	python3 - "$1" "$2" "$3" "$4" <<'XEOF'
import json, sys
path, model_name, args_json, user_json = sys.argv[1:5]
args = json.loads(args_json)
cfg = {"exe": "component:strata-test", "model_name": model_name,
       "args": args, "args_written": list(args)}
if user_json != "-":
    cfg["user_args"] = json.loads(user_json)
json.dump(cfg, open(path, "w"), indent=2)
XEOF
}

run_apply() {  # run_apply <cfg> <ctx|empty>
	out=$(CFG="$1" CTX="$2" python3 "$t/apply.py" 2>&1)
}

# 1. ling-shaped: the config names --ctx and user_args holds the same. CTX=128k
#    rewrites args, strips the user_args copy, stamps written.
c1="$t/ling.json"
mkcfg "$c1" ling '["--model","M","--ctx","262144","--chunk","4096"]' '["--ctx","262144"]'
run_apply "$c1" 131072; rc=$?
expect "a ling config under CTX=128k applies" "$rc" "0"
expect "args carries the order on the config's own flag" \
	"$(jflag "$c1" '--ctx')" '"131072"'
expect "…exactly one --ctx in args" "$(jget "$c1" "['args'].count('--ctx')")" "1"
expect "…the leftover user_args ctx is gone (the merge would have served it)" \
	"$(jget "$c1" ".get('user_args', [])")" "[]"
expect "…args_written is stamped (capture reads no hand edit)" \
	"$(jstamped "$c1")" "true"
says "…and the apply says what it stripped" "user_args"

# The critical regression: args already at the order makes setarg a no-op — the
# strip must still fire, or the changes gate skips the write and the leftover
# survives to the next start.
c2="$t/ling2.json"
mkcfg "$c2" ling2 '["--model","M","--ctx","131072"]' '["--ctx","262144"]'
run_apply "$c2" 131072; rc=$?
expect "args already at the order: apply exits 0" "$rc" "0"
expect "…args untouched" "$(jflag "$c2" '--ctx')" '"131072"'
expect "…but the leftover user_args ctx is stripped anyway" \
	"$(jget "$c2" ".get('user_args', [])")" "[]"

# A non-context user option survives the strip: the order owns the window only.
c3="$t/ling3.json"
mkcfg "$c3" ling3 '["--model","M","--ctx","262144"]' '["--ctx","262144","--vram-reserve-mib","0"]'
run_apply "$c3" 131072; rc=$?
expect "a sibling user option survives" "$(jget "$c3" "['user_args']")" '["--vram-reserve-mib", "0"]'

# 2. the qwen spelling, same ladder.
c4="$t/qwen.json"
mkcfg "$c4" qwen '["--model","M","--max-context","65536"]' '["--max-context","131072"]'
run_apply "$c4" 262144; rc=$?
expect "a qwen config under CTX=256k applies" "$rc" "0"
expect "args: --max-context 262144" \
	"$(jflag "$c4" '--max-context')" '"262144"'
expect "…and the user_args copy stripped" "$(jget "$c4" ".get('user_args', [])")" "[]"

# 3. no CTX: the declared window is the person's, untouched.
c5="$t/nobt.json"
mkcfg "$c5" nobt '["--model","M","--ctx","262144"]' '["--ctx","262144"]'
before=$(shasum "$c5" | cut -d' ' -f1)
run_apply "$c5" ""; rc=$?
expect "no CTX: apply exits 0" "$rc" "0"
expect "…and the config is byte-identical" "$(shasum "$c5" | cut -d' ' -f1)" "$before"

# 4. refusals and idempotence.
c6="$t/two.json"
mkcfg "$c6" two '["--model","M","--ctx","131072","--max-context","262144"]' '["--ctx","131072"]'
run_apply "$c6" 131072; rc=$?
expect "two context spellings: apply refuses" "$([ "$rc" -ne 0 ] && echo yes || echo no)" "yes"
says "…naming both flags" "context flags"

before=$(shasum "$c1" | cut -d' ' -f1)
run_apply "$c1" 131072; rc=$?
expect "a second CTX=128k apply exits 0" "$rc" "0"
expect "…and changes nothing (no churn on every up)" "$(shasum "$c1" | cut -d' ' -f1)" "$before"

# --- strata-up's reader follows the config's own spelling --------------------
mkdir -p "$t/install"
mkinst() {  # mkinst <tag> <args-json>
	python3 -c '
import json, sys
json.dump({"model_name": sys.argv[2], "args": json.loads(sys.argv[3])}, open(sys.argv[1], "w"))' \
	"$t/install/strata-$1.json" "m-$1" "$2"
}
readctx() { STRATA_INSTALL_DIR="$t/install" STRATA_MODEL="$1" python3 "$t/readctx.py"; }
mkinst ling '["--model","M","--ctx","262144","--chunk","4096"]'
mkinst qwen '["--model","M","--max-context","65536"]'
mkinst eqform '["--model","M","--ctx=131072"]'
mkinst lastwin '["--model","M","--ctx","65536","--ctx","131072"]'
mkinst nobt '["--model","M"]'
mkinst both '["--max-context","65536","--ctx","131072"]'
expect "ling's --ctx is read (the one-spelling read answered an empty string)" "$(readctx ling)" "262144"
expect "qwen's --max-context is read" "$(readctx qwen)" "65536"
expect "--ctx=V form is read" "$(readctx eqform)" "131072"
expect "the last occurrence wins inside the family" "$(readctx lastwin)" "131072"
expect "no context flag reads empty (the engine-default rung)" "$(readctx nobt)" ""
expect "a both-spelling config reads the first family (--max-context)" "$(readctx both)" "65536"

echo
[ $fail -eq 0 ] && echo "ALL PASS" || echo "FAILED"
exit $fail
