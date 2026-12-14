# Changelog

All notable changes to openset-llm. Dates are YYYY-MM-DD.

## 0.3.9 (2026-12-14)

Macs with Apple Silicon: the model runs on the GPU through Metal, with speculative decoding on. Native Windows:
the same engine and kernels, with PowerShell scripts and a one-line install.

Added

- Native Windows on x86-64 (no WSL): `irm .../get.ps1 | iex`, then `openset-llm`. `install.ps1`, `serve.ps1` and
  `start.ps1` are the Windows counterparts of `install.sh`, `serve` and `start` (run them as `.\install`,
  `.\serve`, `.\start`), with the same options, models, checks and defaults; `tests/test_serve_parity.py` and
  `tests/test_install_ps1.py` hold each pair to the same result. The engine is built with clang (llvm-mingw), which
  a source build downloads; MSVC is not supported. Built and run by CI on Windows Server runners; **speed is not
  measured on Windows yet**, and `--multi` is refused there until its output has been checked. Details:
  [docs/windows.md](docs/windows.md).
- `kernels/ptq1-os.h`: the mutex, aligned memory and clock the kernels use, for every OS. On Windows aligned memory
  comes from `_aligned_malloc` and goes back through `_aligned_free`, and the mutex is an `SRWLOCK` (the fork declares
  its own pthread types there). No change to what any kernel computes.
- On Windows the model file's pages leave the working set once the weights are repacked (`kernels/ptq1-drop.h`,
  `GGML_PTQ1_DROP=0` turns it off), as `madvise` does on Linux.
- Patch 0013: on Windows, resume fingerprints the engine binary (`GetModuleFileNameW`) and keys saved states by the
  kernel-mode environment variables, as on Linux.
- `tools/cpuflags.c`: prints the CPU's features under the names Linux uses; the Windows scripts read it where the
  bash ones read `/proc/cpuinfo`.
- Prebuilt engines for macOS (Apple Silicon) and Windows (x86-64) on every release, next to the Linux one, and
  `get.sh` installs on a Mac. `./install.sh --portable` on a Mac builds one engine for every Apple Silicon chip.
- `--engine-only` for `install.sh` and `install.ps1`: build or fetch the engine and stop (what the release build runs).
- CI on macOS and Windows runners, and an `engines` workflow that builds the engine with the installer on both,
  installs the 2B model and talks to the server.

Changed

- The one-line installers, `--prebuilt` and `openset-llm update` use the repository named by `OPENSET_LLM_REPO`
  (default: this fork).
- The GGML_PTQ1_THP huge-page modes are Linux only (they always were; the code is now compiled there only).

- macOS on Apple Silicon (16 GB or more): `./install.sh` builds the fork and patches with Metal, `./serve` puts every
  layer on the GPU and drafts 2 tokens ahead, and `./start` opens the chat page with `open`. Measured on an M2 /
  16 GB: 10.37 tok/s with speculation, 6.83 tok/s plain decoding (1.48× per-prompt median, 12 prompts). Intel Macs,
  and Macs under 16 GB are refused with a reason; `--kv8` / `--kv6` /
  `--kv5`, `--fl128` and `--multi` are CPU-engine features and are refused on a Mac.
  Measured with the default 27B model only; the 16 GB floor applies to the 27B models, and the smaller models
  (`--model 9b`, `4b`, `2b`) are untested on a Mac.
- Patch 0012: the fork's multi-column Metal kernel for the ternary weights, which checks speculative drafts, picks
  its rows per SIMD group by column count (4–7 % faster 2- and 3-token checks on an M2). It is used only when
  `GGML_METAL_PTQ1_MULTICOL=1`, which `serve` sets on a Mac: without it a 2-token check runs at 2.94 tok/s on an M2
  instead of 10.9, and speculation is slower than plain decoding.
- Patch 0011: on macOS, resume fingerprints the engine binary through `_NSGetExecutablePath`, so a rebuilt engine
  does not load prefix states an older one wrote.
- `tests/test_macos_paths.py`: the Mac branches of `install.sh --check` and `serve`, run on Linux CI with a fake
  `uname` and `sysctl`.
