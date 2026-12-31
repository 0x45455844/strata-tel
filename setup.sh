#!/bin/sh
# setup.sh — install / update the strata-tel scripts and, optionally, the
# Strata engine + model on an Apple silicon Mac.
#
# What it does:
#   1. checks the box (arm64, macOS 15+, git, python3)
#   2. links the scripts from this repo into $PIBAR_CTL (default ~/.local/bin)
#      (symlinks, so a repo edit or commit is live on PATH at once and an
#      install cannot go stale)
#   3. the one-time engine install, if $STRATA_HOME is missing:
#        git clone https://github.com/Niko1221/Strata  ~/.tools/strata
#        cd ~/.tools/strata && ./setup.sh --yes --model <PACK> --context <CTX>
#                                 --port <PORT> --vision <yes|no> --no-browser
#      Strata's setup downloads the model + n-gram table (tens to ~200 GB),
#      builds the Metal engine (7-15 min), and starts the server. It is only
#      RUN when you say so (on a tty: asked; non-tty: skipped, printed).
#      Re-run Strata's ./setup.sh --setup later for another model/settings.
#   4. checks PATH and pi, prints the next steps
#
# One-time install knobs (env vars):
#   STRATA_HOME   where Strata lives, default ~/.tools/strata
#   STRATA_PACK   the quant for the one-time install, default UD-Q4_K_XL
#                 (Strata's --model: Q2_0 IQ2_XS IQ3_XXS IQ3_S UD-IQ4_XS
#                 UD-Q4_K_XL UD-Q5_K_XL UD-Q6_K_XL Q8_0)
#   CTX           context, default 65536 (96 GB+ of RAM: 64K recommended)
#   PORT          server port, default 8080
#   VISION        yes|no, default yes
#   INSTALL       set (any value) to run the one-time install without asking
#
# Idempotent: re-run after a `git pull` to update the scripts.

set -eu

die() { echo "setup.sh: $*" >&2; exit 1; }

STRATA_HOME="${STRATA_HOME:-$HOME/.tools/strata}"
STRATA_PACK="${STRATA_PACK:-UD-Q4_K_XL}"
CTX="${CTX:-65536}"
PORT="${PORT:-8080}"
VISION="${VISION:-yes}"

# --- 0. Sanity ----------------------------------------------------------------
[ "$(uname -s)" = "Darwin" ] || die "this is for macOS"
[ "$(uname -m)" = "arm64" ] || die "expected arm64 (got $(uname -m))"
# The engine keeps its buffers resident through a residency set, a macOS 15
# feature — below that it does not start.
macos_major=$(sw_vers -productVersion | cut -d. -f1)
[ "$macos_major" -ge 15 ] || die "macOS 15 or newer required (got $(sw_vers -productVersion))"
command -v git >/dev/null 2>&1 || die "git not found — install the Command Line Tools: xcode-select --install"
command -v python3 >/dev/null 2>&1 || die "python3 not found in PATH"
ram_gb=$(( $(sysctl -n hw.memsize) / 1024 / 1024 / 1024 ))
echo "==> box: $(sysctl -n machdep.cpu.brand_string), ${ram_gb} GB, macOS $(sw_vers -productVersion)"

SRC_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
# The one key-command home: $PIBAR_CTL when the box sets it, ~/.local/bin
# otherwise — the same directory pibar resolves ctls from.
DEST_DIR="${PIBAR_CTL:-$HOME/.local/bin}"
for script in strata-ctl strata-up strata-tel strata-prune strata-build; do
    [ -f "$SRC_DIR/$script" ] || die "missing $script next to setup.sh"
done

# --- 1. Scripts first ----------------------------------------------------------
# Symlinks, not copies: this repo is the source of truth, so editing or
# committing a script here changes what PATH runs, and an install can never
# fall behind the repo it came from.
mkdir -p "$DEST_DIR"
for script in strata-ctl strata-up strata-tel strata-prune strata-build; do
    chmod +x "$SRC_DIR/$script"
    ln -sfn "$SRC_DIR/$script" "$DEST_DIR/$script"
