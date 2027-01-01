#!/usr/bin/env bash
# tests/run-all.sh — the whole gate in one command: every suite in PARALLEL
# (one process each), one verdict. Every suite here runs offline against
# fakes in its own mktemp scratch with a re-homed HOME and a free
# (bind-0) or suite-private port, so suites do not share
# state. Every suite was audited concurrent-safe before backgrounding;
# a future suite that is not must be made so before joining, not run
# serially behind a flag. The family's template: omlx-tel tests/run-all.sh.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/strata-tel-gate.XXXXXX")" || exit 1
trap 'rm -rf "$scratch"' EXIT

pids=()
names=()
for suite in "$here"/*.sh; do
    name="$(basename "$suite")"
    case "$name" in _*) continue ;; esac        # a sourced library, not a gate
    [ "$name" = "run-all.sh" ] && continue      # this script is not a suite
    sh "$suite" >"$scratch/$name.log" 2>&1 &
    pids+=($!)
    names+=("$name")
done

rc=0
for i in "${!pids[@]}"; do
    if wait "${pids[$i]}"; then
        printf '\033[32m  ok    %s\033[0m\n' "${names[$i]}"
    else
        printf '\033[31m  FAIL  %s\033[0m\n' "${names[$i]}"
        sed 's/^/        /' "$scratch/${names[$i]}.log"
        rc=1
    fi
done

echo
if [ $rc -eq 0 ]; then
    printf '\033[32mgates green (%d suites, parallel)\033[0m\n' "${#names[@]}"
else
    printf '\033[31ma suite failed\033[0m\n'
fi
exit $rc
