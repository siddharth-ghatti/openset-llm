# serve.ps1: start the OpenAI-compatible server on Windows. The same options, limits and defaults as ./serve
# (tests/test_serve_parity.py holds the two to the same llama-server command line).
#
#   .\serve                       # 127.0.0.1:8080, one stream, ctx 4096, thinking off. Speculative decoding is on
#                                 #   on CPUs with AVX-512 VNNI and off on the others (--spec forces it)
#   .\serve --host 0.0.0.0 --port 9000
#   .\serve --ctx 8192            # 8192 is the measured-safe limit on an 8 GB machine
#   .\serve --no-spec             # plain decoding
#   .\serve --spec                # speculation even where it is off by default
#   .\serve --no-x1               # the lower-memory speculation mode (same outputs)
#   .\serve --think               # reasoning on
#   .\serve --kv8                 # int8 attention cache (smaller; AVX-512 kernels read it fastest)
#   .\serve --kv6 / --kv5         # 6- / 5-bit attention cache (needs AVX-512 VNNI)
#   .\serve --no-resume           # do not keep prompt states on disk
#   .\serve --no-webui            # API only
#   .\serve --spec-adapt          # EXPERIMENTAL: adaptive draft depth (--spec-depth N)
#   .\serve --model 9b            # which installed model: 27b, 27b-2.5, 9b, 4b, 2b (also OPENSET_LLM_MODEL)
#   .\serve -- <extra llama-server flags>
#
# Run it through serve.cmd (".\serve ..."), which starts this file with -File: that is what keeps "--" and the
# flags after it as you typed them. Everything lives in %OPENSET_LLM_HOME% (default %USERPROFILE%\.openset-llm).
# Not on Windows yet: --multi (several streams). It is refused until its output has been checked here.
# OPENSET_LLM_CPU_FLAGS and OPENSET_LLM_MEM_KB replace what the machine reports (tests; a VM that misreports).

$ErrorActionPreference = 'Stop'
$Here = Split-Path -Parent $MyInvocation.MyCommand.Path
$Prefix = if ($env:OPENSET_LLM_HOME) { $env:OPENSET_LLM_HOME } else { Join-Path $HOME '.openset-llm' }
$OnWindows = [System.IO.Path]::DirectorySeparatorChar -eq '\'
$Exe = if ($OnWindows) { '.exe' } else { '' }   # (the scripts also run under PowerShell on Linux and macOS, for the tests)

function Note([string]$Message) { [Console]::Error.WriteLine($Message) }
function Fail([string]$Message, [int]$Code = 2) { [Console]::Error.WriteLine($Message); exit $Code }
# bash's ${VAR:-value}: keep what the user exported, else set the default
function Default-Env([string]$Name, [string]$Value) {
    if (-not [Environment]::GetEnvironmentVariable($Name)) { [Environment]::SetEnvironmentVariable($Name, $Value) }
}

$HostName = '127.0.0.1'; $Port = '8080'; $Ctx = ''; $Threads = "$([Environment]::ProcessorCount)"
$Spec = 1; $SpecForce = 0; $X1 = 1; $Multi = '0'; $Think = 'off'; $Extra = @(); $Adapt = 0; $Depth = ''
$FL128 = 0; $KV8 = 0; $KVQ = '0'; $Resume = 1; $WebUI = 1; $Cpu = 0
$ModelId = if ($env:OPENSET_LLM_MODEL) { $env:OPENSET_LLM_MODEL } else { '' }

$argv = @($args | ForEach-Object { "$_" })
$TakesValue = '--host', '--port', '--ctx', '--threads', '--multi', '--spec-depth', '--model'
for ($i = 0; $i -lt $argv.Count; $i++) {
    $a = $argv[$i]
    if ($TakesValue -contains $a) {
        if ($i + 1 -ge $argv.Count) { Fail "$a needs a value" }
        $v = $argv[++$i]
        switch ($a) {
            '--host' { $HostName = $v }
            '--port' { $Port = $v }
            '--ctx' { $Ctx = $v }
            '--threads' { $Threads = $v }
            '--multi' { $Multi = $v }
            '--spec-depth' { $Depth = $v }
            '--model' { $ModelId = $v }
        }
        continue
    }
    if ($a -eq '--') { if ($i + 1 -lt $argv.Count) { $Extra = @($argv[($i + 1)..($argv.Count - 1)]) }; break }
    switch -CaseSensitive ($a) {
        '--no-spec' { $Spec = 0 }
        '--spec' { $Spec = 1; $SpecForce = 1 }
        '--no-x1' { $X1 = 0 }
        '--think' { $Think = 'on' }
        '--spec-adapt' { $Adapt = 1 }
        '--fl128' { $FL128 = 1 }
        '--cpu' { $Cpu = 1 }
        '--kv8' { $KV8 = 1 }
        { $_ -ceq '--kv6' -or $_ -ceq '--kv5' } {
            if ($KVQ -ne '0') { Fail 'choose one of --kv8, --kv6, --kv5' }
            $KVQ = $a.Substring(4)
        }
        '--no-resume' { $Resume = 0 }
        '--no-webui' { $WebUI = 0 }
        { $_ -ceq '-h' -or $_ -ceq '--help' } {
            $lines = Get-Content -LiteralPath $MyInvocation.MyCommand.Path
            for ($n = 1; $n -lt $lines.Count -and $lines[$n].StartsWith('#'); $n++) { $lines[$n] }
            exit 0
        }
        default { Fail "unknown option: $a (pass llama-server flags after --)" }
    }
}