done
echo "==> linked strata-ctl / strata-up / strata-tel / strata-prune / strata-build -> $DEST_DIR"
case ":$PATH:" in
    *":$DEST_DIR:"*) ;;
    *) echo "    note: add $DEST_DIR to PATH if it is not there yet" ;;
esac
command -v pi >/dev/null 2>&1 || echo "    note: pi not found in PATH (needed for strata-up)"

# --- 2. The one-time engine install ---------------------------------------------
install_engine() {
    [ -d "$STRATA_HOME/.git" ] && die "$STRATA_HOME exists but is not a git checkout"
    disk_gb=$(( $(df -g "$HOME" | awk 'NR == 2 {print $4}') ))
    echo "==> one-time install into $STRATA_HOME (disk free: ${disk_gb} GB)"
    echo "    pack $STRATA_PACK, context $CTX, port $PORT, vision $VISION"
    echo "    this downloads the model + n-gram table (tens to ~200 GB),"
    echo "    builds the Metal engine (7-15 min), and starts the server."
    if [ -t 0 ] && [ -z "${INSTALL:-}" ]; then
        printf 'setup.sh: run the one-time install now? [y/N] '
        read -r answer || answer=""
        [ "$answer" = "y" ] || [ "$answer" = "Y" ] || {
            echo "    skipped — run it later:"
            echo "      git clone https://github.com/Niko1221/Strata \"$STRATA_HOME\" && cd \"$STRATA_HOME\""
            echo "      ./setup.sh --yes --model $STRATA_PACK --context $CTX --port $PORT --vision $VISION --no-browser"
            return 0
        }
    fi
    git clone https://github.com/Niko1221/Strata "$STRATA_HOME"
    (
        cd "$STRATA_HOME"
        exec ./setup.sh --yes --model "$STRATA_PACK" --context "$CTX" \
            --port "$PORT" --vision "$VISION" --no-browser
    )
    echo "==> engine + model installed"
}

list_configs() {
    for f in "$STRATA_HOME"/strata-*.json; do
        [ -f "$f" ] || continue
        case "$f" in *.shared-settings.json|*.bak) continue ;; esac
        basename "$f"
    done
}

if [ -d "$STRATA_HOME" ]; then
    echo "==> Strata install found at $STRATA_HOME"
    cfgs=$(list_configs 2>/dev/null || true)
    if [ -n "$cfgs" ]; then
        printf '%s\n' "$cfgs" | sed 's/^/    config  /'
        if [ -x "$STRATA_HOME/.venv/bin/python" ]; then
            echo "    engine  ready (.venv present)"
        else
            echo "    engine  .venv missing — run $STRATA_HOME/setup.sh to finish the install"
        fi
    else
        echo "    no strata-*.json run config yet — run Strata's ./setup.sh in $STRATA_HOME"
    fi
elif [ -n "${INSTALL:-}" ]; then
    install_engine
else
    echo "==> $STRATA_HOME is missing — the one-time install (model download + engine build)"
    echo "    is opt-in because it pulls tens of GB. Run it now, or later:"
    echo "      $0 INSTALL=1            (or: git clone https://github.com/Niko1221/Strata \"$STRATA_HOME\""
    echo "                                   && cd \"$STRATA_HOME\" && ./setup.sh --yes --model $STRATA_PACK"
    echo "                                   --context $CTX --port $PORT --vision $VISION --no-browser)"
fi

# --- 3. Next steps ---------------------------------------------------------------
echo
echo "Next steps:"
echo "  strata-up                # start the server if needed, wire pi to it, exec pi"
echo "  strata-ctl status        # is the server up? (default port $PORT)"
echo "  strata-tel               # live dashboard"
echo
echo "Tuning: strata-ctl help / strata-up header — sampling (TEMPERATURE, TOP_P, ...),"
echo "STRATA_MODEL (which run config), PORT, and any exported STRATA_METAL_* var."
