# Native Windows

openset-llm runs on Windows without WSL: the same engine, the same kernels, the same OpenAI-compatible server and
chat page. This page says how to install it, what is different from Linux, and what has not been measured yet.

## Install

64-bit Windows 10 (version 1803) or 11 on an Intel or AMD CPU. In PowerShell:

```powershell
irm https://raw.githubusercontent.com/siddharth-ghatti/openset-llm/main/get.ps1 | iex
openset-llm
```

That downloads the scripts of the latest release and the engine already built for it (checksum verified), downloads
the model, and adds an `openset-llm` command (`start`, `serve`, `check`, `install --model 9b`, `update`, as on Linux).
Nothing needs administrator rights. You can read the script first: [get.ps1](../get.ps1).

| | |
|---|---|
| Scripts | `%LOCALAPPDATA%\openset-llm\app` |
| Command | `%LOCALAPPDATA%\openset-llm\bin\openset-llm.cmd` (added to your PATH) |
| Engine and models | `%USERPROFILE%\.openset-llm` (`OPENSET_LLM_HOME` moves it) |

**Python.** The default 27B model, the 9B and the 4B need Python 3 once, to attach the speculation head to the model
file. If you have none: `winget install Python.Python.3.12`, or pick a model that needs none:

```powershell
$env:OPENSET_LLM_MODEL = '27b-2.5'    # the head is already in the file; or '2b'
irm https://raw.githubusercontent.com/siddharth-ghatti/openset-llm/main/get.ps1 | iex
```

## From source

```powershell
git clone https://github.com/siddharth-ghatti/openset-llm; cd openset-llm
.\install --check          # CPU path and RAM, before any download
.\install                  # builds the engine for this CPU, downloads and prepares the model
.\serve                    # chat at http://127.0.0.1:8080, API at /v1
```

`.\start` does all of it and opens the chat page. `.\install`, `.\serve` and `.\start` are small `.cmd` files
that run the PowerShell scripts of the same name with your arguments exactly as typed, so the options are the ones
in the [README](../README.md) and `--` still separates llama-server's own flags: `.\serve --ctx 8192 -- -ctk q8_0`.

A source build needs Git and CMake (`winget install Git.Git Kitware.CMake`). The compiler is clang from
[llvm-mingw](https://github.com/mstorsjo/llvm-mingw): `install` downloads a pinned release of it (190 MB, checksum
verified) into `%USERPROFILE%\.openset-llm\toolchain`, unless clang for MinGW is already on your PATH or
`OPENSET_LLM_MINGW` names its folder. **MSVC is not supported**: the kernels use GCC-style builtins, and under MSVC the
AVX2 kernel compiles out without an error, leaving a slow build that looks fine.

## What is the same, and what is not

The same as on Linux: the AVX-512 and 256-bit AVX2 kernels, speculative decoding and its defaults per CPU, the
attention caches (`--kv8`, `--kv6`, `--kv5`), resume, every model, and the `--portable` build that carries every
kernel set and picks one when it starts.

Different on Windows:

- **`--multi` is refused.** Several streams in one pass compile, but their output has not been compared with the
  Linux engine yet. `OPENSET_LLM_ALLOW_MULTI=1` tries it anyway.
- **No huge pages.** `GGML_PTQ1_THP` is a Linux mechanism and is ignored.
- **Threads.** `serve` uses every logical processor, as on Linux. On Intel chips with performance and efficiency
  cores that may not be the fastest count; try `--threads` with the number of performance cores.
- **No container image.** The Docker image is Linux.

## What is not measured

- **Speed.** No tokens-per-second figure in this repository was measured on Windows. The kernels are the same code,
  so the Linux figures for your CPU class are the expectation, not a measurement. To measure your machine, start the
  server and read `timings.predicted_per_second` in a reply, with and without the kernels:

  ```powershell
  .\serve --no-spec                                  # in one window
  $env:GGML_PTQ1_FAST = '0'; .\serve --no-spec       # then the fork's own kernel, to compare
  ```

  If the two are equally fast, the fast kernel is not the one running: please open an issue with the output of
  `%USERPROFILE%\.openset-llm\bin\cpuflags.exe`.
- **AVX-512 on Windows.** Those kernels are compiled for Windows and selected by the same rules, but have only run
  where a CI machine happened to have the instructions.
- **Windows on ARM** is not supported.

What CI does check, on Windows Server 2025 runners, on every change to the engine: the installer builds the engine
with the downloaded compiler; the 256-bit kernels match a scalar reference bit for bit (`tests/kernel_avx2.c`); the
server loads the 2B model and answers, with the kernels on and off; the packed engine installs and starts from its
archive.

## Troubleshooting

- **"running scripts is disabled on this system".** Start the scripts through their `.cmd` files (`.\serve`, not
  `.\serve.ps1`): they pass the execution policy for that one run only.
- **SmartScreen or antivirus holds the engine.** The binaries are not code-signed. Building from source avoids the
  download.
- **`could not replace the engine`.** A server is still running; stop it and run the install again.
- **A flag after `--` is rejected when you call `serve.ps1` directly from PowerShell.** PowerShell removes `--`
  before the script sees it. Use `.\serve` (the `.cmd`).
