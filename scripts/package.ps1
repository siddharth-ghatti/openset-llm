# package.ps1: pack a portable Windows build (.\install --portable --engine-only) into the archive that
# .\install --prebuilt and --bin-url fetch.
#   powershell -ExecutionPolicy Bypass -File scripts\package.ps1 [out.zip]
$ErrorActionPreference = 'Stop'
$Root = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$Prefix = if ($env:OPENSET_LLM_HOME) { $env:OPENSET_LLM_HOME } else { Join-Path $HOME '.openset-llm' }
$Out = if ($args.Count -gt 0) { "$($args[0])" } else { 'openset-llm-windows-x86_64.zip' }
$Bin = Join-Path $Prefix 'bin'
if (-not (Get-ChildItem -LiteralPath $Bin -Filter 'ggml-cpu-*.dll' -ErrorAction SilentlyContinue)) {
    [Console]::Error.WriteLine('not a portable build: run .\install --portable --engine-only'); exit 1
}
foreach ($need in 'llama-server.exe', 'cpuflags.exe') {
    if (-not (Test-Path -LiteralPath (Join-Path $Bin $need))) { [Console]::Error.WriteLine("no $need in $Bin"); exit 1 }
}
# what the engine was built from, so .\install --prebuilt can refuse an engine that does not match a checkout
$id = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Root 'install.ps1') --engine-id
if ($LASTEXITCODE -ne 0 -or -not $id) { [Console]::Error.WriteLine('could not read the engine id'); exit 1 }
[System.IO.File]::WriteAllText((Join-Path $Bin '.engine-id'), "$id`n")
# the archive's top folder is openset-llm\
$stage = Join-Path ([System.IO.Path]::GetTempPath()) ('openset-llm-pack-' + [System.IO.Path]::GetRandomFileName())
New-Item -ItemType Directory -Force -Path $stage | Out-Null
try {
    Copy-Item -LiteralPath $Bin -Destination (Join-Path $stage 'openset-llm') -Recurse
    if (Test-Path -LiteralPath $Out) { Remove-Item -LiteralPath $Out -Force }
    & tar.exe -a -c -f $Out -C $stage openset-llm
    if ($LASTEXITCODE -ne 0) { [Console]::Error.WriteLine("could not write $Out"); exit 1 }
} finally { Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue }
"$Out ($([math]::Round((Get-Item -LiteralPath $Out).Length / 1MB, 1)) MB)"
