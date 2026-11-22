<!-- budget: ≤ 300 lines / 20 KB — read whole by whoever sets up or catches up a Mac.
     At 300 / 18.9 KB → ok (at the line cap: what is added here is taken here).
     Check: ~/.pi/scripts/doc-budget -->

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
strata-ctl key --list    # every key file and which provider references it
strata-tel               # live dashboard: state, GPU working set, disk MB/s,
                         # conversation cache, tok/s sparklines
strata-tel --once        # single snapshot
strata-tel --prometheus  # raw /metrics/prometheus
strata-prune             # report the setup build inputs nothing reads (dry run)
strata-prune --yes       # remove them: ~62 GiB on a UD-Q4_K_XL install
```

## Two models, one at a time

Each installed model is one run config: `~/.tools/strata/strata-<tag>.json`. With
one config there is nothing to choose; with two or more, `strata-up` asks:

```text
strata-up: which model for port 8080?
  1) unsloth-ud-q4_k_xl         qwen3.8-flash-next-unsloth-ud-q4_k_xl  ctx 262144   <- live on :8080
  2) huihui-ud-q4_k_xl          qwen3.8-flash-next-huihui-ud-q4_k_xl  ctx 262144
strata-up: choice [1], or paste a config tag:
```

- **The default is whatever the port already serves**, so choosing it asks
  nothing of the running engine. Picking the other one does: one engine, one
  model, and a cold load takes minutes. (A server that went cold while the Mac
  slept is still restarted — that is `strata-ctl warm`'s call, not the choice.)
- **Off a terminal there is no question.** `strata-up` reads `/v1/models` and
  launches the config that answers — which is what a scout, a script or a pipe
  wants: land on what is up rather than guess. A server that is up but still
  loading is waited for (`STRATA_UP_WAIT`, default 180 s). Nothing live and
  nothing named? It stops and lists the tags instead of picking one for you.
- **One provider, one model.** The `Strata` entry in `models.json` is rewritten
  to hold exactly the model this launch chose, so pi has no second entry to
  switch to mid-session and no stale id to trip over. The entry it writes is the
  **loopback** one on the port: a declared entry pointing at another machine is
  left alone and this port gets an entry beside it. A model change is a new
  `strata-up`, never a `/model`.
- **Rehearse it without touching anything:** `STRATA_UP_DRY=1 strata-up` makes
  the choice, prints it, and stops before the server or `models.json`.

A second model installed from another repository (the abliterated pack) keeps
its own data folder and its own scripts — see `~/Weights/strata-huihui/README.md`
(`pull-abliterated.sh`, `install-abliterated.sh`). Point `strata-prune` at that
folder (`strata-prune --data-dir ~/Weights/strata-huihui`) and it reads its
`SOURCE` file, so the `RESTORE.md` names the bytes that are really there.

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
| `STRATA_MODEL` | single run config | run config tag (`strata-<tag>.json`). Unset with one config: that one. Unset with several: asked on a terminal, and off a terminal the model the port reports is adopted (see *Two models, one at a time*) |
| `STRATA_API_KEY` | per-port key file | the key the server runs with (`strata-ctl key`) |
| `TEMPERATURE` / `TOP_P` / `TOP_K` / `SEED` / `MAX_TOKENS` | engine/Chat defaults | sampling — written by `strata-ctl up` into the server's `strata-<tag>.shared-settings.json` (the server's canonical store, persisted by `POST /settings` too); `status` shows the effective values |
| `REASONING_EFFORT` | engine default | `none` \| `low` \| `medium` \| `high` |
| any `STRATA_*` / `STRATA_METAL_*` | engine default | exported vars ride through to the server (arena size, prompt chunk, spec window, `HC_Q8`, ...) |
| `THINKING` | medium | pi thinking level (strata-up) |
| `PI_PROVIDER_NAME` | Strata | the models.json provider entry (strata-up) |
| `STRATA_UP_DRY` | off | set: make the model choice, print it, stop before the server and models.json (strata-up) |
| `STRATA_UP_WAIT` | 180 | seconds a non-terminal `strata-up` waits for a server that is up but still loading to report its model id |
| `CTX` | the config's `--max-context` | context to serve: `65536` / `128k` / `256k` / `1m`. `strata-ctl up` rewrites the run config with it (plus rope scaling past the trained length, **which the Metal engine ignores**); `strata-up` writes no window into `models.json` — pi reads it off the live
server (see below). Past the trained window the model loses accuracy — see Gotchas. Because an exported `CTX` is a standing order, `strata-up` only restarts a live server for a `CTX` you actually passed, and never while it is busy |
| `ROPE_SCALING` / `ROPE_SCALE` | auto (`yarn`, `CTX/TRAINED_CTX`) | only meaningful with `CTX` past `TRAINED_CTX` (default 262144, the trained length of the pack). `none`\|`linear`\|`yarn` and a number above 0, or `up` refuses: the engine exits at start on a type it does not know, and reads a non-number as no extension at all. **The Metal engine ignores both** — it logs the scaling and reads an unscaled table of its own, so past the trained length the angles are raw extrapolation (see Gotchas) |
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
compaction to the model's window. That window is **probed, not declared**: the
scout dials Strata on every startup (`/v1/status`, `/v1/models` `meta.n_ctx`),
so `strata-up` writes no `contextWindow` into the row — a hand-echoed copy of a
dial goes stale in silence, and pi would compact on a number the engine stopped
serving. What `CTX` decides here is whether the **server** has to change:
`strata-up` restarts a live engine for a `CTX` you passed, never for a config
that merely drifted (Strata's own `--setup` resets `--max-context`), and it
restarts before writing `models.json`, so a context that will not fit cannot
leave a dead port behind. `CTX=256k strata-up` is the whole change.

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
| `~/Library/Logs/strata/build-<ts>.log` | `strata-update.sh`'s engine + encoder compile log |
| `~/Library/Application Support/Strata/api-keys/<name>` | per-port API key (generated once, `strata-ctl key`). A name is `<port>` or `<box>-<port>`, never `/`; `key --list` censuses the store against models.json |
| `~/.pi/agent/models.json` | the `Strata` provider entry + API key, maintained by `strata-up` (first edit keeps a `.bak`) |
| `~/.tools/strata/` | the Strata install. Since Strata 0.2.16 the **Terminal** lives in `terminal/` (its `.venv`, `serve/`, and the `strata-<tag>.json` / `strata-<tag>.shared-settings.json` files) and the **engine's sources and build folders** in `engine/` (`engine/build-metal/strata`, `engine/build-vision/bin/strata-vision`). Before 0.2.16 all of it sat at the root; `strata-ctl install-dir` answers which. |
| `~/Weights/strata/` | the first model's data folder (packs, repacks, MTP, GGUF shards) |
| `~/Weights/strata-<other>/` | a second model's data folder, with `SOURCE` (where its files came from) and `STATUS`/`PULLED_OK` while it is being pulled |

Nothing of ours lives in `~/Tmp`: logs go beside the serve log in
`~/Library/Logs/strata`, the key in `~/Library/Application Support/Strata`, and
the scripts in this repo (linked, not copied). The old update flow kept a
hand-built command file holding the API key in `~/Tmp`; `strata-ctl up` is the
launcher and `strata-ctl key` owns the secret, so there is nothing to capture.

`status`/`stop` do not trust the pid file alone: the port listener is the
ground truth, so an orphaned server from a crashed terminal is still
manageable.

## Catching up with upstream

Upstream (`Niko1221/Strata`) moves daily; our fork is `0x45455844/strata` and
our patches are exactly `git log upstream/main..next` (the engine disk I/O
telemetry, the fork notes, two `.gitignore` locks). Two steps, because the
engine that answers this session is the one being replaced:

1. **Merge, while the engine runs** — in a throwaway worktree, so the live tree
   is never touched: `git worktree add -b catchup/<ver> ~/.tools/strata-catchup
   next`, `git merge upstream/main`, resolve, run the tests, commit. Expect the
   tree to move under you (0.2.16 moved `serve/` to `terminal/serve/` and the
   engine to `engine/`), which shows up as modify/delete conflicts on our
   patched files: re-apply the patch at the new path, or drop it if upstream
   deleted the file for good.
2. **Cut over, with nothing running** — `strata-ctl stop`, quit pi, then
   `strata-update.sh --ref catchup/<ver>`. It tags the tree it leaves, builds
   `terminal/.venv` and both engines, moves the run configs into `terminal/`
   with their internal paths re-written, smokes `--version` against the version
   `engine/CMakeLists.txt` declares, and starts the server. It leaves `next` on
   the merged branch, so the next catch-up seeds from the tree you now run, and
   it refuses a target at or behind the live tree (`--rollback` is the way back).

The old tree's `.venv` and `build-metal/` are left in place, so
`strata-update.sh --rollback` is a checkout and a start, not a rebuild.

## Gotchas

- **Context is allocated at start.** Raising `CTX` costs a restart, and the
  K/V is fp16 on Metal: **~2.5 GiB per 64k tokens**, reserved before the first
  token (measured here from the engine's own `vram_free_mib`: 21322 MiB free at
  `--max-context 65536` against 13435 at `262144`, so ~41 MiB per 1024 tokens).
  `--kv int8|q4_0|k8v4` and `--kv-grow` do **not** help here — those Metal
  kernels are stubs and elastic K/V needs CUDA VMM — so the window is bounded
  by RAM, not by a flag. **262144 is ~10.3 GiB**, 1m ~41 GiB. `strata-ctl
  status` prints the live `vram` figure; trust it over the estimate `up` prints.
- **Past the trained window the model gets worse**, not just slower — and on a
  Mac, worse than the rope args imply. The pack is trained to 262144 and `CTX`
  above it writes rope scaling into the config (`ROPE_SCALING=yarn`,
  `ROPE_SCALE=CTX/262144` rounded up to 0.01, both overridable), **but the
  Metal engine ignores it**: engine 0.1.45-metal parses `--rope-scaling` and
  `--rope-scale`, prints `rope scaling yarn, factor 2`, and the decode window
  builds its own cos/sin table from the raw frequency base instead
  (`metal/src/engine/window.cpp:489`, with the `rope_table_set()` hook an empty
  stub at `setup_host.cpp:152`). So past 262144 the window runs the trained
  angles as **raw extrapolation** — long-range recall falls off, not just
  speed — where even a working YaRN would only have bought length, not
  accuracy. `strata-ctl` says so on `up` and in `status`; the fix is upstream.
  **262144 is the ceiling to plan around.** `TRAINED_CTX=<n> strata-ctl up`
  changes that assumption for a different pack. A rope arg already in the
  config that is not a type or not a number above 0 is refused on every `up`:
  the engine either exits at start (so the server never comes back) or reads it
  as 0 and runs the long window on the trained angles, silently.
- **A busy server is not restarted for a context.** The port is shared, so
  `strata-up` only restarts for a `CTX` you passed, only while `/status`
  reports nothing in flight, and not at all if `/status` cannot be read; on any
  of those pi runs on the live context and the config waits for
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
- `strata-ctl` — server control: up / status / stop / restart / logs / key /
  `install-dir` (where the server runs from and the configs live)
- `strata-up` — the everyday launcher: models.json + server + `exec pi`
- `strata-tel` — live /metrics dashboard (Apple hardware, conversation
  cache, sparklines)
- `strata-build` — compile the Metal engine and the image encoder through
  upstream's own Mac builder (`engine/metal/setup_mac.py`), skipping either
  whose `BUILD.json` stamp already matches the source
- `strata-update.sh` — the cutover: check out a newer ref, build the venv and
  the engines, move and re-path the run configs, smoke the binaries, serve
  again (`--dry-run` prints the plan, `--rollback` goes back)
- `strata-prune` — drop the files setup downloaded and the engine never
  opens (the repacked shards, the draft's BF16 tensors). Dry run unless
  `--yes`; writes `models/RESTORE.md` with the pinned URLs and hashes.
- `tests/` — the gates. `tests/models-json-writer.sh` runs the `strata-up`
  models.json writer against fixtures: no engine, no box state.