- `./serve --cpu` on a Mac (opt-in, experimental): runs on the CPU with a new NEON kernel for the ternary weights
  (`kernels/ptq1-neon.inc`, 2-bit panels, `SDOT`, bit-exact against a scalar reference in `tests/kernel_neon.c`)
  instead of the GPU. About half the speed of Metal on an M2: 5.43 tok/s with speculation 2 ahead (median of 6
  prompts) against 10.37, and 3.93 against 6.83 plain; about 1.4× the fork's own CPU kernel. `--multi`, `--kv8` /
  `--kv6` / `--kv5` and `--fl128` are refused. The kernel is on by default on macOS only; on ARM Linux it is built but off
  (`GGML_PTQ1_NEON=1`), because it is not measured there. See `docs/mac-cpu-mode.md`.

Changed

- `install.sh`, `serve`, `start` and `bench/quick.sh` run under the bash 3.2 that macOS ships (no `;;&`; empty arrays
  are safe under `set -u`).
- `bench/quick.sh` reports the chip, cores and memory on a Mac.
- `kernels/ptq1-avx2.inc`: the scheduler (`ptq1a_mul_mat`) moved out of the AVX2 block so the NEON kernel shares it;
  the x86 kernels are unchanged.
- `kernels/ptq1-drop.h`: on macOS the source pages of a repacked weight are deactivated (never discarded), so the
  GGUF copy and the repacked copy do not both stay in RAM. Linux is unchanged.
- New patches, so the next `./install.sh` rebuilds the engine once. On Linux the engine behaves as before: both
  patches only change macOS and Metal code.

Fixed

- `bench/quick.sh` read the server mode from the last `(` of the "serving on" line, so `resume: on (shared prefix)`
  came out as `shared prefix)`.

## 0.3.8 (2026-12-09)

More models: four more of PrismML's ternary Bonsai models install with one flag, next to the default 27B. The
engine is unchanged, and the default model's replies and speed are unchanged.

Added

- `./install.sh --model ID` (also `OPENSET_LLM_MODEL=ID`, and with the one-line install
  `curl ... | OPENSET_LLM_MODEL=ID bash` or `openset-llm install --model ID`). The ids: `27b` (Ternary-Bonsai-2-27B,
  still the default), `27b-2.5` (Ternary-Bonsai-2.5-27B), `9b`, `4b` and `2b` (Ternary-Bonsai-2-9B, -4B, -2B).
  Measured speed, memory and answer quality of each are in [docs/models.md](docs/models.md).
- Every model has its own folder, so installing one never removes another. `./serve` starts the model installed last
  with `--model`; `./serve --model ID`, `./start --model ID` and `OPENSET_LLM_MODEL` choose another installed one
  for a run. A download that fails leaves the model in use untouched.
- The new models are downloaded from a pinned Hugging Face revision and checked against a SHA-256.
- `serve`: its start-up line names the model. The small models keep speculative decoding on at long context on an
  8 GB machine, where a 27B model switches to plain decoding above 4k.
- One-line install: `openset-llm install --model ID` adds a model, and `openset-llm check --model ID` checks this
  machine for it. Asking for a model from a release
  that cannot install one (0.3.7 and earlier) is refused with a message, not answered with the 27B.
- `bench/quick.sh --model ID --ctx N`.
- README rewritten around a model table and quick starts; the long sections moved to `docs/` unchanged:
  [benchmarks](docs/benchmarks.md), [CPUs](docs/cpus.md), [install](docs/install.md), [tuning](docs/tuning.md),
  and new pages for [models](docs/models.md) and [integrations](docs/integrations.md).

