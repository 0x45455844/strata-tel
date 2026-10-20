# strata-tel

The Strata + pi toolchain for Apple silicon Macs: a local
[Qwen3.8-Flash-Next](https://huggingface.co/Qwen/Qwen3.8-Flash-Next) MoE
server (24,576 experts, top-10 per token) on Strata's Metal engine, managed
by three small scripts and wired into `pi`.

Runs on:

- **Apple silicon (M1 or newer), macOS 15+** (the engine keeps its buffers
  resident through a residency set, a macOS 15 feature).
- **Enough unified memory for the pack** it maps — or it streams the
  experts from the internal SSD instead (it decides by itself; see below).
- The engine is **built from source on the Mac** (~7–15 min); there is no
  prebuilt binary.

Measured on an **M5 Max, 128 GB** (from Strata's `docs/MAC.md`):

| Pack | GPU-mapped file | On 128 GB | Decode (MTP on) |
| --- | --- | --- | --- |
| Q2_0 | 37.6 GB | resident | ~119 / 108 tok/s |
| IQ3_XXS | 47.0 GB | resident | ~109 / 97 tok/s |
| IQ3_S (default from 96 GB) | 54.8 GB | resident | ~94–102 tok/s |
| **UD-Q4_K_XL (recommended from 128 GB)** | 82.6 GB | **resident** | **~75–95 tok/s** |
| UD-Q5_K_XL / UD-Q6_K_XL | 103.9 / 114.8 GB | streamed from the SSD | ~47–51 tok/s (`--spec 3`) |

Prompt reads run ~1,000–1,300 tok/s (warm file cache; the first prompt after
boot is ~3× slower while macOS warms it).

Each pack also has its **n-gram table** (28.8 GB beside the Q4 pack, 54.4 GB
inside the Q6 file): the model's second file, read a few rows per token over
the OS file cache. It is required, not a knob. Budget disk for it.

## Install

```sh
git clone <this repo> ~/.tools/strata-tel && cd ~/.tools/strata-tel
./setup.sh                       # links the scripts into ~/.local/bin, then
                                 # asks about the one-time engine install
./setup.sh INSTALL=1             # ...and runs it (model download + build +
                                 # first start; tens of GB, ~15 min build)
```

The one-time engine install (what `INSTALL=1` runs, or run by hand):

```sh
git clone https://github.com/Niko1221/Strata ~/.tools/strata
cd ~/.tools/strata
./setup.sh --yes --model UD-Q4_K_XL --context 65536 --port 8080 --vision yes --no-browser
```

Strata's setup builds the engine, downloads the model + n-gram table,
repacks, writes `strata-<tag>.json` + `run-<tag>.sh`, and starts the server.
Disk budget: ~120 GB (Q4) to ~300 GB (Q6). Another model or new settings
later: `./setup.sh --setup --model <PACK>` inside `~/.tools/strata`.
`setup.sh` is idempotent, and it **links** the scripts rather than copying
them: after a `git pull` the new versions are already on PATH, so re-run it
only to add a script, to repair a link, or to set up the engine.

## Daily use

```sh
strata-up                # start the server if needed, wire pi to it, exec pi
CTX=256k strata-up       # serve a 256k window (and tell pi it is 256k)
THINKING=high strata-up  # more thinking budget
strata-ctl status        # is the server up? (default port 8080)
strata-ctl stop          # graceful stop: SIGINT -> TERM -> KILL
strata-ctl restart       # stop + up
strata-ctl logs          # tail the serve log
strata-ctl key           # print the per-port API key
strata-tel               # live dashboard: state, GPU working set, disk MB/s,
                         # conversation cache, tok/s sparklines
strata-tel --once        # single snapshot
strata-tel --prometheus  # raw /metrics/prometheus
strata-prune             # report the setup build inputs nothing reads (dry run)
strata-prune --yes       # remove them: ~62 GiB on a UD-Q4_K_XL install
```

`splash` keeps port 8100; Strata defaults to 8080 — they run side by side.
The first `up` after boot is slow (the engine maps the pack and macOS warms
the file cache: minutes, the Mac feels sluggish — expected). `strata-ctl up`
waits up to 15 minutes. The server outlives the terminal that started it —
manage it with `strata-ctl`, not the terminal.

## Tuning (env vars, understood by strata-ctl / passed through strata-up)

| Var | Default here | Meaning |
| --- | --- | --- |
| `PORT` / `STRATA_PORT` | 8080 | server port |
| `STRATA_HOME` | `~/.tools/strata` | the Strata install |
| `STRATA_MODEL` | single run config | run config tag (`strata-<tag>.json`); needed once two models are installed |
| `STRATA_API_KEY` | per-port key file | the key the server runs with (`strata-ctl key`) |
| `TEMPERATURE` / `TOP_P` / `TOP_K` / `SEED` / `MAX_TOKENS` | engine/Chat defaults | sampling — written by `strata-ctl up` into the server's `strata-<tag>.shared-settings.json` (the server's canonical store, persisted by `POST /settings` too); `status` shows the effective values |
| `REASONING_EFFORT` | engine default | `none` \| `low` \| `medium` \| `high` |
| any `STRATA_*` / `STRATA_METAL_*` | engine default | exported vars ride through to the server (arena size, prompt chunk, spec window, `HC_Q8`, ...) |
| `THINKING` | medium | pi thinking level (strata-up) |
| `PI_PROVIDER_NAME` | Strata | the models.json provider entry (strata-up) |
| `CTX` | the config's `--max-context` | context to serve: `65536` / `128k` / `256k` / `1m`. `strata-ctl up` rewrites the run config with it (plus rope scaling past the trained length) and `strata-up` writes the same number to `models.json` as `contextWindow`. Past the trained window the model loses accuracy — see Gotchas. Because an exported `CTX` is a standing order, `strata-up` only restarts a live server for a `CTX` you actually passed, and never while it is busy |
| `ROPE_SCALING` / `ROPE_SCALE` | auto (`yarn`, `CTX/TRAINED_CTX`) | only meaningful with `CTX` past `TRAINED_CTX` (default 262144, the trained length of the pack). `none`\|`linear`\|`yarn` and a number above 0, or `up` refuses: the engine exits at start on a type it does not know, and reads a non-number as no extension at all |
| `CONV_CACHE_MIB` | 0 (off) | host RAM the engine may park finished conversations in (`--conversation-cache-mib`). `8192` is the documented recommendation; needs `--prompt-cache > 0`, which is the default |
| `CONV_CACHE_SLOTS` / `CONV_CACHE_MIN_FREE_MIB` / `CONV_CACHE_MIN_TOKENS` / `CONV_CACHE_PARK_GAIN` | engine defaults (4 / 2560 / 0 / 0) | the other parking knobs; ignored while `CONV_CACHE_MIB` is off |

**Context** lives in the run config (`--max-context` in
`strata-<tag>.json`'s args), not a flag — so an exported `CTX` used to do
nothing. `CTX=<n> strata-ctl up` now rewrites the config (the first write
leaves a `strata-<tag>.json.pre-ctl.bak`; the plain `.bak` name belongs to
Strata's own save, which overwrites it on every save) and prints what changed;
the rewrite holds a lock and re-reads the config before swapping, so a save
from Strata's own UI is applied on top of rather than overwritten by.
A **live** server keeps the args it started with, so it says "restart to
apply" instead of restarting your model out from under a running session.
`strata-ctl status` shows `ctx` (config vs engine), `rope`, `park` and the
engine's own free-VRAM figure the same way.

The number matters twice: the engine allocates the K/V for it **at start**
(~2.5 GiB per 64k tokens here, fp16 — see Gotchas), and pi sizes its
compaction to the model's `contextWindow` in `models.json`, which defaults to
**128000** when unset. Left alone, a 64k engine had a pi that thought it had
128k (overflow at the server) and a 256k engine had one that compacted at 128k
(half the window unused). So `strata-up` writes the number the engine will
actually serve: the config's after a restart, the **live** one when the server
is busy, when `/status` says nothing (silence is not proof of idle), or when
the config merely drifted (Strata's own `--setup` resets `--max-context`) — a
drifted config alone never restarts a shared engine. It restarts before writing
`models.json`, so a context that will not fit cannot leave a dead port behind a
file advertising it. `CTX=256k strata-up` is the whole change.

## Sampling: where the truth lives

Unlike splash (which has no server-side sampling, so its sampling keys live
in pi's `models.json` and scout copies them at registration), **Strata has
first-class server-side sampling**: the server merges model-card defaults <
the run-config `sampling` block < the shared Chat settings (
`strata-<tag>.shared-settings.json`, settable live via `POST /settings`) <
per-request fields (which win over all). So:

- the everyday values live **on the server**, written by `strata-ctl up` from
  the same env vars splash-up uses — one owner per value;
- `strata-up` writes **no `samplingParams`** into `models.json`; if a
  per-client override is ever wanted, that is the place (the scout carries
  declared sampling into the live registration, where it wins per request).

## Layout & state

| Path | What |
| --- | --- |
| `~/Library/Logs/strata/serve-<port>.log` | server output |
| `~/Library/Logs/strata/serve-<port>.pid` | pid, written by `up`, removed by `stop` |
| `~/Library/Application Support/Strata/api-keys/<port>` | per-port API key (generated once, `strata-ctl key`) |
| `~/.pi/agent/models.json` | the `Strata` provider entry + API key, maintained by `strata-up` (first edit keeps a `.bak`) |
| `~/.tools/strata/` | the Strata install (engine, venv, model files, `strata-<tag>.json`, `run-<tag>.sh`, `strata-<tag>.shared-settings.json`) |

`status`/`stop` do not trust the pid file alone: the port listener is the
ground truth, so an orphaned server from a crashed terminal is still
manageable.

## Gotchas

- **Context is allocated at start.** Raising `CTX` costs a restart, and the
  K/V is fp16 on Metal: **~2.5 GiB per 64k tokens**, reserved before the first
  token (measured here from the engine's own `vram_free_mib`: 21322 MiB free at
  `--max-context 65536` against 13435 at `262144`, so ~41 MiB per 1024 tokens).
  `--kv int8|q4_0|k8v4` and `--kv-grow` do **not** help here — those Metal
  kernels are stubs and elastic K/V needs CUDA VMM — so the window is bounded
  by RAM, not by a flag. **262144 is ~10.3 GiB**, 1m ~41 GiB. `strata-ctl
  status` prints the live `vram` figure; trust it over the estimate `up` prints.
- **Past the trained window the model gets worse**, not just slower. The pack
  is trained to 262144; `CTX` above it gets rope scaling automatically
  (`ROPE_SCALING=yarn`, `ROPE_SCALE=CTX/262144` rounded up to 0.01, both
  overridable) which buys length, not accuracy. `TRAINED_CTX=<n> strata-ctl up`
  changes that assumption for a different pack. A rope arg already in the
  config that is not a type or not a number above 0 is refused on every `up`:
  the engine either exits at start (so the server never comes back) or reads it
  as 0 and runs the long window on the trained angles, silently.
- **A busy server is not restarted for a context.** The port is shared, so
  `strata-up` only restarts for a `CTX` you passed, only while `/status`
  reports nothing in flight, and not at all if `/status` cannot be read; on any
  of those it sizes pi to the live context and the config waits for
  `strata-ctl restart`. A different **model** is a hard mismatch and does
  restart, mid-turn if it has to (with a warning first).
- **One request at a time** on the Mac build (`--parallel` is not ported);
  clients queue. pi's background delegates will queue behind each other —
  don't fan out parallel calls against it.
- **Streaming packs need the model on the internal SSD** (external disks are
  untested and likely much slower).
- If a model **repack is still running** when `up` starts, the engine refuses
  to start (it froze a 128 GB Mac twice) and `strata-ctl up` says so in the
  failure output; wait, or really start it with
  `STRATA_METAL_IGNORE_REPACK=1 strata-ctl up`.
- Model files are 37–188 GB per pack; don't install into a small volume
  (`.git` + venv + build + model + n-gram ≈ 120 GB for Q4).
- No GPU temp/power in `strata-tel`: on macOS those need root
  (`powermetrics`); the engine's own figures are in its log.

## Repo contents

- `setup.sh` — one-shot install / update (scripts, optional engine install)
  for a fresh Mac
- `strata-ctl` — server control: up / status / stop / restart / logs / key
- `strata-up` — the everyday launcher: models.json + server + `exec pi`
- `strata-tel` — live /metrics dashboard (Apple hardware, conversation
  cache, sparklines)
- `strata-prune` — drop the files setup downloaded and the engine never
  opens (the repacked shards, the draft's BF16 tensors). Dry run unless
  `--yes`; writes `models/RESTORE.md` with the pinned URLs and hashes.
