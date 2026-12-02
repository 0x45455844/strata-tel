#!/bin/sh
# tests/model-selector.sh — gate for WHICH weights a run config loads.
#
# What it protects: the install dir now holds more than one model, and the ctl
# picked its run config by tag alone. A caller that knows the model ID — pi's
# `models.json`, and pibar, whose one contract is `env MODEL=<id> <family>-ctl up
# <PORT>` — had no way to say which weights to load, and with two configs present
# and no tag set the ctl refused every `up`. That is the shape of a stranded box:
# the caller stops the live engine, then cannot start any engine, because the
# selector it spoke was never read. So `MODEL=<id>` now resolves through each run
# config's own `model_name` — the key the server answers on `/v1/models`, so the id
# in the config and the id on the port are the same string.
#
# Three behaviours are pinned together, because any one of them alone is wrong:
#
#   * an ID selects its config, whatever the tags look like;
#   * a tag still selects its config, and a tag and an ID that name DIFFERENT
#     weights is a refusal — a server that answers neither is worse than no server;
#   * several configs and NEITHER set stays a refusal. Which model to load is the
#     caller's decision, and guessing it is how one model silently replaces another.
#
# Run it after touching resolve_config / config_for_model / config_table /
# config_model_name / list_configs:
#
#     npm test                          # every suite in this repo
#     sh tests/model-selector.sh        # just this one; exits 0 and prints "ALL PASS"
#
# No real engine is ever started. Resolution is read through `status`, which prints
# its `config` line only when resolve_config answers; every refusal is asserted
# through `up`, which resolves the config as its FIRST act and returns before it
# launches, waits, or touches a port. Everything runs against a throwaway HOME and
# STRATA_HOME.

set -u

repo=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
ctl="$repo/strata-ctl"

t=$(mktemp -d "${TMPDIR:-/tmp}/strata-model-selector.XXXXXX") || exit 1
cleanup() { rm -rf "$t"; }
trap cleanup EXIT INT TERM

export HOME="$t/home"
mkdir -p "$t/home"

# The two selectors are the subject, so the shell's own values are not evidence.
# On a box with one model installed STRATA_MODEL is routinely exported, and a suite
# that inherited it would be testing the tag path while claiming to test the ID path.
unset MODEL STRATA_MODEL

# The fake install: 0.2.16 moved the configs beside serve/server.py, and
# INSTALL_DIR is resolved from that file, so a tree without it says so at once.
export STRATA_HOME="$t/strata"
install="$STRATA_HOME/terminal"
mkdir -p "$install/serve"
: > "$install/serve/server.py"

port=8299

# config <file> <model-id> — a run config with the only key this gate reads.
config() {
    printf '{\n  "exe": "/nonexistent/strata",\n  "model_name": "%s",\n  "port": %s\n}\n' \
        "$2" "$port" > "$install/$1"
}

fails=0
ok()  { printf '  ok   %s\n' "$1"; }
bad() { printf '  FAIL %s\n' "$1"; printf '%s\n' "$2" | sed 's/^/         | /'; fails=$((fails + 1)); }

# resolved <env assignments...> -> the config `status` resolved (its file name), or
# empty. `status` prints the full path; the tag is what this gate is about.
resolved() {
    "$@" "$ctl" status "$port" 2>/dev/null | awk '
        /^config / { n = split($2, p, "/"); print p[n]; found = 1 }
        END { exit found ? 0 : 1 }'
}

# refuses <needle> <env assignments...> — `up` fails, naming the needle.
refuses() {
    needle="$1"; shift
    out=$("$@" "$ctl" up "$port" 2>&1); rc=$?
    [ "$rc" != 0 ] || { bad "up exited 0 where it must refuse: $*" "$out"; return; }
    case "$out" in
        *"$needle"*) ok "$needle" ;;
        *) bad "up refused without naming '$needle': $*" "$out" ;;
    esac
}

config strata-aaa-pack.json model-aaa
config strata-bbb-pack.json model-bbb

# 1. an ID selects its config, in both directions, and the tag is irrelevant to it.
[ "$(resolved env MODEL=model-bbb)" = "strata-bbb-pack.json" ] \
    && ok "MODEL=model-bbb selects strata-bbb-pack.json" \
    || bad "MODEL=model-bbb did not select its config" "$(resolved env MODEL=model-bbb)"
[ "$(resolved env MODEL=model-aaa)" = "strata-aaa-pack.json" ] \
    && ok "MODEL=model-aaa selects strata-aaa-pack.json" \
    || bad "MODEL=model-aaa did not select its config" "$(resolved env MODEL=model-aaa)"

# 2. an ID nobody serves is a refusal that LISTS what is here, not a silent pick.
refuses "serves MODEL=model-ccc" env MODEL=model-ccc
refuses "model-aaa" env MODEL=model-ccc

# 3. a tag still works alone, and an agreeing pair resolves to the one config.
[ "$(resolved env STRATA_MODEL=aaa-pack)" = "strata-aaa-pack.json" ] \
    && ok "STRATA_MODEL=aaa-pack still selects its config" \
    || bad "the tag selector broke" "$(resolved env STRATA_MODEL=aaa-pack)"
[ "$(resolved env STRATA_MODEL=bbb-pack MODEL=model-bbb)" = "strata-bbb-pack.json" ] \
    && ok "an agreeing tag and ID resolve to one config" \
    || bad "an agreeing tag and ID refused" "$(resolved env STRATA_MODEL=bbb-pack MODEL=model-bbb)"

# 4. a tag and an ID naming DIFFERENT weights is a refusal: the server would answer
#    one and the record would pin the other.
refuses "name different weights" env STRATA_MODEL=aaa-pack MODEL=model-bbb

# 5. several configs and NEITHER set stays a refusal — the pre-existing rule, kept.
refuses "several run configs" env

# 6. one config and neither set still resolves: one installed model needs nothing.
mv "$install/strata-bbb-pack.json" "$t/bbb-held.json"
[ "$(resolved env)" = "strata-aaa-pack.json" ] \
    && ok "a single config still resolves with neither selector set" \
    || bad "the single-config fallback broke" "$(resolved env)"

# 7. a config that names no model is not a catch-all: an ID must not land on it.
config strata-ccc-pack.json ""
refuses "serves MODEL=model-ccc" env MODEL=model-ccc

# 8. the exclusion list is unchanged: a shared-settings file and a .bak are not
#    configs, so they cannot win an ID lookup or a fallback count.
printf '{"model_name": "model-ddd"}\n' > "$install/strata-ddd-pack.shared-settings.json"
printf '{"model_name": "model-ddd"}\n' > "$install/strata-eee-pack.json.bak"
refuses "serves MODEL=model-ddd" env MODEL=model-ddd

[ "$fails" = 0 ] || { echo "FAILED: $fails"; exit 1; }
echo "ALL PASS"