Thank you to @Adamtech2024, who proposed the 9B model as an install option and found the files it is built from
(#174, #175), and to @kamikazem for asking for Bonsai 2.5 (#187).

## 0.3.7 (2026-12-09)

Thirteen fixes from contributors. Speed, the engine and the model file are unchanged.

Fixed

- `openset-llm update`: an update that fails while it is being put in place now keeps the previous install, and an
  install directory with an apostrophe in its path works (#169, fixes #164).
- Installer: a run whose engine is already built no longer asks for a compiler (#193, fixes #192).
- `serve`: `--kv5` and `--kv6` are accepted only on CPUs with AVX-512 VNNI. Before, the engine aborted there at the
  first request (#179, fixes #178).
- `serve`: a `--port` above 65535 is refused. Before, it was accepted and the server listened on another port (#183).
- `serve`: the URLs printed for an IPv6 `--host` are in the bracketed form a browser and `curl` accept (#182).
- `start`: `--help` anywhere before `--` prints the help and never starts an install (#181).
- Smoke test: the completion is timed only where `date` supports `%N` (#180).
- `bench/quick.sh`: stops with a message when its server never becomes ready (#184), and checks its numeric options
  before starting anything (#186).
- Benchmark harness: identity fractions count only rows present in both builds (#194, fixes #188); long-context recall
  is counted out of the keys asked for (#191); only the first repetition's replies are graded (#189); a `--shard`
  outside `0 <= k < n` is refused (#190). The published scores are unchanged.

Thank you to @Afloat16 for the update fix, to @SuperMarioYL for the installer and `--kv5` / `--kv6` fixes, to
@Iyanuoluwa007 for the `serve`, `start`, smoke-test and benchmark fixes, and to @wangkangmao for the identity-fraction
fix.

## 0.3.6 (2026-12-02)

Fixes from contributors. Speed and the model file are unchanged.

Fixed

- Installer: when the model is already at `models/model.gguf`, the free-disk check asks only for the room the engine
  needs (2 GB), not for the download as well. Before, a prepared model on a small disk was refused (#159).
- Engine: the attention kernel reads its settings once, safely across threads. Before, workers that used it for the
  first time at the same moment raced on them (#163, fixes #162). Answers and speed are unchanged.

Thank you to @SuperMarioYL for the installer fix and to @Afloat16 for the engine fix.

## 0.3.5 (2026-11-30)

Fixes from contributors. Speed, the engine and the model file are unchanged.

Fixed

- Installer: a model download that is not a model file (a sign-in or error page sent by a proxy, mirror or captive
  network) is now refused with a clear message, not installed as the model (#147, fixes #146).
- `openset-llm update` now updates an install in a custom directory (`OPENSET_LLM_APP`, `OPENSET_LLM_BIN_DIR`) in
  place. Before, it installed into the default directory (#157, fixes #151). If you installed into a custom
  directory before this release, run the install command once more with your two variables.
- Benchmark harness: a reply that contains only the function body is now graded, not discarded by the sanitized
  grade (#155, fixes #154). The published scores are unchanged.
- Benchmark harness: the grader no longer keeps a program's whole error output in memory (#153, fixes #152).
- Benchmark harness: a failed write of a logprob result no longer leaves an incomplete file that every retry skips
  (#149, fixes #148).

Thank you to @SuperMarioYL for the installer fix and to @Afloat16 for the launcher and benchmark fixes.

## 0.3.4 (2026-11-27)

Install with one command, and a container image on every release. Speed and the model file are unchanged.

Added

- One-command install: `curl -fsSL https://raw.githubusercontent.com/opensetlabs/openset-llm/main/get.sh | bash`.
  No clone and no compiler: it installs the latest release with its prebuilt engine and adds an `openset-llm`
  command (`openset-llm`, `openset-llm serve`, `check`, `version`, `update`). A failed install leaves the previous
  version in place (#141).
- Container image on every release: publishing a release builds the Dockerfile and pushes
  `ghcr.io/opensetlabs/openset-llm:<tag>` and `:latest` (#141).

Fixed

- Benchmark harness: when an arm's launcher exits after a failed request, its server children are now stopped before
  the replacement starts, so two servers no longer overlap or outlive the run (#139, fixes #138).

Thank you to @Afloat16 for the benchmark fix.

## 0.3.3 (2026-11-27)

Install without a compiler: releases now carry a prebuilt engine.

Added

- Prebuilt engine on every release: publishing a release now builds the portable x86-64 engine and attaches
  `openset-llm-linux-x86_64.tar.gz` and `SHA256SUMS` to it. `./install.sh --prebuilt` installs it without a compiler:
  it verifies the checksum and refuses an engine built from other patches or kernels than the checkout. Builds on
  the packaging workflow contributed in #22.
- `docs`: the README and CONTRIBUTING point to the smoke test, the deployment guide and how to run the tests (#136).

Changed

- `install.sh` changed, so the next `./install.sh` rebuilds the engine once.

Thank you to @cioffivictor for the packaging workflow.

## 0.3.2 (2026-11-27)

A small bug-fix release. Speed and the model file are unchanged.

Fixed

- Model grafting: a failed graft no longer truncates an existing output model; the new file is written beside it and
  published with one rename (#91).
- Benchmark grader (`bench/evaluate.py`): binary output from a generated program no longer aborts the batch (#128),
  and backticks inside a fenced Python reply are kept (#129).
- Long-context benchmark (`bench/ctxrun.py`): each job stops its own server process group on every exit, and no longer
  kills other `llama-server` processes on the machine (#133).

Added

- `docs/deployment.md`: giving WSL2 enough memory, and running `./serve` as a systemd user service (#9).

Changed

- The README no longer links to a repository that is not public yet (#132).

Thank you to @Afloat16 and @PhilJHolland for these.

## 0.3.1 (2026-11-27)

A bug-fix release: 20 fixes from the community, no change in speed or in the model file.

Fixed

- Engine: the attention fast path frees its per-thread workspaces when worker threads exit (#100) and keeps
  split-mode scratch inside each graph's own workspace (#103); adaptive speculation depth is bounded before it
  indexes its tables (#117).
- Resume from disk: saved prefix states are invalidated when the model file is replaced (#101), are not used or
  written while a LoRA adapter is active (#116), and a failed save no longer leaves a temporary file behind (#119).
- Model grafting (`scripts/graft_mtp.py`): metadata types and string bytes are kept as they are (#90), big-endian
  files keep their byte order (#102), and an incompatible MTP sidecar is rejected before any output is written (#118).
- `install.sh`: the check for numpy and pyyaml now looks the same way the graft runs, so modules installed with
  `pip install --user` get a venv instead of a failed graft (#78); a native build is staged before it replaces a
  working engine (#109); a cached engine is rebuilt when `install.sh` or `patches/apply.sh` change (#110).
- `./serve` rejects `--ctx`, `--multi`, `--threads`, `--port` and `--spec-depth` values outside the 32-bit range
  the server accepts (#108).
- Benchmark tools: owned server processes are stopped on every exit path (#84, #85); failed or incomplete response
  streams are reported as failures (#86) and left out of identity comparisons (#111); multi-stream ratios are
  compared within one CPU class (#87); a failed phase in `bench/jobs.sh` stays resumable (#106); `main`-guard
  examples inside Python strings are preserved (#107).

Added

- `scripts/smoke-test.sh`, a three-check smoke test for a running server (#24), a `.gitattributes` that keeps LF line endings (#20),
  and a dependabot config for GitHub Actions (#33).

Thank you to @Afloat16, @Johnbjoseph-cybersec, @stevenmessinger, @shivanipoddariiith and @kcalvinaIvin for these
changes.

## 0.3.0 (2026-11-27)

Added

- 256-bit kernels for the ternary weights on CPUs without AVX-512 (AVX2, and AVX-VNNI where the CPU has it): Intel
  Core, 12th gen and newer included, and AMD Zen 1 to 3. `./install.sh` and `--portable` builds pick them by
  themselves; before, these CPUs ran the fork's own kernel. Measured on Ice Lake server VMs with AVX-512 disabled:
  plain decoding 6.1–7.7 tok/s, 3.5× the old path and 0.7× of the AVX-512 path; prompt reading
  6.7× the old path. Speculation stays off by default on these CPUs (it speeds up code and JSON and slows down prose);
  `./serve --spec` turns it on and drafts 2 tokens ahead there. AVX-512 machines are unchanged. See "CPUs without AVX-512" in the README.
- `scripts/verify-dispatch.sh` checks the 256-bit kernels too (alone, inside the AVX-512 build, and in the build for
  AVX-512 CPUs without VNNI); `tests/` gained a kernel test against a scalar reference.

Fixed

- In 0.2.0 and earlier, a `--portable` build could not start on a CPU without AVX-512; the Docker image and
  `--bin-url` binaries are made from that build. Fixed in this release. Found and checked under emulated Haswell and
  Alder Lake CPUs.

Thank you to everyone who told us openset-llm was slow on laptops and desktops without AVX-512. This change is for you.

## 0.2.0 (2026-11-26)

Added

- `./serve --multi N`: a system prompt the streams share is read once and loaded from disk afterwards (the prefix part
  of agent-loop resume; it was off with `--multi`). Same replies as `--no-resume`, no extra memory. `--multi` now
  writes prefix states to `~/.openset-llm/state` like the single-stream server does. (#17)
- `bench/quick.sh`: a 3-minute speed check that prints a block to paste into a "Measurement on my machine" issue. (#7)
- `docker-compose.yml`: `docker compose up` builds the image, keeps the model in a named volume and waits on
  `/health`. (#8)
- `./install.sh --check` is mentioned in the quick start. (#6)
- Unit tests for the installer, `serve`, `start`, the model graft and the benchmark harness (`tests/`,
  `bench/test_*.py`), run by CI.

Fixed: engine and install

- A prefix state file that was cut short on disk (for example by a full disk) made the server abort when a request
  tried to load it. Such a file is now detected, removed and written again. (#17)
- `patches/apply.sh` reported success and carried on after a patch failed to apply. It now stops at the first
  failure. (#36)
- `install.sh --bin-url`: a broken or unusable prebuilt archive no longer replaces a working engine; the new binaries
  are unpacked and checked in a staging folder first. (#72)
- `install.sh`: a download from a mirror that ignores resume requests restarts from the beginning. (#74)
- `install.sh`: checks for git before downloading weights when the speculation head has to be attached (#58), clears
  the plain-model marker after the head is attached (#60), and skips the Python setup when the model is already
  there (#62).
- `scripts/graft_mtp.py`: refuses an output path that is one of its inputs (#68) and keeps the tensor alignment the
  model file declares (#70).
- `./serve`: numbers with leading zeros (`--ctx 08192`) are read as decimal. (#64)
- `./start`: honours `--host` when it waits for the server and opens the page, and does not open a page with
  `--no-webui`. (#66)

Fixed: benchmark harness (no published number changes)

- `bench/quick.sh` exits with an error, and without a report, when a measurement fails. (#54)
- `bench/bench2.py`, `bench/multi.py`: memory samplers stop on every exit path (#38, #56); a failed stream is
  reported; `--rounds` above 3 keeps four prompts per round (#44); an interrupted last result line is repaired on
  resume (#52).
- `bench/rrun.py`: starts and stops only its own server (#46) and fails when the server never becomes ready (#48).
- `bench/evaluate.py`: keeps decorators when grading code (#40) and stops child processes of a timed-out
  program (#50).
- `bench/analyze.py`: load-only probes are listed separately from throughput rows. (#42)

Thanks to Afloat16 for #36–#74, revaldianggara for #6 and recranvvi5c for #8.

## 0.1.0 (2026-11-25)

First public release.

- A 27B LLM (Qwen3.8-27B as PrismML's ternary Bonsai-2-27B) at 17–20 tokens per second on a CPU-only machine with
  8 cores and 8 GB of RAM: new AVX-512 kernels for the ternary weights, speculative decoding with the model's own
  multi-token-prediction head, a fused attention kernel, several requests in one pass (`--multi`), agent-loop resume.
- One-command install and start (`./start`), a chat page, an OpenAI-compatible server (`./serve`), a Dockerfile, and
  the benchmark harness behind every number in the README (`bench/`).
- `./serve --kv6` and `--kv5` (experimental): 6- and 5-bit attention caches. On an 8 GB machine speculation stays on
  to 12k / 16k context and plain decoding reaches 32k / 64k. Not exact; needs AVX-512; see the README's memory section.
- `./serve` refuses two cache flags together and contexts that cannot fit with `--kv6` / `--kv5` under 12 GB.
- LoRA adapters load through `./serve -- --lora <file>` (documented with measured cost; #1, #2).

Known limits: Linux x86-64 only; the fast path needs AVX-512 VNNI + VBMI; one model; measured on cloud VMs
(Intel Ice Lake, AMD Zen 4 / Zen 5). See the README's Limits section.
