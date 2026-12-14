# install.ps1: build (or fetch) the engine and download the model, on Windows (x86-64). Then run .\serve.
# The Windows counterpart of install.sh: the same options, models, checks and folders.
#
#   .\install                    # CPU check, build for this machine, download + prepare the model
#   .\install --portable         # build one binary set for every x86-64 CPU (picks the best kernel at run time)
#   .\install --prebuilt         # fetch the engine built for the latest release instead of building (no compiler
#                                #   needed; checksum verified; must match this checkout's engine sources)
#   .\install --bin-url URL      # fetch a prebuilt archive instead of building
#   .\install --no-mtp           # skip the speculative-decoding head (no Python needed; slower decoding)
#   .\install --check            # only print what this machine will get, then exit
#   .\install --model-only       # keep the engine already installed, just fetch + prepare the model
#   .\install --engine-only      # build or fetch the engine and stop: no model, and no check of this machine's RAM
#   .\install --model ID         # which model to prepare (also OPENSET_LLM_MODEL=ID); .\serve then starts it by default:
#                                #   27b      Ternary Bonsai 2 27B   (the default; 8 GB of RAM, 7.3 GB of download)
#                                #   27b-2.5  Ternary Bonsai 2.5 27B (8 GB of RAM, 6.2 GB of download; no Python needed)
#                                #   9b       Ternary Bonsai 2 9B    (4 GB of RAM, 4.7 GB of download, 2.3 GB kept)
#                                #   4b       Ternary Bonsai 2 4B    (4 GB of RAM, 2.2 GB of download, 1.1 GB kept)
#                                #   2b       Ternary Bonsai 2 2B    (2 GB of RAM, 0.4 GB of download; plain decoding)
#
# Everything goes to %OPENSET_LLM_HOME% (default %USERPROFILE%\.openset-llm). Model weights come from Hugging Face.
# Run it through install.cmd (".\install ..."). Uses curl.exe and tar.exe, which Windows 10 (1803) and newer include.
# Building needs Git and CMake (winget install Git.Git Kitware.CMake); the compiler (llvm-mingw clang) is downloaded
# into %OPENSET_LLM_HOME%\toolchain unless clang for MinGW is already on PATH or OPENSET_LLM_MINGW names its folder.
# The 27b, 9b and 4b models need Python 3 once, to attach the speculation head (winget install Python.Python.3.12).

$ErrorActionPreference = 'Stop'
$Here = Split-Path -Parent $MyInvocation.MyCommand.Path
$Prefix = if ($env:OPENSET_LLM_HOME) { $env:OPENSET_LLM_HOME } else { Join-Path $HOME '.openset-llm' }
$OnWindows = [System.IO.Path]::DirectorySeparatorChar -eq '\'
$Exe = if ($OnWindows) { '.exe' } else { '' }
$HF = if ($env:HF_ENDPOINT) { $env:HF_ENDPOINT } else { 'https://huggingface.co' }
$EngineDiskGb = 2
$Repo = if ($env:OPENSET_LLM_REPO) { $env:OPENSET_LLM_REPO } else { 'siddharth-ghatti/openset-llm' }
$ReleaseUrl = if ($env:OPENSET_LLM_RELEASE_URL) { $env:OPENSET_LLM_RELEASE_URL } else { "https://github.com/$Repo/releases/latest/download" }
$ReleaseArchive = 'openset-llm-windows-x86_64.zip'
# the compiler a source build downloads when none is installed: clang for MinGW (llvm-mingw), pinned and checked
$ToolchainName = 'llvm-mingw-20261202-ucrt-x86_64'
$ToolchainUrl = "https://github.com/mstorsjo/llvm-mingw/releases/download/20261202/$ToolchainName.zip"
$ToolchainSha256 = '89853ceeae5863c9e69b13576d0da910b586aff5b250a3a4c2951cd71b497158'

