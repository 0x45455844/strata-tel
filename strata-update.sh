#!/bin/sh
# strata-update.sh — move ~/.tools/strata onto a newer Strata, rebuild the Mac
# engines, and move the baseline branch.
#
# In order: refuse while an engine is resident; tag the commit being left; check out
# the target ref; build terminal/.venv (0.2.16 moved the Terminal into terminal/) and
# install its packages; move the run configs there and re-path the layout inside them;
# compile the Metal engine and the image encoder with upstream's own builder through
# strata-build; smoke the two binaries; move the baseline branch; stop. Serving is
# `strata-ctl up $PORT`, run when you want it; `--up` chains it onto the end.
#
# RUN IT AFTER QUITTING PI, with `strata-ctl stop` already done. The engine answering
# this session is the one being replaced, and the server lazy-imports serve/*.py and
# strata_control/* out of the tree it was started in — so the checkout has to happen
# with nothing running.
#
#   strata-update.sh                        catch up to the default ref ($TARGET)
#   strata-update.sh --ref catchup/0.2.16   an explicit ref (branch, tag, sha)
#   strata-update.sh --dry-run              print the plan, change nothing
#   strata-update.sh --force                stop a running server/engine first, and
#                                           accept a target at or behind the live tree
#   strata-update.sh --up                   chain the start at the end (rollback serves)
#   strata-update.sh --rollback [REF]       go back to REF (default: the newest
#                                           pre-* tag this script made) and serve
#
# The default target is `next`, the fork's own baseline. A finished catch-up moves `next`
# up to the merged branch it just cut over to, so the default keeps meaning "the newest
# tree we run"; a target at or behind what is checked out is refused, because that is
# --rollback's job and it says so.
#
# Nothing secret is in here: the API key belongs to `strata-ctl key`, and the server is
# started by `strata-ctl up`, which already knows the config, the port and the sampling
# settings. Logs go to ~/Library/Logs/strata, beside the serve logs — not ~/Tmp, which
# nothing cleans and nobody looks in. Model files under ~/Weights are never touched.
#
# The old tree is not deleted: its .venv and build-metal/ stay where they were, so a
# rollback is a checkout and a start, not a rebuild.

set -eu

SELF_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
REPO="${STRATA_HOME:-$HOME/.tools/strata}"
CTL="$SELF_DIR/strata-ctl"
TARGET="${STRATA_UPDATE_REF:-next}"
PORT="${STRATA_PORT:-8080}"
LOG_DIR="$HOME/Library/Logs/strata"
TS=$(date +%Y%m%d-%H%M%S)
BUILD_LOG="$LOG_DIR/build-$TS.log"
RUN_MODE=update
DRY=0
FORCE=0
DO_UP=0
ROLLBACK_REF=""

while [ $# -gt 0 ]; do
    case "$1" in
        --dry-run)  DRY=1 ;;
        --force)    FORCE=1 ;;
        --up)       DO_UP=1 ;;
        --rollback) RUN_MODE=rollback ;;
        --ref)
            shift
            [ $# -gt 0 ] && [ -n "$1" ] || { echo "strata-update: --ref needs a value (--ref catchup/0.2.16)"; exit 2; }
            TARGET=$1 ;;
        -h|--help)  sed -n '2,30p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        # a flag that is not one of the above must not become the target ref
        -*) echo "strata-update: unknown flag $1 (--help lists them)"; exit 2 ;;
        *)  if [ "$RUN_MODE" = rollback ] && [ -z "$ROLLBACK_REF" ]; then ROLLBACK_REF=$1
            else TARGET=$1; fi ;;
    esac
    shift
done

log() { printf '\n\033[1m== %s\033[0m\n' "$*"; }
run() {
    printf '  + %s\n' "$*"
    [ "$DRY" = 1 ] && return 0
    "$@"
}

cd "$REPO" || { echo "strata-update: no $REPO here"; exit 1; }
[ -x "$CTL" ] || { echo "strata-update: no $CTL — run this from the strata-tel clone"; exit 1; }

# An engine is resident? Name it; do not silently kill the thing answering a conversation.
live() { pgrep -f 'serve/server\.py|build-metal/strata|build-vision/bin/strata-vision' 2>/dev/null || true; }