if (-not $ModelId) {
    $default = Join-Path $Prefix 'models/default'
    $ModelId = if (Test-Path -LiteralPath $default) { (Get-Content -LiteralPath $default -TotalCount 1).Trim() } else { '27b' }
}
# BIG_KB: the RAM from which the small-machine limits below no longer apply (see ./serve)
switch -CaseSensitive ($ModelId) {
    '27b' { $MDir = Join-Path $Prefix 'models'; $BigKb = 12000000 }
    '27b-2.5' { $MDir = Join-Path $Prefix "models/$ModelId"; $BigKb = 12000000 }
    { '9b', '4b', '2b' -ccontains $_ } { $MDir = Join-Path $Prefix "models/$ModelId"; $BigKb = 7000000 }
    default { Fail "unknown model: $ModelId (choose 27b, 27b-2.5, 9b, 4b or 2b)" }
}
$BigGb = [int][math]::Floor($BigKb / 1000000)
$Bin = Join-Path $Prefix 'bin'; $Model = Join-Path $MDir 'model.gguf'
$Server = Join-Path $Bin "llama-server$Exe"
if (-not ((Test-Path -LiteralPath $Server -PathType Leaf) -and (Test-Path -LiteralPath $Model -PathType Leaf))) {
    if ($ModelId -eq '27b') { Fail 'not installed: run .\install first' 1 }
    Fail "the $ModelId model is not installed: run .\install --model $ModelId first" 1
}
if (Test-Path -LiteralPath (Join-Path $MDir 'no-mtp')) { $Spec = 0 }

