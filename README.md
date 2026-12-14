<h1 align="center">openset-llm</h1>

<p align="center"><b>Fast LLM inference on the hardware you already own. No GPU. 8 GB of RAM, or less.</b></p>

<p align="center">A 27B model at 17–20 tokens per second and a 9B model at 41–44, on a CPU-only machine with 8 cores and 8 GB of RAM.<br>That is 3 to 4 times the next-fastest engine we tested on the same box.</p>

<p align="center">
  <a href="#quick-start">Quick start</a> ·
  <a href="#pick-your-model">Models</a> ·
  <a href="#use-it-from">Use it from</a> ·
  <a href="#benchmarks">Benchmarks</a> ·
  <a href="#documentation">Docs</a> ·
  <a href="#community">Community</a> ·
  <a href="CHANGELOG.md">Changelog</a>
</p>

<p align="center">
  <a href="https://github.com/opensetlabs/openset-llm/releases/latest"><img alt="Latest release" src="https://img.shields.io/github/v/release/opensetlabs/openset-llm?label=release&color=brightgreen"></a>
  <a href="https://github.com/opensetlabs/openset-llm/stargazers"><img alt="GitHub stars" src="https://img.shields.io/github/stars/opensetlabs/openset-llm?style=flat&color=yellow"></a>
  <a href="https://github.com/opensetlabs/openset-llm/network/members"><img alt="GitHub forks" src="https://img.shields.io/github/forks/opensetlabs/openset-llm?style=flat&color=blue"></a>
  <a href="https://github.com/opensetlabs/openset-llm/graphs/contributors"><img alt="Contributors" src="https://img.shields.io/github/contributors/opensetlabs/openset-llm?color=blueviolet"></a>
  <a href="LICENSE"><img alt="Licence: MIT" src="https://img.shields.io/badge/licence-MIT-blue"></a>
  <img alt="Platform: Linux and Windows on x86-64, AVX-512 or AVX2; macOS on Apple Silicon" src="https://img.shields.io/badge/platform-Linux%20%C2%B7%20Windows%20x86--64%20(AVX--512%20or%20AVX2)%20%C2%B7%20macOS%20Apple%20Silicon-lightgrey">
  <img alt="API: OpenAI-compatible" src="https://img.shields.io/badge/API-OpenAI--compatible-brightgreen">
  <img alt="GPU: none" src="https://img.shields.io/badge/GPU-none-black">
</p>

<p align="center">
  <img src="docs/race.gif" width="820" alt="Three engines answering the same prompt side by side on one 8 vCPU / 8 GB machine; this engine finishes first.">
</p>

```sh
curl -fsSL https://raw.githubusercontent.com/siddharth-ghatti/openset-llm/main/get.sh | bash
openset-llm
```

<p align="center"><sub>Linux (or WSL2) on an x86-64 CPU with AVX-512 (fastest) or AVX2, or a Mac with Apple Silicon and 16 GB (<a href="docs/install.md#mac">Mac</a>). No clone and no compiler: it installs the engine already built, downloads the model, then opens a chat page. The default is the 27B model (8 GB of RAM); <a href="#pick-your-model">smaller ones</a> run in less. On Windows, natively, in PowerShell: <code>irm https://raw.githubusercontent.com/siddharth-ghatti/openset-llm/main/get.ps1 | iex</code> (<a href="docs/windows.md">Windows</a>).</sub></p>

| **17–20 tok/s** | **41–44 tok/s** | **4.2–4.3× / 3.1×** | **8 GB, no GPU** |
|---|---|---|---|
| 27B model, 8 vCPU / 8 GB Ice Lake Xeon | 9B model, 8 vCPU / 8 GB, new in 0.3.8 | vs ik_llama.cpp, same file and CPU: 27B / 9B | a usual 4-bit 27B file is 16–19 GB |