# ---- rollback ---------------------------------------------------------------
if [ "$RUN_MODE" = rollback ]; then
    if [ -z "$ROLLBACK_REF" ]; then
        ROLLBACK_REF=$(git tag --list 'pre-*' --sort=-creatordate | head -1)
        [ -n "$ROLLBACK_REF" ] || { echo "strata-update: no pre-* tag to roll back to (give one: --rollback <ref>)"; exit 1; }
        echo "  newest tag this script made: $ROLLBACK_REF"
    fi
    log "Rolling back to $ROLLBACK_REF"
    [ -z "$(live)" ] || { echo "stop the running server first: strata-ctl stop $PORT"; exit 1; }
    run git checkout "$ROLLBACK_REF"
    # The layout move put the run configs in terminal/; an old tree reads them from the
    # root, so put them back beside the tree they belong to (the migrated copy stays,
    # renamed, so nothing is lost either way).
    for bak in terminal/strata-*.json.pre-layout.bak; do
        [ -f "$bak" ] || continue
        name=${bak##*/}; name=${name%.pre-layout.bak}
        [ -f "$name" ] && { echo "  $name already at the root, left alone"; continue; }
        run cp -p "$bak" "$name"
        echo "  restored $name from $bak"
    done
    [ "$DRY" = 1 ] && exit 0
    log "Serving again on :$PORT"
    exec "$CTL" up "$PORT"
fi

# ---- 1. preflight -----------------------------------------------------------
log "Preflight"
[ -z "$(git status --porcelain --untracked-files=no)" ] || {
    echo "tracked files are modified here; commit or stash them first:"; git status --porcelain --untracked-files=no; exit 1; }
git rev-parse --verify -q "$TARGET^{commit}" >/dev/null || { echo "no such ref: $TARGET (git branch -a; git tag)"; exit 1; }
# A stale default must not move the install backwards. When the target is an ancestor of
# what is checked out it IS this tree, or an older one, and the checkout below would
# rebuild the older engine and re-serve it as an upgrade.
if [ "$RUN_MODE" = update ] && git merge-base --is-ancestor "$TARGET" HEAD 2>/dev/null; then
    if [ "$(git rev-parse "$TARGET^{commit}")" = "$(git rev-parse HEAD)" ]; then
        echo "already at $(git rev-parse --short HEAD): $TARGET is the checked-out tree, nothing to move."
    else
        echo "$TARGET is behind the checked-out tree ($(git rev-parse --short HEAD)): this would move backwards."
        newer=$(git for-each-ref --sort=-committerdate --format='%(refname:short)' refs/heads/catchup/ | head -1)
        [ -n "$newer" ] && echo "  newest catch-up branch here: $newer"
        echo "  to go back on purpose: strata-update.sh --rollback $TARGET"
    fi
    [ "$FORCE" = 1 ] || exit 1
    echo "  continuing anyway (--force)"
fi
if [ "$DRY" != 1 ] && [ -n "$(live)" ]; then
    echo "A Strata server or engine is running (pids: $(live | tr '\n' ' '))."
    echo "That is the engine this session talks to. Quit pi and run 'strata-ctl stop $PORT' first,"
    echo "or re-run with --force to stop it here."
    [ "$FORCE" = 1 ] || exit 1
    log "Stopping the running server (--force)"
    run "$CTL" stop "$PORT"
    while [ -n "$(live)" ]; do sleep 3; done
    echo "stopped."
fi
FROM=$(git rev-parse --short HEAD)
TO=$(git rev-parse --short "$TARGET^{commit}")
echo "  from $FROM ($(git describe --tags --always 2>/dev/null))"
echo "  to   $TO ($(git log -1 --format=%s "$TARGET" | cut -c1-70)...)"
echo "  our commits on top of upstream there: $(git rev-list --count "$TARGET" --not upstream/main 2>/dev/null || echo '?')"

# ---- 2. safety net ----------------------------------------------------------
log "Safety net"
BK="pre-$TO-$TS"
run git tag "$BK" HEAD
echo "  left tree tagged $BK (rollback: strata-update.sh --rollback $BK)"

# ---- 3. the new tree --------------------------------------------------------
# A catch-up is merged in a throwaway worktree, and git refuses to check out a branch
# another worktree holds, so that worktree goes away first - only when it is clean, and
# only after saying which one it is removing.
log "Release the worktree holding $TARGET"
WT=$(git worktree list --porcelain | awk -v ref="refs/heads/$TARGET" '
    $1 == "worktree" { w = $2 } $1 == "branch" && $2 == ref { print w }')
if [ -n "$WT" ]; then
    if [ -n "$(git -C "$WT" status --porcelain --untracked-files=no)" ]; then
        echo "$WT holds $TARGET and has uncommitted changes; they would not come along:"
        git -C "$WT" status --short
        exit 1
    fi
    run git worktree remove "$WT"
    echo "  $WT removed (the branch itself stays)"
else
    echo "  no worktree holds $TARGET"
fi

log "Checkout $TARGET"
run git checkout "$TARGET"
if [ "$DRY" = 1 ]; then
    echo "  would be at $TO; our delta there vs upstream:"
    git diff --stat upstream/main.."$TARGET" | tail -1
else
    echo "  now at $(git rev-parse --short HEAD); our delta vs upstream:"
    git diff --stat upstream/main..HEAD | tail -1
fi

# 0.2.16 moved the Terminal into terminal/: the server, the venv and the run configs
# all live there now, and the engine's sources moved to engine/. Asked of the ref, not
# of the working tree, so --dry-run describes the tree it would move to.
NEW_LAYOUT=0
git cat-file -e "$TARGET:terminal/serve/server.py" 2>/dev/null && NEW_LAYOUT=1
INSTALL_DIR=$( [ "$NEW_LAYOUT" = 1 ] && echo "$REPO/terminal" || echo "$REPO" )
ENGINE_DIR=$( [ "$NEW_LAYOUT" = 1 ] && echo "$REPO/engine" || echo "$REPO" )
echo "  install dir: $INSTALL_DIR"

# ---- 4. the venv ------------------------------------------------------------
log "Python packages ($INSTALL_DIR/.venv)"
VENV="$INSTALL_DIR/.venv"
if [ -d "$VENV" ]; then
    echo "  reusing the existing venv"
else
    PY=${STRATA_PYTHON:-python3.12}
    command -v "$PY" >/dev/null || PY=python3
    echo "  creating it with $($PY -V 2>&1)"
    run "$PY" -m venv "$VENV"
fi
# requirements-build.txt is cmake + ninja (the engine build has no Homebrew path), and
# requirements-monitor.txt brings the TUI's rich; without it test collection and the
# monitor die with ModuleNotFoundError: No module named 'rich'.
if [ "$DRY" != 1 ] || [ -d "$VENV" ]; then
    run "$VENV/bin/python" -m pip install -q --upgrade pip
    run "$VENV/bin/python" -m pip install -q -r "$INSTALL_DIR/requirements.txt" \
        -r "$INSTALL_DIR/requirements-build.txt" -r "$INSTALL_DIR/requirements-monitor.txt"
fi
[ "$DRY" = 1 ] && [ ! -d "$VENV" ] || \
    "$VENV/bin/python" -c "import truststore, PIL, psutil" 2>/dev/null || \
    { echo "  the venv is missing something the server imports (truststore / PIL / psutil)"; [ "$DRY" = 1 ] || exit 1; }
[ "$DRY" = 1 ] && [ ! -d "$VENV" ] || echo "  pillow $("$VENV/bin/python" -c 'import PIL; print(PIL.__version__)' 2>/dev/null)"

# ---- 5. the run configs -----------------------------------------------------
# The server resolves --config from its cwd, so the configs have to sit in the install
# dir; and the paths inside them name the layout, so they are re-written, not copied
# blindly. The original is kept beside the tree it came from as <name>.pre-layout.bak
# (a *.bak is not a config to strata-ctl's resolve_config), and ~/Weights is untouched.
log "Run configs"
if [ "$NEW_LAYOUT" = 1 ]; then
    REPO="$REPO" INSTALL_DIR="$INSTALL_DIR" DRY="$DRY" python3 - <<'PY'
import json, os, re, shutil, sys
repo, dst, dry = os.environ["REPO"], os.environ["INSTALL_DIR"], os.environ["DRY"] == "1"
moved = 0
for name in sorted(os.listdir(repo)):
    if not (name.startswith("strata-") and name.endswith(".json")):
        continue
    if name.endswith((".shared-settings.json", ".bak")):
        src = os.path.join(repo, name)
        if not os.path.isfile(src) or os.path.exists(os.path.join(dst, name)):
            continue
        print(f"  {'would move' if dry else 'moving'} {name}")
        if not dry:
            shutil.move(src, os.path.join(dst, name))
        moved += 1
        continue
    src = os.path.join(repo, name)
    out = os.path.join(dst, name)
    if os.path.exists(out):
        print(f"  {name}: already in the install dir, left alone")
        continue
    try:
        cfg = json.load(open(src))
    except (OSError, ValueError) as e:
        print(f"  {name}: unreadable ({e}), not touched"); continue
    def rep(p):
        if not isinstance(p, str):
            return p
        for old, new in ((f"{repo}/build-metal", f"{repo}/engine/build-metal"),
                         (f"{repo}/build-vision", f"{repo}/engine/build-vision"),
                         (f"{repo}/data/", f"{repo}/terminal/data/")):
            if p.startswith(old):
                return new + p[len(old):]
        return p
    for key in ("exe", "log"):
        cfg[key] = rep(cfg.get(key))
    if cfg.get("cwd") in (repo, repo + "/"):
        cfg["cwd"] = dst
    if isinstance(cfg.get("vision"), dict):
        cfg["vision"]["exe"] = rep(cfg["vision"].get("exe"))
    args, skip = [], False
    for i, a in enumerate(cfg.get("args") or []):
        if skip:
            skip = False
            args.append(rep(a)); continue
        args.append(a)
        if a == "--expert-profile":
            skip = True
    cfg["args"] = args
    print(f"  {name}: re-pathed for the 0.2.16 layout"
          if cfg.get("cwd") == dst else f"  {name}: moved as-is")
    if not dry:
        shutil.copy2(src, f"{src}.pre-layout.bak")
        with open(out, "w", encoding="utf-8") as f:
            json.dump(cfg, f, indent=2, ensure_ascii=False)
            f.write("\n")
        os.remove(src)
    moved += 1
for name in sorted(os.listdir(repo)):
    if name.startswith("run-") and name.endswith(".sh"):
        print(f"  note: {name} at the root is the old layout's launcher; strata-ctl starts the server, not it")
print(f"  {'would move' if dry else 'moved'} {moved} file(s); originals kept as *.pre-layout.bak")
PY
else
    echo "  pre-0.2.16 tree: the configs already sit at the root"
fi

# ---- 6. build ---------------------------------------------------------------
# Upstream's own Mac builder, through strata-build: it carries METAL_CPP_DIR and the
# vision Metal flag a hand-written cmake line misses, resolves the vendored ggml, and
# writes the BUILD.json stamps that make a second run a no-op.
log "Build (log: $BUILD_LOG)"
ENGINE_EXE="$ENGINE_DIR/build-metal/strata"
VISION_EXE="$ENGINE_DIR/build-vision/bin/strata-vision"
# The version the binary answers, read from the ref rather than the working tree so
# --dry-run answers for the tree it would move to. Since upstream 0c2f2afdc the Metal
# engine prints the Mac package version compiled in from STRATA_VERSION in the metal
# CMakeLists (engine/metal/ since 0.2.16, metal/ before) — pinned by upstream's own
# test_tui2_023_versions — NOT the product's project(strata VERSION ...), which tracks
# Control and never matched the metal binary's text.
WANT=$(git show "$TARGET:engine/metal/CMakeLists.txt" 2>/dev/null | sed -n 's/.*STRATA_VERSION="\([^"]*\)".*/\1/p' | head -1)
[ -n "$WANT" ] || WANT=$(git show "$TARGET:metal/CMakeLists.txt" 2>/dev/null | sed -n 's/.*STRATA_VERSION="\([^"]*\)".*/\1/p' | head -1)
if [ "$DRY" = 1 ]; then
    echo "  $VENV/bin/python $SELF_DIR/strata-build --root $REPO    # engine + encoder, expected engine $WANT"
elif [ -f "$SELF_DIR/strata-build" ]; then
    echo "  from scratch that is 5-15 minutes for the engine, 1-3 for the encoder"
    echo "### $(date) checkout $(git rev-parse --short HEAD)" >> "$BUILD_LOG"
    if ! "$VENV/bin/python" "$SELF_DIR/strata-build" --root "$REPO" >> "$BUILD_LOG" 2>&1; then
        echo ""
        echo "BUILD FAILED. First errors:"
        grep -m 12 -E 'error:|FAILED:|did not build' "$BUILD_LOG" || tail -30 "$BUILD_LOG"
        echo ""
        echo "Full log: $BUILD_LOG   (setup_mac also writes $(dirname "$ENGINE_EXE")/build.log)"
        echo "Nothing is serving yet. Back to the tree you left:"
        echo "  git -C $REPO checkout $BK && $SELF_DIR/strata-update.sh --rollback $BK"
        exit 1
    fi
    tail -6 "$BUILD_LOG"
    echo "  built"
else
    echo "missing $SELF_DIR/strata-build — nothing to build with"; exit 1
fi

# ---- 7. smoke test (no model, no GPU work) ----------------------------------
log "Smoke test"
if [ "$DRY" = 1 ]; then
    echo "  $ENGINE_EXE --version   (expected: $WANT)"
    echo "  $VISION_EXE --version"
else
    VER=$("$ENGINE_EXE" --version 2>&1 | head -1)
    echo "  $VER"
    if [ -n "$WANT" ] && ! printf '%s' "$VER" | grep -q "$WANT"; then
        echo "  expected engine $WANT (STRATA_VERSION in the metal CMakeLists), got: $VER"; exit 1
    fi
    # --version, not --help: strata_vision.cpp knows --version and answers 2 for anything else, so a --help probe
    # fails on a perfectly good encoder and stops the update before the baseline move
    "$VISION_EXE" --version >/dev/null 2>&1 || { echo "  the image encoder does not run: $VISION_EXE"; exit 1; }
    echo "  engine and encoder answer; the model is loaded by the start, which is a step of its own"
fi

# ---- 8. the baseline --------------------------------------------------------
# The merged branch becomes the baseline, and this is the point where it is earned: the
# build and the smoke test have passed, so a failure in a chained start (--up) is a start
# failure, not a bad tree. `next` is where the next catch-up worktree is seeded from, so
# leave it on the tree that is now live. Fast-forward only, and only for a catchup/*
# branch - a sha or tag checkout moves nothing.
log "Baseline"
case "$TARGET" in
    catchup/*)
        if ! git merge-base --is-ancestor next "$TARGET" 2>/dev/null; then
            echo "  next has diverged from $TARGET; left alone (fast-forward only here)"
        elif [ "$DRY" = 1 ] || git branch -f next "$TARGET" 2>/dev/null; then
            echo "  + git branch -f next $TARGET"
            echo "  next now points at $TARGET: the next catch-up seeds from this tree"
        else
            held=$(git worktree list --porcelain | awk '/^worktree /{w=$2} $1 == "branch" && $2 == "refs/heads/next" {print w}')
            echo "  next is used by the worktree ${held:-at another path}; end that checkout first:"
            echo "    git worktree remove ${held:-<path>} && git branch -f next $TARGET"
        fi ;;
esac

# ---- 9. serve again, only when asked ----------------------------------------
# Not the default: the build is the long part and the start is the part that loads a
# model into RAM, so they are two decisions, and this box usually wants the second one
# made after pi is back. Rollback serves unconditionally, above: there the point of the
# command is to be answering again.
if [ "$DO_UP" = 0 ]; then
    log "Done: cut over, built, and not started"
    echo "  when you want it: $CTL up $PORT   then   $CTL status $PORT"
    exit 0
fi
log "Serving on :$PORT"
[ "$DRY" = 1 ] && { echo "  + $CTL up $PORT"; exit 0; }
"$CTL" up "$PORT"
"$CTL" status "$PORT"
