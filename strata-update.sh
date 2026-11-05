#!/bin/sh
# strata-update.sh — move ~/.tools/strata onto the merged tree (Strata 0.2.10 / engine 0.1.56, upstream/main
# ffa80d73 + our 5 patches), rebuild the Metal engine and the image encoder, and serve again.
#
# RUN THIS AFTER QUITTING PI. The engine that answers this session is the one being replaced: it has to be gone
# before the checkout, because the running server lazy-imports serve/*.py and strata_control/* from the tree.
#
#   ~/Tmp/strata-update.sh              do it
#   ~/Tmp/strata-update.sh --dry-run    print the plan, change nothing
#   ~/Tmp/strata-update.sh --force      stop a running server/engine first, instead of refusing
#   ~/Tmp/strata-update.sh --rollback   back to the old `fixed` branch and its saved binaries, and serve
#
# Everything it writes goes to ~/Tmp (logs, binary backups). The model files under ~/Weights are never touched.
# The restart reuses ~/Tmp/strata-server.launch.sh (mode 0700, holds the API key) — captured from the live
# process, so this script contains no secret.

set -eu

REPO="$HOME/.tools/strata"
TMP="$HOME/Tmp"
LAUNCH="$TMP/strata-server.launch.sh"
BRANCH_NEW=next
BRANCH_OLD=fixed
PORT=8080
TS=$(date +%Y%m%d-%H%M%S)
BUILD_LOG="$TMP/strata-build-$TS.log"
SERVER_LOG="$TMP/strata-server-$TS.log"
RUN_MODE=update

for a in "$@"; do
    case "$a" in
        --dry-run) DRY=1 ;;
        --force)   FORCE=1 ;;
        --rollback) RUN_MODE=rollback ;;
        -h|--help) sed -n '2,17p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "unknown option: $a (try --help)"; exit 2 ;;
    esac
done
DRY=${DRY:-0}

log() { printf '\n\033[1m== %s\033[0m\n' "$*"; }
run() {
    printf '  + %s\n' "$*"
    [ "$DRY" = 1 ] && return 0
    "$@"
}

cd "$REPO" || { echo "no $REPO here"; exit 1; }
export PATH="$REPO/.venv/bin:$PATH"
NPROC=$(sysctl -n hw.ncpu 2>/dev/null || echo 8)

# ---- 0. the engine must not be resident (--dry-run skips this: it changes nothing) --
live() { pgrep -f 'serve/server\.py|build-metal/strata|build-vision/bin/strata-vision' 2>/dev/null || true; }

if [ "$RUN_MODE" != rollback ] && [ "$DRY" != 1 ] && [ -n "$(live)" ]; then
    echo "A Strata server or engine is still running (pids: $(live | tr '\n' ' '))."
    echo "That is the engine this session talks to. Quit pi first, or re-run with --force to stop it here."
    echo "Stopping by hand:  pkill -f 'serve/server.py'   (the engine and the encoder go with it)"
    [ "${FORCE:-0}" = 1 ] || exit 1
    log "Stopping the running server (--force)"
    pkill -f 'serve/server.py' || true
    sleep 8
    pkill -f 'build-metal/strata' 2>/dev/null || true
    while [ -n "$(live)" ]; do sleep 3; done
    echo "stopped."
fi

# ---- rollback ---------------------------------------------------------------
if [ "$RUN_MODE" = rollback ]; then
    log "Rolling back to $BRANCH_OLD"
    [ -n "$(live)" ] && { echo "stop the running server first: pkill -f 'serve/server.py'"; exit 1; }
    run git checkout "$BRANCH_OLD"
    for b in build-metal/strata build-vision/bin/strata-vision; do
        if [ -f "$b.pre-0.2.10" ]; then
            run cp -p "$b.pre-0.2.10" "$b"
            echo "  restored $b from its saved copy"
        else
            echo "  no saved copy of $b: rebuild it on $BRANCH_OLD with ~/Tmp/strata-build.py"
        fi
    done
    [ "$DRY" = 1 ] && exit 0
    log "Serving again on :$PORT"
    nohup "$LAUNCH" > "$SERVER_LOG" 2>&1 &
    echo "  log: $SERVER_LOG   (this terminal is free)"
    exit 0
fi