function Say([string]$Message) { Write-Host "==> $Message" }
function Die([string]$Message) { [Console]::Error.WriteLine("error: $Message"); exit 1 }
function Write-Text([string]$Path, [string]$Text) { [System.IO.File]::WriteAllText($Path, $Text) }   # no BOM, no CRLF
function Read-Line([string]$Path) {
    if (Test-Path -LiteralPath $Path -PathType Leaf) { return ([System.IO.File]::ReadAllText($Path)).Trim() }
    return ''
}
function Sha256([string]$Path) { return (Get-FileHash -Algorithm SHA256 -LiteralPath $Path).Hash.ToLowerInvariant() }
function Find-Tool([string]$Name) {
    $c = Get-Command $Name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($c) { return $c.Source }
    return ''
}
function Quote-Arg([string]$Value) {
    if ($Value -match '[\s"]') { return '"' + ($Value -replace '"', '\"') + '"' }
    return $Value
}
# run a program with its output appended to a log; returns its exit status (no PowerShell stream handling in between)
function Run-Logged([string]$Program, [string[]]$Arguments, [string]$Log) {
    $out = [System.IO.Path]::GetTempFileName(); $err = [System.IO.Path]::GetTempFileName()
    try {
        $p = Start-Process -FilePath $Program -ArgumentList (($Arguments | ForEach-Object { Quote-Arg $_ }) -join ' ') `
            -NoNewWindow -Wait -PassThru -RedirectStandardOutput $out -RedirectStandardError $err
        [System.IO.File]::AppendAllText($Log, [System.IO.File]::ReadAllText($out) + [System.IO.File]::ReadAllText($err))
        return $p.ExitCode
    } finally { Remove-Item -LiteralPath $out, $err -Force -ErrorAction SilentlyContinue }
}
function Show-Tail([string]$Log, [int]$Lines) {
    if (Test-Path -LiteralPath $Log) { Get-Content -LiteralPath $Log -Tail $Lines | ForEach-Object { [Console]::Error.WriteLine($_) } }
}

# the pinned engine sources: one copy, in install.sh
$ForkUrl = ''; $ForkSha = ''
foreach ($line in [System.IO.File]::ReadAllLines((Join-Path $Here 'install.sh'))) {
    if ($line -match '^FORK_URL=(\S+)') { $ForkUrl = $Matches[1] }
    if ($line -match '^FORK_SHA=([0-9a-f]{40})') { $ForkSha = $Matches[1] }
}
if (-not $ForkUrl -or -not $ForkSha) { Die "install.sh next to this script does not name the engine sources (FORK_URL, FORK_SHA)" }

# What the engine is built from: the pinned fork commit, the patches and the kernels (their bytes, in name order).
function Source-Hash([string[]]$Extra) {
    $files = @($Extra) + @((Join-Path $Here 'patches/apply.sh'))
    foreach ($dir in 'patches', 'kernels') {
        $names = @(Get-ChildItem -LiteralPath (Join-Path $Here $dir) -File |
                   Where-Object { $dir -ne 'patches' -or $_.Name -like '*.patch' } | ForEach-Object { $_.Name })
        [Array]::Sort($names, [System.StringComparer]::Ordinal)
        $files += $names | ForEach-Object { Join-Path (Join-Path $Here $dir) $_ }
    }
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        foreach ($f in $files) { $b = [System.IO.File]::ReadAllBytes($f); [void]$sha.TransformBlock($b, 0, $b.Length, $null, 0) }
        [void]$sha.TransformFinalBlock((New-Object byte[] 0), 0, 0)
        return (($sha.Hash | ForEach-Object { $_.ToString('x2') }) -join '').Substring(0, 16)
    } finally { $sha.Dispose() }
}
function Engine-Id { return "$ForkSha windows $(Source-Hash @())" }

# ---------------------------------------------------------------- models (the table of install.sh; tests compare the two)
$Why27 = 'The model alone is ~6 GB resident and the server needs close to 8 GB at its peak; below 8 GB it runs out of memory.'
$Models = [ordered]@{
    '27b' = @{ BaseRepo = 'prism-ml/Ternary-Bonsai-2-27B-gguf'; BaseFile = 'Ternary-Bonsai-2-27B-PTQ1_0.gguf'; BaseRev = 'main'; BaseSha256 = ''
               MtpRepo = 'unsloth/Qwen3.8-27B-GGUF'; MtpFile = 'MTP/mtp-Qwen3.8-27B-Q4_0.gguf'; MtpRev = 'main'; MtpSha256 = ''
               Head = 'graft'; MinRamKb = 7600000; PeakGb = 13; Ram = '8 GB'; Why = $Why27 }
    '27b-2.5' = @{ BaseRepo = 'prism-ml/Ternary-Bonsai-2.5-27B-GGUF'; BaseFile = 'Ternary-Bonsai-2.5-27B-PTQ1_0-mtp.gguf'
                   BaseRev = '28a7093cc25bc151cc2b284c5570f12ce343fdcf'; BaseSha256 = 'e0fc5f3d47b9c926d52677d303b19df356a2376614b3e1cb9973865fc04ca431'
                   MtpRepo = ''; MtpFile = ''; MtpRev = 'main'; MtpSha256 = ''
                   Head = 'infile'; MinRamKb = 7600000; PeakGb = 7; Ram = '8 GB'; Why = $Why27 }
    '9b' = @{ BaseRepo = 'prism-ml/Ternary-Bonsai-2-9B-gguf'; BaseFile = 'Ternary-Bonsai-2-9B-PTQ1_0.gguf'
              BaseRev = '82265ccc78ddaac4700286a35e9badcc32376dd9'; BaseSha256 = '3561df7ac7d26a71ffa991ac2db740b10841c3a350aa2676ccd3ff5d428b4e8b'
              MtpRepo = 'prism-ml/Ternary-Bonsai-2-9B-gguf'; MtpFile = 'Ternary-Bonsai-2-9B-PQ2_0-MTP-Q8_0.gguf'
              MtpRev = '82265ccc78ddaac4700286a35e9badcc32376dd9'; MtpSha256 = 'c79fcdfaf6b7bf47089b50dadcfd11f9ce7d3e96adf3bbefde7912e5ef69e22b'
              Head = 'graft'; MinRamKb = 3500000; PeakGb = 7; Ram = '4 GB'
              Why = 'The server holds about 2.5 GB with this model; it was not tested in less than a 3 GB memory limit.' }
    '4b' = @{ BaseRepo = 'prism-ml/Ternary-Bonsai-2-4B-gguf'; BaseFile = 'Ternary-Bonsai-2-4B-PTQ1_0.gguf'
              BaseRev = '50ebba61be85e5be07e8083db468ace0fc1bac43'; BaseSha256 = '56711263ec9a9ffeaa74a3a0e58dece8127cf9268404746c721113ca76994d60'
              MtpRepo = 'prism-ml/Ternary-Bonsai-2-4B-gguf'; MtpFile = 'Ternary-Bonsai-2-4B-PQ2_0-MTP-Q8_0.gguf'
              MtpRev = '50ebba61be85e5be07e8083db468ace0fc1bac43'; MtpSha256 = '0acf517de1dc3d85c403a60df6b8b07a4878ac174f368d4390be98406a4d6c0d'
              Head = 'graft'; MinRamKb = 3500000; PeakGb = 4; Ram = '4 GB'
              Why = 'The server holds about 1.7 GB with this model; inside a 2 GB memory limit it ran, but slower.' }
    '2b' = @{ BaseRepo = 'prism-ml/Ternary-Bonsai-2-2B-gguf'; BaseFile = 'Ternary-Bonsai-2-2B-PTQ1_0.gguf'
              BaseRev = 'a6032a5089ac27e96be3a80c7b42d1ad0bd89887'; BaseSha256 = '36061ad406df8a4903a6db005be350c50fabfaf717f9ef0acf4b76adcd9929fa'
              MtpRepo = ''; MtpFile = ''; MtpRev = 'main'; MtpSha256 = ''
              Head = 'none'; MinRamKb = 1800000; PeakGb = 1; Ram = '2 GB'
              Why = 'The server holds about 0.6 GB with this model; it was not tested in less than a 2 GB memory limit.' }
}

# ---------------------------------------------------------------- options
$Portable = 0; $BinUrl = if ($env:OPENSET_LLM_BIN_URL) { $env:OPENSET_LLM_BIN_URL } else { '' }
$Mtp = 1; $CheckOnly = 0; $ModelOnly = 0; $EngineOnly = 0; $Prebuilt = 0; $Model = if ($env:OPENSET_LLM_MODEL) { $env:OPENSET_LLM_MODEL } else { '' }
$argv = @($args | ForEach-Object { "$_" })
for ($i = 0; $i -lt $argv.Count; $i++) {
    $a = $argv[$i]
    switch -CaseSensitive ($a) {
        '--portable' { $Portable = 1 }
        '--prebuilt' { $Prebuilt = 1 }
        '--engine-id' { Engine-Id; exit 0 }
        '--models-json' { $Models | ConvertTo-Json -Depth 3; exit 0 }   # for tests: the table above
        '--bin-url' { if ($i + 1 -ge $argv.Count) { [Console]::Error.WriteLine('--bin-url needs a URL'); exit 2 }; $BinUrl = $argv[++$i] }
        '--no-mtp' { $Mtp = 0 }
        '--check' { $CheckOnly = 1 }
        '--model-only' { $ModelOnly = 1 }
        '--engine-only' { $EngineOnly = 1 }
        '--model' {
            if ($i + 1 -ge $argv.Count) { [Console]::Error.WriteLine('--model needs a model id (27b, 27b-2.5, 9b, 4b or 2b)'); exit 2 }
            $Model = $argv[++$i]
        }
        { $_ -like '--model=*' } { $Model = $a.Substring(8) }
        { $_ -ceq '-h' -or $_ -ceq '--help' } {
            $lines = [System.IO.File]::ReadAllLines($MyInvocation.MyCommand.Path)
            for ($n = 0; $n -lt $lines.Count -and $lines[$n].StartsWith('#'); $n++) { $lines[$n] }
            exit 0
        }
        default { [Console]::Error.WriteLine("unknown option: $a"); exit 2 }
    }
}
if ($EngineOnly -eq 1 -and $ModelOnly -eq 1) { Die '--engine-only and --model-only cannot be used together' }
if ($Prebuilt -eq 1) {
    if ($BinUrl) { Die '--prebuilt and --bin-url cannot be used together' }
    if ($Portable -eq 1) { Die '--prebuilt and --portable cannot be used together' }
    $BinUrl = "$ReleaseUrl/$ReleaseArchive"
}

# ---------------------------------------------------------------- model choice
$SetDefault = 1
if (-not $Model) { $SetDefault = 0; $Model = Read-Line (Join-Path $Prefix 'models/default'); if (-not $Model) { $Model = '27b' } }
if (-not $Models.Contains($Model)) { Die "unknown model: $Model (choose 27b, 27b-2.5, 9b, 4b or 2b)" }
$M = $Models[$Model]
$MDir = if ($Model -eq '27b') { Join-Path $Prefix 'models' } else { Join-Path $Prefix "models/$Model" }
$MinDiskGb = $M.PeakGb + $EngineDiskGb

# ---------------------------------------------------------------- CPU check
$Arch = if ($env:PROCESSOR_ARCHITEW6432) { $env:PROCESSOR_ARCHITEW6432 } else { $env:PROCESSOR_ARCHITECTURE }
if ($OnWindows -and $Arch -ne 'AMD64') { Die "Windows on $Arch is not supported: the engine is built for x86-64 (Intel and AMD) only" }
# The CPU's features under their Linux names. Exact once the engine is installed (bin\cpuflags.exe reads CPUID);
# before that Windows itself only says whether AVX2 and AVX-512 are present.
function Cpu-Flags {
    if ($null -ne $env:OPENSET_LLM_CPU_FLAGS) { return @{ Flags = " $($env:OPENSET_LLM_CPU_FLAGS) "; Exact = $true } }
    $probe = Join-Path $Prefix "bin/cpuflags$Exe"
    if (Test-Path -LiteralPath $probe) { return @{ Flags = " $(& $probe) "; Exact = $true } }
    $flags = ' '
    if ($OnWindows) {
        $k = Add-Type -Name Cpu -Namespace OpensetLlm -PassThru -MemberDefinition '[DllImport("kernel32.dll")] public static extern bool IsProcessorFeaturePresent(uint feature);'
        if ($k::IsProcessorFeaturePresent(40)) { $flags += 'avx2 fma f16c ' }   # PF_AVX2_INSTRUCTIONS_AVAILABLE
        if ($k::IsProcessorFeaturePresent(41)) { $flags += 'avx512f ' }         # PF_AVX512F_INSTRUCTIONS_AVAILABLE
    }
    return @{ Flags = $flags; Exact = $false }
}
function Cpu-Path($Cpu) {
    $f = $Cpu.Flags
    $has = { param($n) $f.Contains(" $n ") }
    if (-not $Cpu.Exact) {
        if (& $has 'avx512f') { return 'AVX-512: one of the fast paths (which one is reported once the engine is installed)' }
        if (& $has 'avx2') { return 'AVX2, no AVX-512: the 256-bit kernels' }
        return "no AVX2: the generic kernel. It will run, slowly"
    }
    if ((& $has 'avx512f') -and (& $has 'avx512bw') -and (& $has 'avx512_vnni') -and (& $has 'avx512vbmi')) { return 'AVX-512 VNNI + VBMI: full fast path' }
    if ((& $has 'avx512f') -and (& $has 'avx512bw') -and (& $has 'avx512_vnni')) { return 'AVX-512 VNNI without VBMI: partial fast path (slower than the full one)' }
    if ((& $has 'avx512f') -and (& $has 'avx2') -and (& $has 'fma') -and (& $has 'f16c')) { return 'AVX-512 without VNNI: the 256-bit kernels (not measured on this CPU class)' }
    if ((& $has 'avx2') -and (& $has 'fma') -and (& $has 'f16c') -and (& $has 'avx_vnni')) { return 'AVX2 + AVX-VNNI, no AVX-512: the 256-bit kernels (checked under an emulated CPU of this kind; not measured on one yet)' }
    if ((& $has 'avx2') -and (& $has 'fma') -and (& $has 'f16c')) { return "AVX2, no AVX-512: the 256-bit kernels (0.7x of the AVX-512 path's plain decoding speed on an Ice Lake server with AVX-512 disabled)" }
    if (& $has 'avx2') { return "AVX2 without FMA: the fork's own ternary kernel. It will run, slowly" }
    return 'no AVX2: the generic kernel. It will run, slowly'
}
$CpuName = if ($OnWindows) { "$((Get-CimInstance Win32_Processor | Select-Object -First 1).Name)".Trim() } else { 'x86-64 CPU' }
Say "CPU: $CpuName"
Say "Path: $(Cpu-Path (Cpu-Flags))"

# ---------------------------------------------------------------- RAM / disk check
if ($env:OPENSET_LLM_MEM_KB) { $MemKb = [long]$env:OPENSET_LLM_MEM_KB }
elseif ($OnWindows) { $MemKb = [long]((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1024) }
else { $MemKb = [long]([GC]::GetGCMemoryInfo().TotalAvailableMemoryBytes / 1024) }
Say "RAM: $([long][math]::Floor($MemKb / 1024)) MiB"
Say "Model: $Model"
if ($EngineOnly -eq 0 -and $MemKb -lt $M.MinRamKb) {   # (--engine-only loads no model)
    $small = ''
    if ($M.MinRamKb -gt 3500000 -and $MemKb -ge 3500000) { $small = '9b' }
    elseif ($M.MinRamKb -gt 1800000 -and $MemKb -ge 1800000) { $small = '2b' }
    $hint = if ($small) { "`n       A smaller model runs on this machine: .\install --model $small" } else { '' }
    Die "the $Model model needs a machine with at least $($M.Ram) of RAM (found $([long][math]::Floor($MemKb / 1024)) MiB).`n       $($M.Why)$hint"
}
if ($CheckOnly -eq 1) { exit 0 }
if (-not $OnWindows) { Die 'install.ps1 installs on Windows; on Linux and macOS use ./install.sh' }
foreach ($tool in 'curl.exe', 'tar.exe') {
    if (-not (Find-Tool $tool)) { Die "missing $tool (Windows 10 version 1803 and newer include it)" }
}

$BinDir = Join-Path $Prefix 'bin'
New-Item -ItemType Directory -Force -Path $BinDir, (Join-Path $Prefix 'models') | Out-Null
$drive = New-Object System.IO.DriveInfo ([System.IO.Path]::GetPathRoot((Resolve-Path -LiteralPath $Prefix).Path))
$FreeGb = [long][math]::Floor($drive.AvailableFreeSpace / 1GB)
$HaveBytes = 0   # already-downloaded parts of this model count; another installed model does not
foreach ($part in 'base.gguf', 'base.gguf.part', 'mtp-sidecar.gguf', 'mtp-sidecar.gguf.part') {
    $p = Join-Path $MDir $part
    if (Test-Path -LiteralPath $p) { $HaveBytes += (Get-Item -LiteralPath $p).Length }
}
$ModelFile = Join-Path $MDir 'model.gguf'
$Need = if ($EngineOnly -eq 1 -or (Test-Path -LiteralPath $ModelFile -PathType Leaf)) { $EngineDiskGb } else { $MinDiskGb - [long][math]::Floor($HaveBytes / 1GB) }
if ($Need -lt $EngineDiskGb) { $Need = $EngineDiskGb }
if ($FreeGb -lt $Need) { Die "need ~$Need GB free disk under $Prefix (found $FreeGb GB). Set OPENSET_LLM_HOME to put it elsewhere." }
if ($EngineOnly -eq 0) { New-Item -ItemType Directory -Force -Path $MDir | Out-Null }

# ---------------------------------------------------------------- tools
$Build = if ($BinUrl -or $ModelOnly -eq 1) { 0 } else { 1 }
$Stamp = ''
if ($Build -eq 1) {
    # An engine already built from these sources leaves this run no engine work: decide before asking for a compiler
    $Stamp = "$ForkSha portable=$Portable $(Source-Hash @($MyInvocation.MyCommand.Path))"
    if ((Test-Path -LiteralPath (Join-Path $BinDir 'llama-server.exe')) -and (Read-Line (Join-Path $BinDir '.stamp')) -eq $Stamp) {
        Say 'Engine already built for this source; skipping the build'
        $Build = 0
    }
}
$Graft = if ($EngineOnly -eq 0 -and $Mtp -eq 1 -and $M.Head -eq 'graft' -and -not (Test-Path -LiteralPath $ModelFile -PathType Leaf)) { 1 } else { 0 }

# Python for the graft: a real one (the "python.exe" Windows ships only opens the Store), with numpy and pyyaml,
# found the way the graft runs it (-I: no user site-packages, no PYTHONPATH); else a venv under the prefix.
$Py = @()
function Test-Python([string[]]$Command, [string]$Code) {
    $rest = @(); if ($Command.Count -gt 1) { $rest = $Command[1..($Command.Count - 1)] }
    $rc = Run-Logged $Command[0] ($rest + @('-I', '-c', $Code)) (Join-Path $Prefix 'python.log')
    return $rc -eq 0
}
if ($Graft -eq 1) {
    $base = @()
    foreach ($candidate in @(@('py', '-3'), @('python3'), @('python'))) {
        if ((Find-Tool $candidate[0]) -and (Test-Python $candidate 'import sys; sys.exit(0 if sys.version_info >= (3, 8) else 1)')) { $base = $candidate; break }
    }
    if ($base.Count -eq 0) {
        Die "the $Model model needs Python 3 once, to attach its speculation head, and none was found.`n       Install it (winget install Python.Python.3.12) and run this again, or choose one of:`n         .\install --model 27b-2.5   (the head is already in the model file)`n         .\install --no-mtp          (no head: plain decoding, slower)"
    }
    if (Test-Python $base 'import numpy, yaml') { $Py = $base }
    else {
        Say 'Setting up a Python venv with numpy + pyyaml (to attach the multi-token-prediction head)'
        $venv = Join-Path $Prefix 'venv'
        $log = Join-Path $Prefix 'venv.log'
        $rest = @(); if ($base.Count -gt 1) { $rest = $base[1..($base.Count - 1)] }
        if ((Run-Logged $base[0] ($rest + @('-m', 'venv', $venv)) $log) -ne 0) { Show-Tail $log 10; Die "could not create a Python venv in $venv (log: $log)" }
        $vpy = Join-Path $venv 'Scripts/python.exe'
        if ((Run-Logged $vpy @('-m', 'pip', 'install', '-q', 'numpy', 'pyyaml') $log) -ne 0) { Show-Tail $log 10; Die "could not install numpy + pyyaml (log: $log); or rerun with --no-mtp" }
        $Py = @($vpy)
    }
}

# ---------------------------------------------------------------- engine
$Src = Join-Path $Prefix 'llama.cpp'
$script:BinStage = ''
function Begin-BinUpdate {
    $script:BinStage = Join-Path $Prefix (".bin." + [System.IO.Path]::GetRandomFileName())
    New-Item -ItemType Directory -Force -Path $script:BinStage | Out-Null
}
function Stop-BinUpdate { if ($script:BinStage -and (Test-Path -LiteralPath $script:BinStage)) { Remove-Item -LiteralPath $script:BinStage -Recurse -Force -ErrorAction SilentlyContinue } }
function Test-Engine([string]$Dir, [string]$Log) {
    $saved = $env:PATH; $env:PATH = "$Dir;$env:PATH"
    try { return (Run-Logged (Join-Path $Dir 'llama-server.exe') @('--version') $Log) -eq 0 } finally { $env:PATH = $saved }
}
# the new engine replaces the old one in one rename; if that fails the old one is put back
function Publish-BinUpdate {
    $previous = "$($script:BinStage).previous"
    try { if (Test-Path -LiteralPath $BinDir) { Move-Item -LiteralPath $BinDir -Destination $previous } }
    catch { Stop-BinUpdate; Die "could not replace the engine in $BinDir (is a server still running? stop it and run this again)" }
    try { Move-Item -LiteralPath $script:BinStage -Destination $BinDir }
    catch {
        if (Test-Path -LiteralPath $previous) { Move-Item -LiteralPath $previous -Destination $BinDir }
        Stop-BinUpdate; Die 'could not publish the engine; the previous one was restored'
    }
    if (Test-Path -LiteralPath $previous) { Remove-Item -LiteralPath $previous -Recurse -Force }
    $script:BinStage = ''
}

if ($ModelOnly -eq 1) {
    # nothing to do for the engine
} elseif ($BinUrl) {
    Say "Fetching prebuilt binaries: $BinUrl"
    Begin-BinUpdate
    try {
        $download = Join-Path $script:BinStage '.download'
        & curl.exe -fSL --retry 3 -o $download $BinUrl
        if ($LASTEXITCODE -ne 0) { Die "could not download $BinUrl`n       Run plain .\install to build the engine here instead." }
        if ($Prebuilt -eq 1) {
            # the checksum is checked before anything is unpacked or run
            $sums = Join-Path $script:BinStage '.sums'
            & curl.exe -fsSL --retry 3 -o $sums "$ReleaseUrl/SHA256SUMS"
            if ($LASTEXITCODE -ne 0) { Die "could not download $ReleaseUrl/SHA256SUMS" }
            $want = ''
            foreach ($line in [System.IO.File]::ReadAllLines($sums)) {
                $f = $line.Trim() -split '\s+'
                if ($f.Count -ge 2 -and ($f[1] -eq $ReleaseArchive -or $f[1] -eq "*$ReleaseArchive")) { $want = $f[0].ToLowerInvariant(); break }
            }
            $got = Sha256 $download
            if (-not $want -or $want -ne $got) {
                $expected = if ($want) { $want } else { 'no entry in SHA256SUMS' }
                Die "checksum mismatch for $ReleaseArchive (expected $expected, got $got); nothing was installed"
            }
            Remove-Item -LiteralPath $sums -Force
        }
        & tar.exe -xf $download -C $script:BinStage --strip-components=1
        if ($LASTEXITCODE -ne 0) { Die "could not unpack $BinUrl" }
        Remove-Item -LiteralPath $download -Force
        if ($Prebuilt -eq 1 -and (Read-Line (Join-Path $script:BinStage '.engine-id')) -ne (Engine-Id)) {
            Die "the latest release's engine was built from different engine sources than this checkout (patches or kernels differ).`n       Check out the latest release tag, or run plain .\install to build the engine here."
        }
        $log = Join-Path $Prefix 'engine.log'
        if (-not (Test-Engine $script:BinStage $log)) {
            Show-Tail $log 6
            Die "the prebuilt engine cannot start on this system (its message is above).`n       Run plain .\install to build the engine here instead."
        }
        Publish-BinUpdate
    } finally { Stop-BinUpdate }
}

if ($Build -eq 1) {
    $git = Find-Tool 'git.exe'; $cmake = Find-Tool 'cmake.exe'
    if (-not $git) { Die 'missing git. Install it (winget install Git.Git), open a new terminal and run this again; or use .\install --prebuilt' }
    if (-not $cmake) { Die 'missing cmake. Install it (winget install Kitware.CMake), open a new terminal and run this again; or use .\install --prebuilt' }
    # the compiler: OPENSET_LLM_MINGW, one this script downloaded before, clang for MinGW on PATH, or a download now
    $Tc = ''
    $downloaded = Join-Path $Prefix "toolchain/$ToolchainName"
    if ($env:OPENSET_LLM_MINGW) {
        $Tc = $env:OPENSET_LLM_MINGW
        if (-not (Test-Path -LiteralPath (Join-Path $Tc 'bin/clang.exe'))) { Die "OPENSET_LLM_MINGW=$Tc has no bin\clang.exe" }
    } elseif (Test-Path -LiteralPath (Join-Path $downloaded 'bin/clang.exe')) { $Tc = $downloaded }
    else {
        $clang = Find-Tool 'clang.exe'
        if ($clang -and ("$(& $clang --version)" -match 'x86_64-w64-(windows-gnu|mingw32)')) { $Tc = Split-Path -Parent (Split-Path -Parent $clang) }
    }
    if (-not $Tc) {
        Say "Downloading the compiler (llvm-mingw clang, 190 MB) into $Prefix\toolchain"
        $tcDir = Join-Path $Prefix 'toolchain'
        New-Item -ItemType Directory -Force -Path $tcDir | Out-Null
        $zip = Join-Path $tcDir "$ToolchainName.zip"
        & curl.exe -fL --retry 3 -o $zip $ToolchainUrl
        if ($LASTEXITCODE -ne 0) { Die "could not download $ToolchainUrl" }
        $got = Sha256 $zip
        if ($got -ne $ToolchainSha256) { Remove-Item -LiteralPath $zip -Force; Die "the compiler download does not match its checksum (expected $ToolchainSha256, got $got); it was removed" }
        & tar.exe -xf $zip -C $tcDir
        if ($LASTEXITCODE -ne 0) { Die "could not unpack $zip" }
        Remove-Item -LiteralPath $zip -Force
        $Tc = $downloaded
    }
    $TcBin = Join-Path $Tc 'bin'
    $env:PATH = "$TcBin;$env:PATH"

    $log = Join-Path $Prefix 'build.log'
    Write-Text $log ''
    if (-not (Test-Path -LiteralPath (Join-Path $Src '.git'))) {
        Say "Cloning PrismML llama.cpp @ $($ForkSha.Substring(0, 7))"
        $cloned = $false
        foreach ($try in 1, 2, 3) {   # GitHub drops a connection now and then
            if (Test-Path -LiteralPath $Src) { Remove-Item -LiteralPath $Src -Recurse -Force }
            # autocrlf=false: the patches are LF, and a checkout converted to CRLF would not take them
            if ((Run-Logged $git @('clone', '-q', '-c', 'core.autocrlf=false', $ForkUrl, $Src) $log) -eq 0) { $cloned = $true; break }
            Start-Sleep -Seconds 5
        }
        if (-not $cloned) { Show-Tail $log 5; Die "could not clone $ForkUrl after 3 tries; check the network and run this again" }
    }
    # what patches/apply.sh does: the pinned sources, our kernels next to ggml's, then the patches in order
    if ((Run-Logged $git @('-C', $Src, '-c', 'core.autocrlf=false', 'reset', '-q', '--hard', $ForkSha) $log) -ne 0) { Show-Tail $log 5; Die "could not check out $ForkSha in $Src" }
    Copy-Item -Path (Join-Path $Here 'kernels/*') -Destination (Join-Path $Src 'ggml/src/ggml-cpu') -Force
    $patches = @(Get-ChildItem -LiteralPath (Join-Path $Here 'patches') -Filter '0*.patch' | ForEach-Object { $_.Name })
    [Array]::Sort($patches, [System.StringComparer]::Ordinal)
    foreach ($p in $patches) {
        if ((Run-Logged $git @('-C', $Src, 'apply', (Join-Path $Here "patches/$p")) $log) -ne 0) { Show-Tail $log 10; Die "patch $p does not apply to $Src (log: $log)" }
    }

    $cc = (Join-Path $TcBin 'clang.exe') -replace '\\', '/'
    $cxx = (Join-Path $TcBin 'clang++.exe') -replace '\\', '/'
    # _WIN32_WINNT: the HTTP library needs Windows 10 APIs. -include cstdlib: sources of the fork that use getenv and
    # EXIT_FAILURE without the header, which this C++ library does not forgive. No OpenMP and no OpenSSL: neither is
    # part of Windows, and the engine has its own thread pool and serves plain HTTP on this machine.
    $common = @('-DCMAKE_BUILD_TYPE=Release', '-DLLAMA_CURL=OFF', '-DLLAMA_BUILD_TESTS=OFF', '-DLLAMA_BUILD_EXAMPLES=OFF',
                '-DLLAMA_OPENSSL=OFF', '-DGGML_OPENMP=OFF', "-DCMAKE_C_COMPILER=$cc", "-DCMAKE_CXX_COMPILER=$cxx",
                '-DCMAKE_C_FLAGS=-D_WIN32_WINNT=0x0A00', '-DCMAKE_CXX_FLAGS=-D_WIN32_WINNT=0x0A00 -include cstdlib')
    if ($Portable -eq 1) {
        Say 'Building (portable: every x86-64 kernel variant, chosen at run time)'
        $flags = @('-DGGML_NATIVE=OFF', '-DBUILD_SHARED_LIBS=ON', '-DGGML_BACKEND_DL=ON', '-DGGML_CPU_ALL_VARIANTS=ON')
    } else {
        Say 'Building (native: tuned for this CPU)'
        $flags = @('-DGGML_NATIVE=ON', '-DBUILD_SHARED_LIBS=OFF', '-DCMAKE_EXE_LINKER_FLAGS=-static')
    }
    $ninja = Find-Tool 'ninja.exe'
    $make = Join-Path $TcBin 'mingw32-make.exe'
    if ($ninja) { $gen = @('-G', 'Ninja') }
    elseif (Test-Path -LiteralPath $make) { $gen = @('-G', 'MinGW Makefiles', "-DCMAKE_MAKE_PROGRAM=$($make -replace '\\', '/')") }
    else { Die 'missing ninja. Install it (winget install Ninja-build.Ninja), open a new terminal and run this again' }
    $buildDir = Join-Path $Src 'build'
    if (Test-Path -LiteralPath $buildDir) { Remove-Item -LiteralPath $buildDir -Recurse -Force }
    if ((Run-Logged $cmake (@('-S', $Src, '-B', $buildDir) + $gen + $common + $flags) $log) -ne 0) { Show-Tail $log 20; Die "cmake configure failed (log: $log)" }
    # ~1 GiB of free memory per compiler
    $jobs = [Environment]::ProcessorCount
    $freeGib = [long][math]::Floor((Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory / 1MB)
    if ($freeGib -lt $jobs) { $jobs = $freeGib }
    if ($jobs -lt 1) { $jobs = 1 }
    if ((Run-Logged $cmake @('--build', $buildDir, '-j', "$jobs") $log) -ne 0) { Show-Tail $log 30; Die "build failed (log: $log)" }

    Begin-BinUpdate
    try {
        $built = Join-Path $buildDir 'bin'
        Copy-Item -LiteralPath (Join-Path $built 'llama-server.exe') -Destination $script:BinStage
        foreach ($tool in 'llama-bench.exe', 'llama-cli.exe') {
            if (Test-Path -LiteralPath (Join-Path $built $tool)) { Copy-Item -LiteralPath (Join-Path $built $tool) -Destination $script:BinStage }
        }
        Copy-Item -Path (Join-Path $built '*.dll') -Destination $script:BinStage -ErrorAction SilentlyContinue
        if ($Portable -eq 1) {
            # the C++ runtime the shared libraries were linked against (a native build links it in)
            foreach ($dll in 'libc++.dll', 'libunwind.dll') {
                $from = Join-Path $Tc "x86_64-w64-mingw32/bin/$dll"
                if (Test-Path -LiteralPath $from) { Copy-Item -LiteralPath $from -Destination $script:BinStage }
            }
        }
        # the CPU-feature reader serve.ps1 and this script use (Windows has no /proc/cpuinfo)
        if ((Run-Logged (Join-Path $TcBin 'clang.exe') @('-O2', '-static', (Join-Path $Here 'tools/cpuflags.c'), '-o', (Join-Path $script:BinStage 'cpuflags.exe')) $log) -ne 0) {
            Show-Tail $log 10; Die "could not build tools\cpuflags.c (log: $log)"
        }
        Write-Text (Join-Path $script:BinStage '.stamp') "$Stamp`n"
        if (-not (Test-Engine $script:BinStage $log)) { Show-Tail $log 10; Die "the built engine cannot start (log: $log); keeping the previous engine" }
        Publish-BinUpdate
    } finally { Stop-BinUpdate }
}
if (-not (Test-Path -LiteralPath (Join-Path $BinDir 'llama-server.exe'))) { Die "no llama-server.exe in $BinDir" }
$cpu = Cpu-Flags
if ($cpu.Exact) { Say "Path: $(Cpu-Path $cpu)" }
if ($EngineOnly -eq 1) { Say "Done. Engine in $BinDir (no model: --engine-only)"; exit 0 }

# ---------------------------------------------------------------- model
# A model starts like one: a GGUF file begins with the magic. A proxy or a mirror that answers with a sign-in or error
# page looks like a finished download, and the file it wrote would be published as the model.
function Test-Gguf([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $false }
    $s = [System.IO.File]::OpenRead($Path)
    try { $b = New-Object byte[] 4; return ($s.Read($b, 0, 4) -eq 4 -and [System.Text.Encoding]::ASCII.GetString($b) -eq 'GGUF') }
    finally { $s.Dispose() }
}
function Get-ModelFile([string]$RepoName, [string]$File, [string]$Dest, [string]$Rev, [string]$Sha) {
    if (Test-Path -LiteralPath $Dest -PathType Leaf) { return }
    Say "Downloading $RepoName/$File"
    $url = "$HF/$RepoName/resolve/$Rev/$File"
    $auth = @(); if ($env:HF_TOKEN) { $auth = @('-H', "Authorization: Bearer $($env:HF_TOKEN)") }
    & curl.exe -fL --retry 5 -C - @auth -o "$Dest.part" $url
    if ($LASTEXITCODE -eq 33) {
        Say "The server does not support resuming $File; restarting the download"
        & curl.exe -fL --retry 5 @auth -o "$Dest.part" $url
    }
    if ($LASTEXITCODE -ne 0) { Die "the download of $File failed; run .\install again to resume it" }
    if (-not (Test-Gguf "$Dest.part")) {
        Remove-Item -LiteralPath "$Dest.part" -Force -ErrorAction SilentlyContinue
        Die "$File is not a GGUF model file: the download from $url did not start with a model header.`n       A proxy, a mirror or a captive network can send a web page instead of the file.`n       The partial download was removed; run .\install again to fetch it, or try another network."
    }
    if ($Sha) {
        $got = Sha256 "$Dest.part"
        if ($got -ne $Sha) {
            Remove-Item -LiteralPath "$Dest.part" -Force
            Die "$File does not match its published checksum (expected $Sha, got $got).`n       The download was removed; run .\install again to fetch it."
        }
    }
    Move-Item -LiteralPath "$Dest.part" -Destination $Dest
}
$BaseFile = Join-Path $MDir 'base.gguf'; $SideFile = Join-Path $MDir 'mtp-sidecar.gguf'; $NoMtp = Join-Path $MDir 'no-mtp'
if (-not (Test-Path -LiteralPath $ModelFile -PathType Leaf)) {
    Get-ModelFile $M.BaseRepo $M.BaseFile $BaseFile $M.BaseRev $M.BaseSha256
    if ($Mtp -eq 1 -and $M.Head -eq 'infile') {
        Move-Item -LiteralPath $BaseFile -Destination $ModelFile
        Remove-Item -LiteralPath $NoMtp -Force -ErrorAction SilentlyContinue
    } elseif ($Mtp -eq 1 -and $M.Head -eq 'graft') {
        Get-ModelFile $M.MtpRepo $M.MtpFile $SideFile $M.MtpRev $M.MtpSha256
        $ggufPy = Join-Path $Src 'gguf-py'
        $fetched = Join-Path $Prefix 'gguf-src'
        if (-not (Test-Path -LiteralPath $ggufPy)) {
            # no source checkout (a prebuilt engine): fetch just the pinned fork's gguf-py, which knows the PTQ1_0 type
            Say 'Fetching the model file reader (gguf-py) of the pinned engine sources'
            if (Test-Path -LiteralPath $fetched) { Remove-Item -LiteralPath $fetched -Recurse -Force }
            New-Item -ItemType Directory -Force -Path $fetched | Out-Null
            $archive = Join-Path $fetched 'src.tar.gz'
            & curl.exe -fsSL --retry 3 -o $archive "$ForkUrl/archive/$ForkSha.tar.gz"
            if ($LASTEXITCODE -ne 0) { Die "could not download $ForkUrl/archive/$ForkSha.tar.gz" }
            & tar.exe -xf $archive -C $fetched --strip-components=1 "*/gguf-py"
            if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath (Join-Path $fetched 'gguf-py'))) { Die 'could not unpack gguf-py from the engine sources' }
            $ggufPy = Join-Path $fetched 'gguf-py'
        }
        Say 'Attaching the multi-token-prediction (MTP) head to the model (for speculative decoding)'
        $rest = @(); if ($Py.Count -gt 1) { $rest = $Py[1..($Py.Count - 1)] }
        $pyExe = $Py[0]
        & $pyExe @rest -I (Join-Path $Here 'scripts/graft_mtp.py') --gguf-py $ggufPy $BaseFile $SideFile "$ModelFile.part"
        if ($LASTEXITCODE -ne 0) { Die 'attaching the head failed (the message is above); run .\install again, or rerun with --no-mtp' }
        Move-Item -LiteralPath "$ModelFile.part" -Destination $ModelFile
        Remove-Item -LiteralPath $BaseFile, $SideFile, $NoMtp -Force -ErrorAction SilentlyContinue
        if (Test-Path -LiteralPath $fetched) { Remove-Item -LiteralPath $fetched -Recurse -Force }
    } else {
        Move-Item -LiteralPath $BaseFile -Destination $ModelFile
        Write-Text $NoMtp ''
    }
}

# Last, once the model is complete: record it as the one .\serve starts. A run that stopped earlier changed nothing here.
if ($SetDefault -eq 1) {
    $default = Join-Path $Prefix 'models/default'
    Write-Text "$default.part" "$Model`n"
    Move-Item -LiteralPath "$default.part" -Destination $default -Force
}
$sizeGb = [math]::Round((Get-Item -LiteralPath $ModelFile).Length / 1GB, 1)
Say "Done. $sizeGb GB model ($Model) in $MDir"
Write-Host "Start it:           $(Join-Path $Here 'serve.cmd')"
Write-Host 'Then chat:          open http://127.0.0.1:8080 in a browser   (API for code: http://127.0.0.1:8080/v1)'