# RAM for the guard rails below
if ($env:OPENSET_LLM_MEM_KB) { $MemKb = [long]$env:OPENSET_LLM_MEM_KB }
elseif ($OnWindows) { $MemKb = [long]((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1024) }
else { $MemKb = [long]([GC]::GetGCMemoryInfo().TotalAvailableMemoryBytes / 1024) }
# CPU features, under the names Linux gives them (bin\cpuflags.exe, built from tools/cpuflags.c)
if ($null -ne $env:OPENSET_LLM_CPU_FLAGS) { $Flags = " $($env:OPENSET_LLM_CPU_FLAGS) " }
else {
    $probe = Join-Path $Bin "cpuflags$Exe"
    $Flags = if (Test-Path -LiteralPath $probe) { " $(& $probe) " } else { ' ' }
}
function Has([string]$Flag) { return $Flags.Contains(" $Flag ") }

if ($Multi -notmatch '^[0-9]+$') { Fail '--multi takes a number of streams (2-8)' }
foreach ($v in @($Port, $Threads) + @($Ctx, $Depth | Where-Object { $_ -ne '' })) {
    if ($v -notmatch '^[0-9]+$') { Fail "--port, --ctx, --threads and --spec-depth take a number (got: $v)" }
}
# CLI numbers are decimal, and llama-server parses them as signed 32-bit integers: check before any arithmetic
function Canon([string]$Value) {
    if ($Value -eq '') { return '' }
    $t = $Value.TrimStart('0'); if ($t -eq '') { $t = '0' }
    if ($t.Length -gt 10 -or ($t.Length -eq 10 -and [string]::CompareOrdinal($t, '2147483647') -gt 0)) {
        Fail "--port, --ctx, --threads, --multi and --spec-depth must not exceed 2147483647 (got: $t)"
    }
    return $t
}
$Port = Canon $Port; $Threads = Canon $Threads; $Ctx = Canon $Ctx; $Multi = Canon $Multi; $Depth = Canon $Depth
$MultiN = [long]$Multi
# a TCP port is 16 bits; 0 lets llama-server pick a free one
if ([long]$Port -gt 65535) { Fail "--port takes a port number up to 65535 (got: $Port)" }
$Ckpt = 1; $ResumeMode = 'full'
if ($Cpu -eq 1) {
    Note 'note: --cpu is for Macs (GPU by default); on this system the engine already runs on the CPU'
    $Cpu = 0
}
if ($OnWindows -and $MultiN -ge 2 -and $env:OPENSET_LLM_ALLOW_MULTI -ne '1') {
    Fail '--multi is not available on Windows yet: its output has not been checked here (OPENSET_LLM_ALLOW_MULTI=1 tries it anyway)'
}
if ($MultiN -ge 2) {
    # X2: N streams share each pass over the weights. --ctx is per stream here. Speculation is off.
    if ($MultiN -gt 8) { Fail '--multi: at most 8 streams' }
    if ($MultiN -gt 6) { Note "warning: --multi $Multi > 6: measured 8 streams leave < 0.3 GB free on an 8 GB machine" }
    if ($Spec -eq 1) { Note 'note: --multi turns speculation off (the two together are untested)' }
    $Spec = 0
    if ($Ctx -eq '') { $Ctx = if ($MultiN -le 4) { '2048' } else { '1024' } }
    if ([long]$Ctx -gt [math]::Floor(2147483647 / $MultiN)) { Fail '--ctx times --multi must not exceed 2147483647' }
    $NP = $Multi; $CtxTotal = [long]$Ctx * $MultiN; $Ckpt = 0
    if ($Resume -eq 1) { $ResumeMode = 'prefix' }
    Default-Env 'GGML_X2' '95'; Default-Env 'LLAMA_X2_SERIAL_PREFILL' '1'; Default-Env 'LLAMA_X2_CKPT_SPLIT' '1'
    if ($CtxTotal -gt 8192) {
        Note "warning: $Multi streams x $Ctx tokens = $CtxTotal > 8192 total; measured safe on 8 GB: 4 x 2048, 6 x 1024"
    }
} else {
    $NP = '1'; if ($Ctx -eq '') { $Ctx = '4096' }; $CtxTotal = [long]$Ctx
    if ([long]$Ctx -gt 8192 -and $KV8 -eq 0 -and $KVQ -eq '0' -and ($BigKb -ge 12000000 -or $MemKb -lt $BigKb)) {
        Note "warning: --ctx $Ctx > 8192. On an 8 GB machine the KV cache and recurrent-state checkpoints can push the"
        Note '         server past RAM; 8192 is the measured-safe limit there (--kv8, --kv6 or --kv5 go further).'
    }
}
$CtxN = [long]$Ctx
$a = @('-m', $Model, '-t', $Threads, '-c', "$CtxTotal", '-ub', '256', '-np', $NP,
       '--cache-ram', '0', '--ctx-checkpoints', "$Ckpt",   # the default 8 GiB host prompt cache would exhaust an 8 GB machine
       '--reasoning', $Think, '--host', $HostName, '--port', $Port)
if ($WebUI -eq 0) { $a += '--no-webui' }
$Alias = 'openset-llm'   # the model id the API reports; your own --alias after -- wins
foreach ($e in $Extra) { if ($e -ceq '-a' -or $e -ceq '--alias') { $Alias = '' } }
if ($Alias) { $a += '--alias', $Alias }
$SpecName = 'off'
if ($Resume -eq 1) {
    # one checkpoint in RAM, placed where the next request will resume; prefix states on disk (~0.3 GB each)
    Default-Env 'LLAMA_RESUME' '1'
    if ($null -eq [Environment]::GetEnvironmentVariable('LLAMA_RESUME_DIR')) { $env:LLAMA_RESUME_DIR = Join-Path $Prefix 'state' }
    if ($ResumeMode -eq 'prefix') { Default-Env 'LLAMA_RESUME_PREFIX_ONLY' '1' }
} else {
    $env:LLAMA_RESUME = '0'; $env:LLAMA_RESUME_DIR = ''
}
if ($FL128 -eq 1) { Default-Env 'GGML_PTQ1_FL128' '1'; Default-Env 'GGML_PTQ1_K4' '2' }
# Without AVX-512 VNNI the engine runs on the 256-bit kernels, where checking a draft costs about twice a single token:
# speculation speeds up code and JSON and slows down prose there, so it stays off unless --spec asks for it (see ./serve)
if ($Spec -eq 1 -and $MultiN -lt 2 -and -not (Has 'avx512_vnni')) {
    if ($SpecForce -eq 0) {
        Note 'note: this CPU has no AVX-512 VNNI: speculation off (on this kind of CPU it speeds up code and JSON and slows down prose); --spec forces it'
        $Spec = 0
    } elseif ($Depth -eq '' -and $Adapt -eq 0) {
        $Depth = '2'   # drafting 2 tokens ahead instead of 3: the better depth on the 256-bit kernels
    }
}
if ($KV8 -eq 1 -and $KVQ -ne '0') { Fail 'choose one of --kv8, --kv6, --kv5' }
if ($KVQ -ne '0') {
    # the 6- / 5-bit rows are read by the AVX-512 attention kernel; without it the engine aborts instead of decoding
    if (-not (Has 'avx512_vnni')) { Fail "--kv$KVQ needs a CPU with AVX-512 VNNI; on this CPU use --kv8 (int8 attention cache) instead" }
    $KvqCtxMax = if ($KVQ -eq '5') { 65536 } else { 32768 }
    if ($MemKb -lt $BigKb -and $CtxTotal -gt $KvqCtxMax) {
        Fail "--ctx $CtxTotal with --kv$KVQ does not fit in < $BigGb GB of RAM: the measured limit is $KvqCtxMax"
    }
}
if ($KV8 -eq 1) { $a += '-ctk', 'q8_K', '-ctv', 'q8_K' }
if ($KVQ -ne '0') { $a += '-ctk', "kv$KVQ", '-ctv', "kv$KVQ" }
$SpecCtxMax = 4096; if ($KV8 -eq 1) { $SpecCtxMax = 8192 }; if ($KVQ -eq '6') { $SpecCtxMax = 12288 }; if ($KVQ -eq '5') { $SpecCtxMax = 16384 }
if ($Spec -eq 1 -and $MultiN -lt 2 -and $SpecForce -eq 0 -and $CtxN -gt $SpecCtxMax -and $MemKb -lt $BigKb) {
    Note "note: --ctx $Ctx on < $BigGb GB RAM: speculation off (it is slower than plain decode here or does not fit: memory);"
    if ($KV8 -eq 0 -and $KVQ -eq '0') {
        Note '      a compact attention cache keeps it on further: --kv8 to 8192, --kv6 to 12288, --kv5 to 16384; --spec forces it'
    } else {
        Note "      the limit with this cache is --ctx $SpecCtxMax (--kv8 8192, --kv6 12288, --kv5 16384); --spec forces it"
    }
    $Spec = 0
}
if ($Spec -eq 1) {
    if ($Adapt -eq 1) {
        if ($Depth -eq '') { $Depth = if ($MemKb -ge $BigKb) { '5' } else { '3' } }
        Default-Env 'LLAMA_SPEC_ADAPT' '1'
        $a += '--spec-type', 'draft-mtp', '--spec-draft-n-max', $Depth; $SpecName = 'adaptive'
    } else {
        $a += '--spec-type', 'draft-mtp', '--spec-draft-n-max', $(if ($Depth -ne '') { $Depth } else { '3' })
        $SpecName = 'on (lower-memory mode)'
    }
    if ($X1 -eq 1 -and $CtxN -gt 4096 -and $MemKb -lt $BigKb) {
        Note "note: --ctx $Ctx on < $BigGb GB RAM: using the lower-memory speculation mode (same outputs, a little slower)"
        $X1 = 0
    }
    if ($X1 -eq 1) {
        # X1: faster speculation cycle + a 65k-token draft head (see ./serve)
        $Ids = Join-Path $Here 'data/x1-draft-ids.txt'
        if (-not (Test-Path -LiteralPath $Ids)) { $Ids = Join-Path $Prefix 'x1-draft-ids.txt' }
        if (Test-Path -LiteralPath $Ids) {
            Default-Env 'GGML_X1' '109'; Default-Env 'LLAMA_ARG_REPACK' '0'; Default-Env 'X1_MTP_ANCHOR_ONLY' '1'
            Default-Env 'X1_DRAFT_VOCAB' '65536'; Default-Env 'X1_DRAFT_IDS' $Ids; Default-Env 'X1_Q6_AS_Q4' '1'
            Default-Env 'X1_DRAFT_FALLBACK' '0.2'
            $SpecName = if ($Adapt -eq 1) { 'adaptive' } else { 'on' }
        } else {
            Note 'note: a data file in data/ was not found; using the lower-memory speculation mode (same outputs)'
        }
    }
}
# the engine's own libraries (the per-CPU kernel sets) sit next to it
$env:PATH = $Bin + [System.IO.Path]::PathSeparator + $env:PATH
# a wildcard bind is opened through loopback; an IPv6 address goes in brackets in a URL
$Show = $HostName
if ($HostName -eq '0.0.0.0') { $Show = '127.0.0.1' } elseif ($HostName -eq '::') { $Show = '::1' }
if ($Show.Contains(':')) { $Show = "[$Show]" }
$Bind = if ($HostName.Contains(':')) { "[$HostName]" } else { $HostName }
if ($WebUI -eq 1) { Note "chat: open http://${Show}:$Port in a browser (the page answers once the model has loaded)" }
$ResumeName = if ($Resume -eq 0) { 'off' } elseif ($ResumeMode -eq 'prefix') { 'on (shared prefix)' } else { 'on' }
Note "serving on http://${Bind}:$Port/v1 (model: $ModelId, speculation: $SpecName, streams: $NP, ctx: $CtxTotal, thinking: $Think, resume: $ResumeName)"
& $Server @a @Extra
exit $LASTEXITCODE