Where each number comes from, and how to measure your own machine: [Benchmarks](#benchmarks).

## What's new in 0.3.8

- **More models, one flag.** `--model 9b`, `4b`, `2b` and `27b-2.5` install next to the default 27B. Each keeps
  its own folder, so switching is instant and a failed download never costs you the model you had.
- **A 9B model at 41–44 tokens per second** on 8 cores, in 2.5 GB of memory: the fast tier for agents and
  extraction, and the first model here that fits inside a 4 GB memory limit.
- **Long context without the trade-off on small models:** on 8 GB the 9B keeps speculative decoding on up to
  32k tokens of context.
- `openset-llm install --model <id>` adds a model to a one-line install, and `openset-llm update` keeps the
  models you have.

Since launch (0.3.0 to 0.3.7): a one-command install with a prebuilt engine and `openset-llm update`, a container
image on every release, 256-bit kernels for CPUs without AVX-512 (3.5× the old path there), and dozens of fixes
from the community. [Release notes](https://github.com/opensetlabs/openset-llm/releases) · [Changelog](CHANGELOG.md)

## Pick your model

Every model is one of PrismML's ternary Bonsai models, run on this engine's kernels and served through the same
OpenAI-compatible API. Speeds are for one user on an 8 vCPU / 8 GB cloud machine, default settings, measured on
2026-12-09 ([method and every row](docs/models.md)).

| `--model` | Model | Download | RAM | Tokens per second | Coding pass@1 · GSM8K-40 | Pick it for |
|---|---|---|---|---|---|---|
| **`27b`** (default) | Bonsai 2 27B | 7.3 GB | 8 GB | **17–20** | 83.1 % · 39 / 40 | the best answers: chat, code, analysis |
| **`9b`** | Bonsai 2 9B | 4.7 GB | 4 GB | **41–44** | 72.5 % · 36 / 40 | agents, extraction, long documents; machines with less than 8 GB |
| `4b` | Bonsai 2 4B | 2.2 GB | 4 GB | 56–65 | 63.8 % · 37 / 40 | simple, high-volume work |
| `2b` | Bonsai 2 2B | 0.4 GB | 2 GB | 74–106 | 42.5 % · 31 / 40 | the smallest machines; routing, labelling |
| `27b-2.5` | Bonsai 2.5 27B | 6.2 GB | 8 GB | same as `27b` | 84.4 % · 38 / 40 | PrismML's newer 27B: level with `27b` on our tests, [two caveats](docs/models.md#quality) |

Each range is measured on 8 vCPU / 8 GB cloud machines, CPU only.
The `2b` model has no draft head, so it runs plain decoding. RAM floors below 8 GB were checked with a memory limit
on an 8 GB box, not on a small machine.

Not sure? Start with the default. Short on memory, or want speed for agents and extraction: `9b`. The quality you
give up is stated in [docs/models.md](docs/models.md#quality), not hidden.

## Quick start

**One command, no clone and no compiler** (x86-64 Linux or WSL2 with glibc 2.35 or newer: Ubuntu 22.04, Debian 12
and later; or macOS on Apple Silicon). You can read the script first: [get.sh](get.sh).

```sh
# the 27B model (default): ~7.3 GB download, needs 8 GB of RAM
curl -fsSL https://raw.githubusercontent.com/siddharth-ghatti/openset-llm/main/get.sh | bash

# or the 9B model: ~4.7 GB download, needs 4 GB of RAM
curl -fsSL https://raw.githubusercontent.com/siddharth-ghatti/openset-llm/main/get.sh | OPENSET_LLM_MODEL=9b bash

openset-llm          # opens a chat page at http://127.0.0.1:8080
```

**Windows, natively** (64-bit Windows 10 or 11 on an Intel or AMD CPU; no WSL). In PowerShell; you can read the
script first: [get.ps1](get.ps1). What works and what is not measured yet: [docs/windows.md](docs/windows.md).

```powershell
irm https://raw.githubusercontent.com/siddharth-ghatti/openset-llm/main/get.ps1 | iex
openset-llm
```

Add another model later, and choose per run:

```sh
openset-llm install --model 4b     # downloads it and makes it the default
openset-llm serve --model 27b      # one run on another installed model
openset-llm check                  # which kernels this CPU gets, and whether the RAM is enough
openset-llm update                 # move to the next release; models are kept
```

**From source** (older systems, or a build tuned to your CPU). Needs git, cmake and a C++ compiler; on Ubuntu or
Debian: `sudo apt install -y build-essential cmake git`.

```sh
git clone https://github.com/opensetlabs/openset-llm && cd openset-llm
./install.sh --check          # optional: CPU path and RAM, before any download
./install.sh --model 9b       # or just ./install.sh for the 27B model
./serve                       # chat at http://127.0.0.1:8080, API at /v1
```

`./start` does all of it in one go and opens the chat page. Docker, Windows (WSL2), cloud VMs and prebuilt
binaries: [docs/install.md](docs/install.md). Running it as a service: [docs/deployment.md](docs/deployment.md).

<p align="center"><img src="docs/chat-page.png" width="640" alt="The chat page"></p>

The chat page is experimental, and its very first reply takes several seconds to begin.

## Use it from

The server speaks the OpenAI API at `http://127.0.0.1:8080/v1`, so the clients and agents you already use work
unchanged. Every snippet below was run against this release ([what was run](docs/integrations.md)).

**curl**

```sh
curl http://127.0.0.1:8080/v1/chat/completions -H 'Content-Type: application/json' \
  -d '{"messages":[{"role":"user","content":"Write a haiku about cache misses."}]}'
```

**OpenAI SDK** (streaming and tool calls work the same way: [examples](docs/integrations.md#openai-python-sdk))

```python
from openai import OpenAI   # pip install openai
client = OpenAI(base_url="http://127.0.0.1:8080/v1", api_key="unused")
reply = client.chat.completions.create(model="openset-llm",
    messages=[{"role": "user", "content": "Write a haiku about cache misses."}])
print(reply.choices[0].message.content)
```

**A coding agent** (aider shown; give an agent more context than the default 4k)

```sh
openset-llm serve --no-webui --ctx 16384      # the 9B keeps speculative decoding on at 16k on 8 GB
OPENAI_API_BASE=http://127.0.0.1:8080/v1 OPENAI_API_KEY=unused \
  aider --model openai/openset-llm --edit-format whole --no-show-model-warnings stats.py
```

**Open WebUI**

```sh
OPENAI_API_BASE_URL=http://127.0.0.1:8080/v1 OPENAI_API_KEY=unused ENABLE_OLLAMA_API=False \
  WEBUI_AUTH=False open-webui serve --port 3000
```

Several requests at once: `./serve --multi 4` decodes four streams together, 2.3× the total tokens per second of
one stream on short prompts with the 27B model ([docs/tuning.md](docs/tuning.md)). The server has no
authentication: keep it on `127.0.0.1` unless something in front of it adds one.

## Benchmarks

All numbers are for one user on an 8 vCPU / 8 GB cloud machine with no GPU, every engine in its fastest setting,
same prompts, thinking off, ratios paired per prompt on the same box. Cloud hosts differ, so the absolute speed
moves with the box; the ratios do not.

**The 27B model: 17–20 tok/s, 4.2–4.3× ik_llama.cpp and 5.9–6.1× PrismML's llama.cpp fork** on the same model file
(24 prompts × 256 tokens on each of 2 boxes, run twice on different boxes, 2026-11-11 and 2026-11-12).

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/speed-dark.svg">
  <img src="docs/speed.svg" width="860" alt="Bar chart of generation speed with the 27B model on an 8 vCPU / 8 GB Ice Lake box: this engine 17 to 19.7 tokens per second, this engine with plain decoding 9 to 10, ik_llama.cpp 4 to 4.6, PrismML's llama.cpp fork 2.7 to 3.2.">
</picture>

**The 9B model: 41–44 tok/s, 3.1× ik_llama.cpp on the same file and 3.1–3.3× mainline llama.cpp** running the stock
4-bit build of the same base model with its own speculative decoding (5.2–5.3× without it). 24 prompts × 256 tokens
on each of 2 boxes, 2026-12-09.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/speed-9b-dark.svg">
  <img src="docs/speed-9b.svg" width="860" alt="Bar chart of generation speed with the 9B model on 8 vCPU / 8 GB machines: this engine 41 to 44 tokens per second, this engine with plain decoding 25 to 29, llama.cpp with the 4-bit build and its speculative decoding 12 to 14, ik_llama.cpp 13 to 14, llama.cpp with the 4-bit build and plain decoding 8.">
</picture>

| | 27B | 9B |
|---|---|---|
| openset-llm `./serve`, decode tok/s | **17.0–19.7** | **40.7–43.8** |
| openset-llm `./serve --no-spec` | 9.0–10.0 | 24.7–29.5 |
| ik_llama.cpp `-rtr`, same model file | 4.0–4.6; this engine is **4.2–4.3×** faster | 13.0–14.0; **3.1×** |
| another engine | PrismML's fork, same file: 2.7–3.2; **5.9–6.1×** | llama.cpp v1.1.0, 4-bit build of the same base model, with its speculation: 12.3–14.3; **3.1–3.3×** |
| server memory at the default 4k context | 7.2 GiB | 2.5 GiB |
| GSM8K-40 · coding pass@1 (160 problems) | 39 / 40 · 83.1 % | 36 / 40 · 72.5 % |

- **Every model that ships**, with its speed on two kinds of host, memory, long context and quality:
  [docs/models.md](docs/models.md).

  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/models-dark.svg">
    <img src="docs/models.svg" width="860" alt="Bar chart of generation speed by model on 8 vCPU / 8 GB machines: 27B 15 to 18 tokens per second, Bonsai 2.5 27B 16 to 19, 9B 41 to 44, 4B 56 to 65, 2B 74 to 106.">
  </picture>

- **The quality you give up with a smaller model is measured, not hidden:** on the 160 coding problems the 9B solves
  116 and the 27B 133 (p = 0.005). The speed-ups themselves cost nothing measurable: with the 27B model, scores with
  and without them are statistically the same ([details](docs/benchmarks.md)).
- **Long context and agent loops** (27B): 5.8× faster agent steps than ik_llama.cpp at 16k context on the 8 GB box
  (55 s against 314 s per step), and resume re-reads 19,101 prompt tokens instead of 96,386 over a recorded
  11-request session. With the 9B model a full 32k prompt still decodes at 16–17 tok/s with speculation on.
- **Other CPUs and other models in the same 8 GB:** AMD Zen 4 and Zen 5, CPUs without AVX-512, mainline llama.cpp
  on the 27B model, and Inkling 2 Mini are on the [benchmark page](docs/benchmarks.md) and the
  [CPU page](docs/cpus.md).

## How it works

An LLM is not a sealed box. It is a stack of parts you can rewrite: matmul kernels, decoding, attention, caches. We
rewired that machinery to change where a model runs: on the ordinary CPUs the world already owns, not only on GPUs.
Search, extraction and agents then run locally with no per-token fee.

openset-llm is a patch set on PrismML's llama.cpp fork (pinned at `e3de715`), applied by `install.sh`:

- **New kernels for the ternary weights**, for generating and for reading prompts: AVX-512, and 256-bit (AVX2 /
  AVX-VNNI) for CPUs without it.
- **Speculative decoding with the model's own multi-token-prediction head:** the engine drafts a few tokens ahead
  and the full model checks every one.
- **A fused attention kernel** that keeps long contexts fast.
- **Several requests in one pass** (`./serve --multi N`); with the default model every stream's output is
  byte-identical to the same request served alone.
- **Agent loops resume:** when a client resends a long prompt with a changed ending, the server continues from where
  the two diverge instead of reading it all again. Replies are byte-identical.

Defaults are the fastest settings. Switches: `--model ID`, `--ctx N`, `--no-spec` (plain decoding), `--multi N`,
`--think`, `--no-resume`, and the experimental compact attention caches `--kv8` / `--kv6` / `--kv5` for longer
context on 8 GB. Memory budget, long context, `--multi` and LoRA adapters: [docs/tuning.md](docs/tuning.md).

## Which CPUs

`./install.sh --check` (or `openset-llm check`) prints the path your machine gets.

| CPU | Path | Status |
|---|---|---|
| Intel Xeon Ice Lake and newer, AMD Zen 4 / Zen 5 (EPYC 9004 / 9005, Ryzen 7000 / 9000) | full fast path (AVX-512 VNNI + VBMI) | measured on Ice Lake, Zen 4 and Zen 5 |
| Intel Xeon Cascade Lake / Cooper Lake | partial fast path (AVX-512 VNNI, no VBMI) | 0.67–0.82× the full path, measured with that build on Ice Lake / Zen 4 boxes |
| Intel Core (12th gen and newer, and older ones without AVX-512), AMD Zen 1 to 3, Skylake-SP / -X | 256-bit kernels (AVX2, AVX-VNNI where present) | measured on Ice Lake server VMs with AVX-512 disabled: 0.7× of the AVX-512 path for the 27B model, 3.5× the fork's own kernel |
| ARM64 Linux | fallback: the fork's kernel | builds; untested |
| Any of the x86-64 rows above, on Windows 10 / 11 | the same kernels as on Linux | built and run by CI on Windows Server; speed not measured yet ([Windows](docs/windows.md)) |
| Apple Silicon (macOS, 16 GB or more) | GPU through Metal, with our multi-token kernel for speculation | 27B model measured on an M2: 10.4 tok/s, 6.8 with plain decoding ([Mac](docs/install.md#mac)) |

The full table, every measurement and the commands for AVX2 machines: [docs/cpus.md](docs/cpus.md).

## Limits

- **Hardware:** the fast path needs x86 with AVX-512 VNNI + VBMI. Measured on Intel Ice Lake, AMD Zen 4 and Zen 5;
  the AVX2 path was measured on Ice Lake server VMs with AVX-512 disabled ([docs/cpus.md](docs/cpus.md)). The 8 vCPU
  of our test boxes behave like 8 physical cores; a typical cloud 8 vCPU (AWS / GCP / Azure) is 4 cores, so expect
  lower absolute speed there.
- **Macs: one chip and one model measured.** Apple Silicon numbers are from an M2 with 16 GB and the default 27B
  model; M1, M3, M4, the Pro, Max and Ultra chips, and the other models are untested there. With speculation on,
  greedy replies matched plain decoding on 8/12 prompts: the GPU's multi-token path rounds slightly differently, so
  near-ties can flip. `./serve --cpu` (a NEON kernel) is slower than Metal and was measured on that M2 only; on ARM
  Linux the kernel is built but off ([docs/mac-cpu-mode.md](docs/mac-cpu-mode.md)).
- **Memory floors are enforced:** the installer stops on a machine below a model's floor (8 GB for the 27B models,
  4 GB for `9b` and `4b`, 2 GB for `2b`), because the system would swap or kill the server.
- **Context is 4,096 tokens by default.** With a 27B model on a machine under 12 GB, `serve` switches to plain
  decoding above 4k (above 8k with `--kv8`, 12k with `--kv6`, 16k with `--kv5`; the compact caches are experimental
  and were measured with the default model on one CPU class). The smaller models keep speculation on
  at any context up to the 32k we measured on 8 GB.
- **Speculation changes a reply only at near-ties:** with the 27B model, greedy replies are byte-identical to plain
  decoding on 17/24 of the benchmark prompts and 75/128 of a broader set; task scores are the same.
- **Speed depends on the text and the machine.** Speculative decoding gains most on text the model finds predictable
  (summaries, rewrites, code edits) and less on short open questions; the numbers here are for the benchmark prompts.
- **Resume keeps prompt states on disk.** To continue agent loops quickly, the server saves up to 8 prefix states
  (about 0.3 GB each with the 27B model) in `~/.openset-llm/state`. Delete that folder to clear them, or run
  `./serve --no-resume`.
- **The models are PrismML's ternary Bonsai models**, with thinking off by default (`./serve --think`). The server
  repacks the weights every time it starts, before it accepts requests (20–45 s for the 27B model on the box we
  measured). How each ternary model compares with its full-precision original is on PrismML's model cards.
- **What was built with the 27B model is only guaranteed there.** A `--multi` stream is byte-identical to the same
  request alone with the default model; with the other models one or two streams in eight differed. The compact
  attention caches, agent-loop resume numbers and LoRA adapters were measured with the default model only
  ([what works with which model](docs/models.md#what-works-with-which-model)).

## Reproduce

Most tables come from `bench/`: box setup, the rival engines built at pinned commits with the flags shown, every arm
interleaved on the same box, and one script that prints the tables. How to run it, and the few inputs we cannot
publish: [bench/README.md](bench/README.md). For your own machine, one command prints a ready-to-paste block in about
five minutes:

```sh
./bench/quick.sh --plain              # the installed default model
./bench/quick.sh --plain --model 9b   # another installed model
```

## Documentation

| | |
|---|---|
| [docs/models.md](docs/models.md) | every model: files, memory, speed, quality, what was not measured |
| [docs/benchmarks.md](docs/benchmarks.md) | the 27B benchmark in full: engines, long context, agent loops, quality |
| [docs/install.md](docs/install.md) | Linux, Docker, Windows (WSL2), Mac, cloud, prebuilt binaries |
| [docs/windows.md](docs/windows.md) | Native Windows: install, build from source, what is and is not measured |
| [docs/mac-cpu-mode.md](docs/mac-cpu-mode.md) | `./serve --cpu` on a Mac: the opt-in NEON CPU mode, its speed and limits |
| [docs/integrations.md](docs/integrations.md) | OpenAI SDK, curl, coding agents, Open WebUI |
| [docs/tuning.md](docs/tuning.md) | memory budget, long context, `--multi`, LoRA adapters |
| [docs/cpus.md](docs/cpus.md) | which CPUs get which kernels, and the AVX2 measurements |
| [docs/deployment.md](docs/deployment.md) | WSL2 memory, systemd service |
| [bench/README.md](bench/README.md) | reproduce the numbers |

## Community

openset-llm is built in the open. The last three releases (0.3.5 to 0.3.7) were all contributors' fixes, and the
9B model in this one started as a community proposal. Thank you.

- **Tell us how fast it is on your CPU.** Run `./bench/quick.sh --plain` and paste the block it prints as a
  ["Measurement on my machine" issue](https://github.com/opensetlabs/openset-llm/issues/new/choose). Laptops,
  desktops and AVX2-only chips are the numbers we lack most.
- **Report a bug** with the output of `./install.sh --check` and the line `./serve` prints at start.
- **Send a patch:** [CONTRIBUTING.md](CONTRIBUTING.md). Security issues: [SECURITY.md](SECURITY.md).
- **Star the repository** if it is useful to you: it is how others find it.

### Roadmap

What is being worked on in the open. No dates: each lands when it is measured and reviewed.

- **Native Windows: measurements on real PCs, and `--multi`** (the port: [docs/windows.md](docs/windows.md); earlier work: [#170](https://github.com/opensetlabs/openset-llm/pull/170), [#161](https://github.com/opensetlabs/openset-llm/pull/161))
- **ARM64 kernels** ([#11](https://github.com/opensetlabs/openset-llm/issues/11))
- **More models** ([#156](https://github.com/opensetlabs/openset-llm/issues/156))
- **Guides for coding agents, gateways and metrics** ([#15](https://github.com/opensetlabs/openset-llm/pull/15), [#28](https://github.com/opensetlabs/openset-llm/pull/28), [#196](https://github.com/opensetlabs/openset-llm/pull/196))
- **Many-core servers and NUMA** ([#23](https://github.com/opensetlabs/openset-llm/issues/23), [#21](https://github.com/opensetlabs/openset-llm/pull/21))
- **Measurements on real AVX2-only laptops and desktops** ([#165](https://github.com/opensetlabs/openset-llm/issues/165), [#160](https://github.com/opensetlabs/openset-llm/issues/160))

## Licence and credits

MIT (see [LICENSE](LICENSE); the ggml authors' copyright is kept). This engine stands on other people's work:
[ggml / llama.cpp](https://github.com/ggml-org/llama.cpp), [PrismML](https://huggingface.co/prism-ml) (the ternary
Bonsai models, the PTQ1_0 format and the fork this is built on), unsloth (the 27B model's MTP head) and the Qwen team
(the base models). Credits and model licences are in [NOTICE](NOTICE). The weights are Apache 2.0 and are
downloaded from Hugging Face, not redistributed here.

<p align="center">
  <a href="https://github.com/opensetlabs"><picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/open-set-labs-dark.svg">
    <img src="docs/open-set-labs.svg" height="44" alt="Open Set Labs">
  </picture></a>
</p>