# ---- 1. preflight -----------------------------------------------------------
log "Preflight"
[ -z "$(git status --porcelain --untracked-files=no)" ] || { echo "tracked files are modified here; commit or stash them first:"; git status --porcelain --untracked-files=no; exit 1; }
git rev-parse --verify -q "$BRANCH_NEW" >/dev/null || { echo "branch $BRANCH_NEW is missing — the merge was never done"; exit 1; }
git merge-base --is-ancestor "$BRANCH_OLD" "$BRANCH_NEW" || { echo "$BRANCH_NEW does not contain $BRANCH_OLD (our patches would be lost)"; exit 1; }
[ -x "$LAUNCH" ] || { echo "missing $LAUNCH (the captured server command). Nothing will restart without it."; exit 1; }
[ -d build-metal ] && [ -d build-vision ] || { echo "a build folder is missing; this script only does incremental builds"; exit 1; }
echo "  tree clean, $BRANCH_NEW contains $BRANCH_OLD, launch command present"
echo "  from: $(git rev-parse --short HEAD) ($(git describe --tags --always 2>/dev/null))"
echo "  to:   $(git rev-parse --short "$BRANCH_NEW") ($(git log -1 --format=%s "$BRANCH_NEW" | cut -c1-60)...)"

# ---- 2. safety net ----------------------------------------------------------
log "Safety net"
BK="pre-0.2.10-$TS"
run git tag "$BK" HEAD
echo "  old commit tagged $BK (branch $BRANCH_OLD is untouched)"
for b in build-metal/strata build-vision/bin/strata-vision; do
    [ -f "$b" ] && [ ! -f "$b.pre-0.2.10" ] && run cp -p "$b" "$b.pre-0.2.10" && echo "  saved $b -> $b.pre-0.2.10"
done

# ---- 3. the merged tree -----------------------------------------------------
# `next` lives in a linked worktree while the merge is verified; git refuses to check out a branch another worktree
# holds, so that worktree goes away first.
log "Release the merge worktree"
WT="$HOME/.tools/strata-next"
if [ -d "$WT" ]; then
    if [ -n "$(git -C "$WT" status --porcelain --untracked-files=no)" ]; then
        echo "$WT has uncommitted changes; they would not come along. Commit them on $BRANCH_NEW first:"
        git -C "$WT" status --short
        exit 1
    fi
    run git worktree remove "$WT"
    echo "  $WT removed (branch $BRANCH_NEW stays)"
else
    echo "  no worktree in the way"
fi

log "Checkout $BRANCH_NEW"
run git checkout "$BRANCH_NEW"
if [ "$DRY" = 1 ]; then
    echo "  would move to $(git rev-parse --short "$BRANCH_NEW"); local delta there vs upstream:"
    git diff --stat upstream/main.."$BRANCH_NEW" | tail -1
else
    echo "  now at $(git rev-parse --short HEAD); local delta vs upstream:"
    git diff --stat upstream/main..HEAD | tail -1
fi

# ---- 4. python packages -----------------------------------------------------
log "Python packages (.venv)"
run .venv/bin/python -m pip install -q -r requirements.txt
.venv/bin/python -c "import truststore" 2>/dev/null || \
    { echo "  truststore is new in 0.2.10 and did not install"; [ "$DRY" = 1 ] || exit 1; }

# ---- 5. repair the build folders -------------------------------------------
# This box's build-metal/CMakeCache.txt was created in a folder called build-metal.new on 22 Oct and the folder was
# renamed afterwards, so cmake refuses to build in build-metal at all. A cache that disagrees with where it sits is
# always a lie about the object tree, so it goes; the objects under CMakeFiles/ go with it and that engine is
# compiled from scratch. Build folders are regenerable - nothing here is a source file.
log "Repair the build folders"
for d in build-metal build-vision; do
    case "$PWD" in "$REPO") ;; *) echo "refusing to touch $d: not in $REPO"; exit 1 ;; esac
    cache="$d/CMakeCache.txt"
    [ -f "$cache" ] || { echo "  $d: no cache, a fresh configure"; continue; }
    made=$(sed -n 's/^CMAKE_CACHEFILE_DIR:INTERNAL=//p' "$cache" | head -1)
    if [ "$made" = "$REPO/$d" ]; then
        echo "  $d: cache ok"
    else
        echo "  $d: cache was made in $made - cmake will refuse it"
        echo "        removing $cache and $d/CMakeFiles (full rebuild of that engine)"
        [ "$DRY" = 1 ] || rm -rf "$cache" "$d/CMakeFiles"
    fi
