#!/usr/bin/env python3
"""tel_schema.py — the common telemetry schema and its validator.

The shared spine is MINIMAL by ruling: decode tok/s, prefill tok/s, TTFT, cache
hits/reuse, memory, queue, lifetime counts, drafts — nothing else. The mapping
names, per field, the source path on the surface, a derivation, or ABSENT with
the reason. A gap is an ABSENT entry here, never an engine-side ask.

This repo carries its own independent copy of the schema and validates its own
surface only. Other engine repos carry their own copies the same way: similar
layout, no shared package, and no cross-repo read — nothing here names or
opens another engine's files.

Surface measured (fixtures/ records it):
  strata  GET /metrics JSON (serve/server.py metrics()) — live dump; TTFT is
          recorded per request but exposed only as /metrics/prometheus
          histograms, so on this surface it is ABSENT.

Validator: every field of the spine resolves on the primary fixture to a
value, or is declared ABSENT — and an ABSENT stays honest: the near-keys named
with it must appear NOWHERE in the recorded fixture, so an engine that grows
the metric fails here instead of quietly widening the gap.
Run: python3 tel_schema.py            (report + exit 0/1; gate: tests/tel-schema.sh)

to_common() is the adapter — it applies the map to a LIVE surface dict with the
same specs the validator resolves, so the read path cannot drift from the
schema.
"""

from __future__ import annotations

import json
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent

# The spine: (name, unit, meaning). A field joins only if at least one engine
# serves it, or its absence is itself a measured fact worth pinning.
FIELDS = [
    ("decode_tok_s", "tok/s", "decode throughput now — the engine's aggregate"),
    ("prefill_tok_s", "tok/s", "prefill throughput now"),
    ("ttft_ms", "ms", "time to first token, p50 of the window the engine keeps"),
    ("cache_hits", "count", "prefix-cache hits, lifetime"),
    ("cache_reused_tokens", "tokens", "prompt tokens served from cache instead of compute, lifetime"),
    ("memory_current_bytes", "bytes", "engine memory in use now"),
    ("memory_limit_bytes", "bytes", "the engine's memory ceiling (governor limit / Metal working set / budget)"),
    ("queue_waiting", "count", "requests waiting for a slot, now"),
    ("requests_submitted", "count", "requests accepted, lifetime"),
    ("requests_completed", "count", "requests finished, lifetime"),
    ("requests_failed", "count", "requests that died, lifetime"),
    ("decode_tokens_total", "tokens", "decode output tokens, lifetime"),
    ("drafted_tokens", "count", "draft tokens offered, lifetime"),
    ("accepted_draft_tokens", "count", "draft tokens accepted, lifetime"),
]

FIELD_NAMES = [f[0] for f in FIELDS]


# --- specs -------------------------------------------------------------------
# {"path": "a.b.c"}                direct path into the fixture JSON
# {"derive": fn, "src": "what"}    fn(fixture) -> value; src names it for the report
# {"absent": reason, "near": [k]}  not on the surface; k is scanned for (lowercased
#                                  substring of any key) so a grown engine fails here

ENGINES = {
    "strata": {
        "surface": "GET /metrics (JSON)",
        "primary": "fixtures/strata_metrics.json",
        "also": [],
        "recorded": "live dump; TTFT exists only as /metrics/prometheus histograms",
        "map": {
            # live.* values are null outside their state (tok_s only while
            # generating) — the key IS the source; null is "no value now".
            "decode_tok_s": {"path": "live.tok_s"},
            "prefill_tok_s": {"path": "live.prefill_tok_s_mean"},
            "ttft_ms": {"absent": "recorded per request, but exposed only as "
                                  "/metrics/prometheus histograms — not on the /metrics JSON spine",
                        "near": ["ttft", "first_token"]},
            "cache_hits": {"path": "conversation_cache.requests_reused"},
            "cache_reused_tokens": {"path": "conversation_cache.reused_tokens"},
            "memory_current_bytes": {"path": "hardware.gpu_mem_used"},
            "memory_limit_bytes": {"path": "hardware.gpu_mem_total"},
            "queue_waiting": {"path": "live.queued"},
            "requests_submitted": {"absent": "no submitted counter; totals.requests counts completions",
                                   "near": ["submitted"]},
            "requests_completed": {"path": "totals.requests"},
            "requests_failed": {"absent": "no failure counter on the surface",
                                "near": ["failed"]},
            "decode_tokens_total": {"path": "totals.output_tokens"},
            "drafted_tokens": {"path": "totals.drafts_offered"},
            "accepted_draft_tokens": {"path": "totals.drafts_accepted"},
        },
    },
}


