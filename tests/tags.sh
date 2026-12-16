#!/bin/sh
# tests/tags.sh — the tag gate: spike/row/round ids are commit-message
# receipts, never comment text. The retired roadmap left its rows and
# decisions' cites behind across this repo's files, and the recorder row
# (LM) with its tasks (T) left more after that; the families were evicted —
# the adjacent concept name or the guard test is each cite's home. This
# suite pins the eviction, so the next dead row cannot leave its cites
# behind: a tag pattern in a scanned file turns the gate red.
#
# Scanned: every file in the tree, tracked or not. Exempt: this gate
# itself (it documents the families it forbids). No keep-list: the repo
# carries no append-only log where a tag would be the fact, and the
# fixtures are recorded engine surfaces, verified tag-free.
set -u

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
repo=$(dirname -- "$here")

python3 - "$repo" <<'PY'
import os, re, sys
from pathlib import Path

repo = Path(sys.argv[1])

# The evicted families, pinned wholesale: the roadmap's rows and decisions
# (SU*, PM*, ST*, SF*, the C family), the TN schema chain, the KA liveness
# row, the R family with its review-round -F suffixes, and the LM recorder
# row with its T tasks (letter-suffixed: T2a-style).
TAG = re.compile(r"\b(?:C|SU|PM|ST|SF|KA|TN|LM)[0-9]+\b"
                 r"|\bR[0-9]+(?:-F[0-9]+)?\b|\bT[0-9]+[a-z]?\b")

EXEMPT = {"tests/tags.sh"}
SKIP_DIRS = {".git", "__pycache__"}

hits = []
for root, dirs, files in os.walk(repo):
    dirs[:] = sorted(d for d in dirs if d not in SKIP_DIRS)
    for name in sorted(files):
        path = Path(root) / name
        rel = str(path.relative_to(repo))
        if rel in EXEMPT:
            continue
        try:
            text = path.read_text()
        except (UnicodeDecodeError, OSError):
            continue
        for n, line in enumerate(text.splitlines(), 1):
            if TAG.search(line):
                hits.append(f"{rel}:{n}: {line.strip()}")

if hits:
    print("FAIL: dead-row tags in the tree — spike/row ids are commit-message "
          "receipts, never comment text:", file=sys.stderr)
    for h in hits:
        print("  " + h, file=sys.stderr)
    sys.exit(1)
print("ok: no dead-row tags in the tree — the evicted families stay evicted")
PY