done
if [ -d build-metal.new ]; then
    echo "  removing the leftover build-metal.new (the folder the cache was made in)"
    [ "$DRY" = 1 ] || rm -rf build-metal.new
fi

# ---- 6. build ---------------------------------------------------------------
# Strata's own Mac builder (metal/setup_mac.py's build_engine / build_vision), reached through ~/Tmp/strata-build.py:
# it carries METAL_CPP_DIR and the vision Metal flag a hand-written cmake line misses, resolves the pinned
# llama.cpp and metal-cpp, and writes the BUILD.json stamps.
log "Build (log: $BUILD_LOG)"
if [ "$DRY" = 1 ]; then
    echo "  .venv/bin/python $TMP/strata-build.py        # engine + image encoder, from scratch"
elif [ -f "$TMP/strata-build.py" ]; then
    echo "  compiling from scratch: 5-15 minutes for the engine, 1-3 for the encoder"
    echo "### $(date) checkout $(git rev-parse --short HEAD)" >> "$BUILD_LOG"
    if ! .venv/bin/python "$TMP/strata-build.py" >> "$BUILD_LOG" 2>&1; then
        echo ""
        echo "BUILD FAILED. First errors:"
        grep -m 12 -E 'error:|FAILED:|did not build' "$BUILD_LOG" || tail -30 "$BUILD_LOG"
        echo ""
        echo "Full log: $BUILD_LOG   (setup_mac also writes build-metal/build.log)"
        echo "Nothing is serving yet. Back to the old tree:"
        echo "  git -C $REPO checkout $BRANCH_OLD && ~/Tmp/strata-update.sh --rollback"
        exit 1
    fi
    tail -6 "$BUILD_LOG"
    echo "  built"
else
    echo "missing $TMP/strata-build.py - nothing to build with"; exit 1
fi

# ---- 7. smoke test (no model, no GPU work) ----------------------------------
log "Smoke test"
if [ "$DRY" = 1 ]; then
    echo "  build-metal/strata --version && build-vision/bin/strata-vision --help"
else
    VER=$(build-metal/strata --version)
    echo "  $VER"
    case "$VER" in
        *0.1.56*) ;;
        *) echo "  expected engine 0.1.56, got: $VER"; exit 1 ;;
    esac
    # strata-vision answers --help with exit 2 (it is not a usage-and-exit program), so what proves it is a real
    # binary is that it says something and did not die on a broken library.
    out=$(build-vision/bin/strata-vision --help 2>&1 || true)
    [ -n "$out" ] && echo "  strata-vision answers ($(printf '%s' "$out" | head -1 | cut -c1-58)...)" \
        || { echo "  strata-vision said nothing at all - the binary is broken"; exit 1; }
    for b in build-metal/strata build-vision/bin/strata-vision; do
        [ -x "$b" ] || { echo "  $b is missing"; exit 1; }
    done
fi

# ---- 8. serve ---------------------------------------------------------------
log "Serving again on :$PORT"
if [ "$DRY" = 1 ]; then
    echo "  nohup $LAUNCH > $SERVER_LOG 2>&1 &   then poll /health"
    exit 0
fi
nohup "$LAUNCH" > "$SERVER_LOG" 2>&1 &
echo "  server pid $!, log: $SERVER_LOG"
echo "  the pack is tens of GB: loading takes minutes. Watching /health (up to 40 min) ..."

i=0
while [ "$i" -lt 800 ]; do
    sleep 3
    body=$(curl -fsS -m 5 "http://127.0.0.1:$PORT/health" 2>/dev/null | tr -d ' ' || true)
    case "$body" in
        *'"loaded":true'*)
            echo "" && echo "  READY: $body"
            echo "  engine $(build-metal/strata --version), $(git -C "$REPO" log -1 --format='%h %s' | cut -c1-70)..."
            echo "" && echo "  Roll back if anything is wrong:  ~/Tmp/strata-update.sh --rollback"
            echo "  Done with the merge worktree?     git -C $REPO worktree remove ~/.tools/strata-next"
            exit 0 ;;
        *'"loaded"'*) printf '.' ;;
        *) printf 'x' ;;
    esac
    pgrep -f 'serve/server\.py' >/dev/null || { echo "" && echo "  the server died — last lines:"; tail -25 "$SERVER_LOG"; exit 1; }
    i=$((i + 1))
done
echo "" && echo "  still not loaded after 40 min. Watch it yourself:  tail -f $SERVER_LOG"
exit 1
