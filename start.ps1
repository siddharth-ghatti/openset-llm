# start.ps1: one command for people who just want to use it, on Windows. Installs on the first run (asks nothing),
# starts the server, and opens the chat page in your browser when it is ready. Ctrl+C stops it.
#
#   .\start                 # http://127.0.0.1:8080
#   .\start --port 9000     # any .\serve option works here too
#   .\start --model 9b      # another model (27b, 27b-2.5, 9b, 4b, 2b): installed the first time it is asked for
#
# Run it through start.cmd (".\start ..."). The first install fetches the engine built for the latest release when
# this folder has no compiler to offer (set OPENSET_LLM_BUILD=1 to build from source instead).

$ErrorActionPreference = 'Stop'
$Here = Split-Path -Parent $MyInvocation.MyCommand.Path
$Prefix = if ($env:OPENSET_LLM_HOME) { $env:OPENSET_LLM_HOME } else { Join-Path $HOME '.openset-llm' }
$argv = @($args | ForEach-Object { "$_" })
$HostName = '127.0.0.1'; $Port = '8080'; $WebUI = 1; $Help = 0; $ServerFlags = 0
$ModelId = if ($env:OPENSET_LLM_MODEL) { $env:OPENSET_LLM_MODEL } else { '' }
for ($i = 0; $i -lt $argv.Count; $i++) {
    $next = if ($i + 1 -lt $argv.Count) { $argv[$i + 1] } else { '' }
    switch -CaseSensitive ($argv[$i]) {
        '--host' { $HostName = if ($next) { $next } else { '127.0.0.1' } }
        '--port' { $Port = if ($next) { $next } else { '8080' } }
        '--no-webui' { $WebUI = 0 }
        '--model' { if ($ServerFlags -eq 0) { $ModelId = $next } }
        '--' { $ServerFlags = 1 }   # llama-server flags follow (its last --host / --port still win, so keep reading those)
        { $_ -ceq '-h' -or $_ -ceq '--help' } { if ($ServerFlags -eq 0) { $Help = 1 } }
    }
}
# anywhere among the options, not only first: --help must never start the first-run install
if ($Help -eq 1) {
    $lines = [System.IO.File]::ReadAllLines($MyInvocation.MyCommand.Path)
    for ($n = 0; $n -lt $lines.Count -and $lines[$n].StartsWith('#'); $n++) { $lines[$n] }
    exit 0
}
# the model .\serve will start: --model, else the one installed last with --model, else the 27B
$Want = $ModelId
if (-not $Want) {
    $default = Join-Path $Prefix 'models/default'
    $Want = if (Test-Path -LiteralPath $default) { ([System.IO.File]::ReadAllText($default)).Trim() } else { '27b' }
}
$ModelFile = if ($Want -eq '27b') { Join-Path $Prefix 'models/model.gguf' } else { Join-Path $Prefix "models/$Want/model.gguf" }
$modelArgs = @(); if ($ModelId) { $modelArgs = @('--model', $ModelId) }
if (-not (Test-Path -LiteralPath (Join-Path $Prefix 'bin/llama-server.exe'))) {
    Write-Host 'First run: installing (this downloads the model and can take a while)...'
    # building needs Git, CMake and a 190 MB compiler download; the engine of the latest release needs none of them
    $how = if ($env:OPENSET_LLM_BUILD -eq '1') { @() } else { @('--prebuilt') }
    & (Join-Path $Here 'install.ps1') @how @modelArgs
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
} elseif (-not (Test-Path -LiteralPath $ModelFile -PathType Leaf)) {
    # the engine is here: only the model is missing, so leave the engine alone
    Write-Host "Installing the $Want model (this downloads it and can take a while)..."
    & (Join-Path $Here 'install.ps1') --model-only @modelArgs
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
}
$Show = $HostName
if ($HostName -eq '0.0.0.0') { $Show = '127.0.0.1' } elseif ($HostName -eq '::') { $Show = '::1' }
if ($Show.Contains(':')) { $Show = "[$Show]" }
$Url = "http://${Show}:$Port"
if ($WebUI -eq 1) {
    # a hidden helper waits for the server to answer, opens the page and exits; it also exits when this window does
    $wait = @"
`$ErrorActionPreference = 'SilentlyContinue'
for (`$i = 0; `$i -lt 600; `$i++) {
    Start-Sleep -Seconds 1
    if (-not (Get-Process -Id $PID)) { exit }
    try { if ((Invoke-WebRequest -UseBasicParsing -TimeoutSec 2 -Uri '$Url/health').StatusCode -eq 200) { Start-Process '$Url'; exit } } catch { }
}
"@
    $encoded = [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($wait))
    $shell = (Get-Process -Id $PID).Path
    Start-Process -FilePath $shell -WindowStyle Hidden -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-EncodedCommand', $encoded | Out-Null
    Write-Host "The chat page opens at $Url once the model has loaded."
}
& (Join-Path $Here 'serve.ps1') @argv
exit $LASTEXITCODE