# --- validation --------------------------------------------------------------

def _walk_keys(node, out):
    if isinstance(node, dict):
        for key, value in node.items():
            out.add(key.lower())
            _walk_keys(value, out)
    elif isinstance(node, list):
        for item in node:
            _walk_keys(item, out)
    return out


def _resolve(fixture, spec):
    """Returns (value, description) or raises LookupError."""
    if "path" in spec:
        node = fixture
        for part in spec["path"].split("."):
            if not isinstance(node, dict) or part not in node:
                raise LookupError(spec["path"])
            node = node[part]
        return node, spec["path"]
    if "derive" in spec:
        value = spec["derive"](fixture)
        if value is None:
            raise LookupError(spec["src"])
        return value, spec["src"]
    raise LookupError("malformed spec")


def check(engine: str, root: Path = HERE) -> list[str]:
    findings = []
    config = ENGINES[engine]
    fixtures = {}
    for rel in [config["primary"], *config["also"]]:
        path = root / rel
        if not path.exists():
            findings.append(f"{engine}: fixture missing: {rel}")
            return findings
        if rel.endswith(".txt"):
            continue  # companion surface, not parsed as JSON
        fixtures[rel] = json.loads(path.read_text())

    keys = set()
    for fixture in fixtures.values():
        _walk_keys(fixture, keys)

    for name in FIELD_NAMES:
        spec = config["map"].get(name)
        if spec is None:
            findings.append(f"{engine}.{name}: no mapping at all")
            continue
        if "absent" in spec:
            for near in spec["near"]:
                hit = next((k for k in keys if near in k), None)
                if hit:
                    findings.append(
                        f"{engine}.{name}: stale ABSENT — {engine} now shows key {hit!r}; "
                        f"move the field off ABSENT")
            continue
        try:
            _resolve(fixtures[config["primary"]], spec)
        except LookupError as error:
            findings.append(f"{engine}.{name}: does not resolve on {config['primary']} ({error})")
    return findings


def to_common(surface: dict, engine: str = "strata") -> dict:
    """The adapter: an engine's live surface dict -> the common spine.

    Every field of the spine is a key; the value is the map's resolution on
    the surface, or None — "no value now": a key absent at this instant, a
    source that is null outside its state (strata's live.* between
    generations), or a field declared ABSENT. The reason an ABSENT is absent
    rides the map, not the output.
    """
    config = ENGINES[engine]
    common = {}
    for name in FIELD_NAMES:
        spec = config["map"].get(name)
        if spec is None or "absent" in spec:
            common[name] = None
            continue
        try:
            value, _description = _resolve(surface, spec)
        except LookupError:
            value = None
        common[name] = value
    return common


def main(argv: list[str]) -> int:
    engines = argv[1:] or list(ENGINES)
    bad = 0
    for engine in engines:
        config = ENGINES[engine]
        print(f"== {engine} — {config['surface']}")
        print(f"   recorded: {config['recorded']}")
        for name, unit, meaning in FIELDS:
            spec = config["map"].get(name, {})
            if "absent" in spec:
                source = f"ABSENT — {spec['absent']}"
            elif "path" in spec:
                source = spec["path"]
            else:
                source = spec.get("src", "?")
            print(f"   {name:<22} [{unit:<7}] {source}")
        findings = check(engine)
        for finding in findings:
            print(f"   FINDING: {finding}", file=sys.stderr)
        bad += len(findings)
        print(f"   -> {'OK' if not findings else f'{len(findings)} finding(s)'}")
    print("validator green" if not bad else f"validator RED ({bad} finding(s))")
    return 0 if not bad else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
