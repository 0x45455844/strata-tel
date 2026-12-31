#!/bin/sh
# tests/setup-links.sh — setup.sh links the scripts FROM the repo INTO
# $PIBAR_CTL (default ~/.local/bin), as symlinks pointing into the repo,
# and a re-run replaces them instead of failing.
#
# Why links, not copies: the scripts resolve their own directory for
# models.list and each other — a copy in ~/.local/bin orphans both beside
# the repo. This test pins the link shape so the install cannot quietly go
# back to `cp`.
#
# Nothing here installs the engine: uname / sw_vers / sysctl are stubs in a
# fixture bin at the front of PATH (git too — a stub that refuses, so a
# reached engine install fails loudly instead of cloning), HOME points
# into the fixture, and stdin is /dev/null with INSTALL unset, so the
# one-time engine install stays opt-in and prints instructions instead of
# running.

set -u

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
repo=$(dirname -- "$here")
scratch=$(mktemp -d "${TMPDIR:-/tmp}/setup-links.XXXXXX")
trap 'rm -rf "$scratch"' EXIT INT TERM

fails=0
ok() { echo "  ok $*"; }
bad() { echo "  FAIL $*" >&2; fails=$((fails + 1)); }

box=$scratch/box
mkdir -p "$box/bin" "$box/home"

cat >"$box/bin/uname" <<'EOF'
#!/bin/sh
case "${1:-}" in
    -m) printf 'arm64\n' ;;
    *)  printf 'Darwin\n' ;;
esac
EOF
cat >"$box/bin/sw_vers" <<'EOF'
#!/bin/sh
printf '15.0\n'
EOF
cat >"$box/bin/sysctl" <<'EOF'
#!/bin/sh
case "${1:-}" in
    -n) shift ;;
esac
case "${1:-}" in
    hw.memsize) printf '68719476736\n' ;;
    machdep.cpu.brand_string) printf 'Apple M4 Pro\n' ;;
    *) exit 1 ;;
esac
EOF
cat >"$box/bin/git" <<'EOF'
#!/bin/sh
# The one-time engine install clones Strata. This fixture must NEVER reach
# it: an unstubbed git would do a real tens-of-GB clone inside a test. The
# stub logs and refuses; `command -v git` does not exec it.
printf 'git %s\n' "$*" >>"$STUB_LOG"
printf 'setup-links: reached the engine install — refusing to clone\n' >&2
exit 99
EOF
chmod +x "$box/bin/"*

scripts="strata-ctl strata-up strata-tel strata-prune strata-build"

check_links() {
    # $1 = the directory the links must land in
    for script in $scripts; do
        link="$1/$script"
        if [ ! -L "$link" ]; then
            bad "$link is not a symlink (a copy would orphan models.list)"
            continue
        fi
        target=$(readlink "$link")
        if [ "$target" = "$repo/$script" ]; then
            ok "$script -> $repo/$script"
        else
            bad "$link points at $target, not $repo/$script"
        fi
        [ -x "$link" ] && ok "$script is executable through the link" \
            || bad "$link is not executable"
    done
}

# The caller may carry PIBAR_CTL / INSTALL / STRATA_HOME of its own.
# Pre-set all three into the scratch tree: the runs must NOT inherit them
# (env -u below), or a test run would write links into the caller's real
# key-command home or start a real engine install.
leaked=$scratch/leaked-ctl
leaked_home=$scratch/leaked-strata
export PIBAR_CTL="$leaked"
export INSTALL=1
export STRATA_HOME="$leaked_home"
STUB_LOG=$scratch/stubs.log
export STUB_LOG
: >"$STUB_LOG"

run_setup() {
    # $1 = extra env assignment (e.g. PIBAR_CTL=...), or "" for none
    if [ -n "$1" ]; then
        env -u INSTALL -u STRATA_HOME HOME="$box/home" PATH="$box/bin:$PATH" $1 \
            sh "$repo/setup.sh" </dev/null >"$scratch/out" 2>&1
    else
        env -u PIBAR_CTL -u INSTALL -u STRATA_HOME HOME="$box/home" PATH="$box/bin:$PATH" \
            sh "$repo/setup.sh" </dev/null >"$scratch/out" 2>&1
    fi
    return $?
}

# 1. Default home: links land in ~/.local/bin.
run_setup ""
rc=$?
[ "$rc" -eq 0 ] && ok "setup.sh exits 0 (rc=$rc)" \
    || bad "setup.sh exited $rc:
$(sed 's/^/      /' "$scratch/out")"
check_links "$box/home/.local/bin"

# 2. Idempotent: a re-run succeeds and the links are still links into the repo.
run_setup ""
rc=$?
[ "$rc" -eq 0 ] && ok "second run exits 0 (rc=$rc)" \
    || bad "second run exited $rc:
$(sed 's/^/      /' "$scratch/out")"
check_links "$box/home/.local/bin"

# 2b. Nothing inherited leaked: no links in the caller's PIBAR_CTL, no
# engine install attempted under the inherited INSTALL/STRATA_HOME.
[ ! -e "$leaked" ] && ok "pre-set PIBAR_CTL did not leak into default runs" \
    || bad "default runs wrote into the inherited PIBAR_CTL ($leaked)"
[ ! -e "$leaked_home" ] && ok "pre-set STRATA_HOME was not used" \
    || bad "the inherited STRATA_HOME ($leaked_home) was used"
if grep -q '^git' "$STUB_LOG"; then
    bad "the engine install was reached: $(grep '^git' "$STUB_LOG" | tr '\n' ';')"
else
    ok "never reached the engine install (git untouched)"
fi

# 3. $PIBAR_CTL set: links land there instead.
ctl_dir=$scratch/ctl
run_setup "PIBAR_CTL=$ctl_dir"
rc=$?
[ "$rc" -eq 0 ] && ok "setup.sh with PIBAR_CTL exits 0 (rc=$rc)" \
    || bad "setup.sh with PIBAR_CTL exited $rc:
$(sed 's/^/      /' "$scratch/out")"
check_links "$ctl_dir"
if grep -q '^git' "$STUB_LOG"; then
    bad "the engine install was reached on the PIBAR_CTL run: $(grep '^git' "$STUB_LOG" | tr '\n' ';')"
else
    ok "the PIBAR_CTL run stayed link-only (git untouched)"
fi

echo
[ "$fails" -eq 0 ] && echo "setup-links: all checks passed" || echo "setup-links: $fails FAILED"
exit "$fails"
