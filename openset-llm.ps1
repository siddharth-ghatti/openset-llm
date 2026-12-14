# openset-llm.ps1: the `openset-llm` command on Windows (get.ps1 installs openset-llm.cmd, which starts this file).
#
#   openset-llm [start] [serve options]   start the server and open the chat page
#   openset-llm serve [options]           the server only (openset-llm serve --help lists the options)
#   openset-llm install --model 9b        add another model (27b-2.5, 9b, 4b, 2b) and make it the default (--model 27b switches back)
#   openset-llm check | version | update

$ErrorActionPreference = 'Stop'
$Here = Split-Path -Parent $MyInvocation.MyCommand.Path
$argv = @($args | ForEach-Object { "$_" })
$Command = if ($argv.Count -gt 0) { $argv[0] } else { 'start' }
$Rest = @(); if ($argv.Count -gt 1) { $Rest = @($argv[1..($argv.Count - 1)]) }
switch -CaseSensitive ($Command) {
    'start' { & (Join-Path $Here 'start.ps1') @Rest }
    'serve' { & (Join-Path $Here 'serve.ps1') @Rest }
    'check' { & (Join-Path $Here 'install.ps1') --check @Rest }
    'install' { & (Join-Path $Here 'install.ps1') --model-only @Rest }
    'version' { [System.IO.File]::ReadAllText((Join-Path $Here '.version')).Trim(); $global:LASTEXITCODE = 0 }
    'update' {
        $repo = if ($env:OPENSET_LLM_REPO) { $env:OPENSET_LLM_REPO } else { 'siddharth-ghatti/openset-llm' }
        $script = (& curl.exe -fsSL "https://raw.githubusercontent.com/$repo/main/get.ps1") -join "`n"
        if ($LASTEXITCODE -ne 0 -or -not $script) { [Console]::Error.WriteLine("error: could not download get.ps1 from $repo"); exit 1 }
        $env:OPENSET_LLM_APP = $Here
        $global:LASTEXITCODE = 0
        Invoke-Expression $script
    }
    { 'help', '-h', '--help' -ccontains $_ } {
        $lines = [System.IO.File]::ReadAllLines($MyInvocation.MyCommand.Path)
        for ($n = 2; $n -lt $lines.Count -and $lines[$n].StartsWith('#'); $n++) { $lines[$n].Substring(1).TrimStart() }
        $global:LASTEXITCODE = 0
    }
    default { & (Join-Path $Here 'start.ps1') @argv }
}
exit $LASTEXITCODE
