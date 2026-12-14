# Installing and running

The short version is in the [README](../README.md#quick-start). This page has every route: one command, from source,
Docker, Windows (native or WSL2), Mac, prebuilt engines, and how to check an install.

Every route installs the default 27B model unless you name another: `./install.sh --model 9b` in a clone,
`OPENSET_LLM_MODEL=9b` in front of the one-line install, or `openset-llm install --model 9b` afterwards
([which models](models.md)). The sizes and memory figures on this page are the 27B's. The Docker image was tried with
the default model only.

## On your machine

**Which path will I get?** (Linux or WSL; no clone needed)

```sh
f=$(grep -m1 '^flags' /proc/cpuinfo); case "$f" in *avx512vbmi*avx512_vnni*|*avx512_vnni*avx512vbmi*) echo "fast path";; *avx512_vnni*) echo "partial fast path (AVX-512 without VBMI)";; *avx2*) echo "256-bit kernels (AVX2)";; *) echo "generic fallback: slow";; esac
```

Inside a clone, `./install.sh --check` says the same and checks your RAM.

**Linux (native build, fastest).** Needs 8 GB RAM, ~15 GB free disk while installing, and git. `install.sh` installs
cmake/ninja/compiler through apt when it can.

```sh
git clone https://github.com/opensetlabs/openset-llm && cd openset-llm && ./install.sh && ./serve
```

**Docker** (portable build: picks the best kernel for whatever CPU it lands on). Give Docker at least 8 GB of memory.

```sh
git clone https://github.com/opensetlabs/openset-llm && cd openset-llm && docker build -t openset-llm .
docker run --rm -p 127.0.0.1:8080:8080 -v openset-llm-models:/data/models openset-llm   # no authentication: this machine only
```

The first `docker run` downloads the model (~7.3 GB) into the `openset-llm-models` volume; later runs start in ~40 s.

From release 0.3.4 on, each release also publishes this image, so you can skip the clone and the build:

```sh
docker run --rm -p 127.0.0.1:8080:8080 -v openset-llm-models:/data/models ghcr.io/opensetlabs/openset-llm
```

**Windows (native).** No WSL: the same engine and kernels, built for Windows, with PowerShell scripts in place of the
bash ones. In PowerShell:

```powershell
irm https://raw.githubusercontent.com/siddharth-ghatti/openset-llm/main/get.ps1 | iex
openset-llm
```

Requirements, building from source and what is not measured there yet: [windows.md](windows.md).

**Windows (WSL2).** WSL2 gets half of your RAM by default, so on a 16 GB PC raise it first. In PowerShell:

```powershell
wsl --install -d Ubuntu-24.04
notepad "$env:USERPROFILE\.wslconfig"     # add the two lines below, save, then run: wsl --shutdown
```

```ini
[wsl2]
memory=10GB
```

Then, in the Ubuntu shell, run the Linux one-liner above. Clone into your Linux home (`~`), not `/mnt/c`: reading the
model through `/mnt/c` is much slower. Most laptop CPUs (Intel 12th gen and newer) have no AVX-512 and get the 256-bit kernels.

<a name="mac"></a>**Mac (Apple Silicon).** Needs an M1 or newer, 16 GB of memory and ~15 GB free disk while installing. The one-line
install fetches the engine already built (one build for every Apple Silicon chip), so it needs no compiler:

```sh
curl -fsSL https://raw.githubusercontent.com/siddharth-ghatti/openset-llm/main/get.sh | bash
```

To build it on your Mac instead (tuned to its chip), you need the Xcode Command Line Tools (`xcode-select --install`;
they include git and the compiler). Without cmake installed, `install.sh` fetches it into a private Python
environment. The macOS `bash` is fine.

```sh
git clone https://github.com/opensetlabs/openset-llm && cd openset-llm && ./install.sh && ./serve
```

On a Mac the model runs on the GPU through Metal, not on the x86 kernels. `install.sh` builds the same fork and
patches with Metal on, and `serve` puts every layer on the GPU and drafts 2 tokens ahead. Checking those drafts goes
through a multi-token Metal kernel for the ternary weights (patch 0012), so speculation pays off there too.

| M2, 16 GB, 27B model (12 prompts × 128 tokens, greedy, 2026-11-28) | decode tok/s, median [min–max] |
|---|---|
| `./serve` (speculation, 2 tokens ahead) | 10.37 [7.52–11.04]: 1.48× plain decoding, per-prompt median |
| `./serve --spec-depth 3` | 8.72 [5.27–9.63] |
| `./serve --no-spec` (plain decoding) | 6.83 [6.51–7.13] |

Prompts are read at 30–35 tok/s. Resume works the same way as on Linux: on an agent-style loop over a ~1,950-token
prompt, later steps read 16–20 tokens and took 4–5 s instead of 51 s.

Why 16 GB: macOS lets the GPU keep only part of memory resident (12 GB of 16 on our M2, and so roughly 5 GB on an 8 GB
Mac), and a 27B model alone is 6.2 GB, so `install.sh` refuses smaller Macs for the 27B models. The smaller models
(`--model 9b`, `4b`, `2b`) are held to their usual memory floors on a Mac, but they are untested there.
`--kv8`, `--kv6`, `--kv5`, `--fl128` and `--multi` are features of the CPU engine and are refused on a Mac; for an
int8 attention cache there, pass Metal's own: `./serve -- -ctk q8_0 -ctv q8_0` (not measured). Intel Macs are not
supported.

**CPU mode on a Mac (opt-in, experimental).** `./serve --cpu` keeps the GPU out of it and runs the ternary weights on
the CPU with a NEON kernel. It is about half the speed of the default on the M2: 5.43 tok/s with speculation (median
of 6 prompts) against 10.37 on Metal, and 3.93 against 6.83 for plain decoding. It holds a 6.3 GiB repacked copy of
the weights in RAM. `--multi`, `--kv8` / `--kv6` / `--kv5` and `--fl128` are refused there too. Details, measurements
and limits: [mac-cpu-mode.md](mac-cpu-mode.md).

**Test it** (any of the above):

```sh
curl http://127.0.0.1:8080/v1/chat/completions -H 'Content-Type: application/json' \
  -d '{"messages":[{"role":"user","content":"Write a haiku about cache misses."}]}'
```

Or check the health endpoint, the model list and one reply in one go: `bash scripts/smoke-test.sh`.
To keep the server running in the background as a systemd service, see [docs/deployment.md](deployment.md).

## In the cloud

- **Any Linux VM or container host** with 8 vCPU / 8 GB: the Linux recipe or the Docker image above (AVX-512 for the
  speeds on this page; AVX2-only hosts such as AMD Zen 2 / Zen 3 instances run on the 256-bit kernels).
- **Prebuilt binaries:** `./install.sh --prebuilt` fetches the engine attached to the latest release instead of
  building it (x86-64 Linux with glibc 2.35 or newer, such as Ubuntu 22.04 or Debian 12; no compiler needed). It
  checks the download against the release's `SHA256SUMS` and refuses an engine built from other patches or kernels
  than your checkout, so use it on a checkout of the latest release tag. Releases from 0.3.3 on carry one.
  `./install.sh --bin-url <tarball>` does the same with a tarball of your own (made by `scripts/package.sh`).
  A tarball runs on the Linux distribution it was built on or a newer one, so build it on the oldest one you want to
  support; `install.sh` checks that it starts before it downloads the model.

