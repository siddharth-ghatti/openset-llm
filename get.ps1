# get.ps1: install openset-llm on Windows with one command. No git and no compiler: it downloads the sources of the
# latest release and the engine built for that release, prepares the model, and adds an `openset-llm` command.
#
#   irm https://raw.githubusercontent.com/siddharth-ghatti/openset-llm/main/get.ps1 | iex
#
# Then:  openset-llm            # start the server and open the chat page (any serve option works: --port 9000)
#        openset-llm serve ...  # the server only
#        openset-llm check      # what this machine will get
#        openset-llm install --model 9b   # add another model (27b-2.5, 9b, 4b, 2b) and make it the default
#        openset-llm update     # move to the latest release
#
# Needs 64-bit Windows 10 (1803) or newer on an Intel or AMD CPU. The default model (27b) also needs Python 3 once,
# to attach its speculation head; OPENSET_LLM_MODEL=27b-2.5 or 2b needs none.
#
# Settings (environment): OPENSET_LLM_VERSION=v0.3.9 picks a release; OPENSET_LLM_MODEL=9b installs that model instead
# of the 27B; OPENSET_LLM_APP is where the scripts go (default %LOCALAPPDATA%\openset-llm\app); OPENSET_LLM_HOME is
# where the engine and the model go (default %USERPROFILE%\.openset-llm); OPENSET_LLM_BIN_DIR is where the command
# goes (default %LOCALAPPDATA%\openset-llm\bin, added to your PATH); OPENSET_LLM_REPO is the GitHub repository
# (owner/name) the sources, the engine and later updates come from.
#
# This file is run with `iex`, inside your own PowerShell: it never calls `exit`, which would close your window.

& {
    $ErrorActionPreference = 'Stop'
    $slug = if ($env:OPENSET_LLM_REPO) { $env:OPENSET_LLM_REPO } else { 'siddharth-ghatti/openset-llm' }
    $repo = "https://github.com/$slug"
    $base = if ($env:LOCALAPPDATA) { Join-Path $env:LOCALAPPDATA 'openset-llm' } else { Join-Path $HOME '.local/share/openset-llm' }
    $app = if ($env:OPENSET_LLM_APP) { $env:OPENSET_LLM_APP } else { Join-Path $base 'app' }
    $bindir = if ($env:OPENSET_LLM_BIN_DIR) { $env:OPENSET_LLM_BIN_DIR } else { Join-Path $base 'bin' }
    $version = if ($env:OPENSET_LLM_VERSION) { $env:OPENSET_LLM_VERSION } else { '' }
    $fromSource = "Build it from source instead: git clone $repo; cd openset-llm; .\start"
    function Say([string]$Message) { Write-Host "==> $Message" }
    function Fail([string]$Message) { Write-Host "error: $Message" -ForegroundColor Red; $global:LASTEXITCODE = 1 }

    if ([System.IO.Path]::DirectorySeparatorChar -ne '\') { Fail 'get.ps1 is for Windows; on Linux and macOS use get.sh'; return }
    $arch = if ($env:PROCESSOR_ARCHITEW6432) { $env:PROCESSOR_ARCHITEW6432 } else { $env:PROCESSOR_ARCHITECTURE }
    if ($arch -ne 'AMD64') { Fail "prebuilt engines exist for x86-64 (Intel and AMD) only; this is $arch."; return }
    foreach ($tool in 'curl.exe', 'tar.exe') {
        if (-not (Get-Command $tool -CommandType Application -ErrorAction SilentlyContinue)) {
            Fail "missing $tool (Windows 10 version 1803 and newer include it)"; return
        }
    }
    if (-not $version) {
        # the "latest" page redirects to the newest release tag
        $latest = & curl.exe -fsSLI -o NUL -w '%{url_effective}' "$repo/releases/latest"
        if ($LASTEXITCODE -ne 0) { Fail "could not reach $repo"; return }
        $version = "$latest".Trim().Split('/')[-1]
    }
    if ($version -notmatch '^v[0-9]+\.[0-9]+\.[0-9]') { Fail "unexpected release name: $version"; return }

    Say "Installing openset-llm $version into $app"
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $app), $bindir | Out-Null
    $stage = "$app." + [System.IO.Path]::GetRandomFileName()
    $previous = "$stage.previous"
    New-Item -ItemType Directory -Force -Path $stage | Out-Null
    $done = $false
    try {
        $archive = Join-Path $stage 'source.tar.gz'
        $sourceUrl = if ($env:OPENSET_LLM_SOURCE_URL) { $env:OPENSET_LLM_SOURCE_URL } else { "$repo/archive/refs/tags/$version.tar.gz" }
        & curl.exe -fSL --retry 3 -o $archive $sourceUrl
        if ($LASTEXITCODE -ne 0) { Fail "could not download the sources of $version"; return }
        & tar.exe -xf $archive -C $stage --strip-components=1
        if ($LASTEXITCODE -ne 0) { Fail "could not unpack the sources of $version"; return }
        Remove-Item -LiteralPath $archive -Force
        foreach ($f in 'install.ps1', 'serve.ps1', 'start.ps1', 'openset-llm.ps1') {
            if (-not (Test-Path -LiteralPath (Join-Path $stage $f))) { Fail "$version has no Windows installer. $fromSource"; return }
        }
        [System.IO.File]::WriteAllText((Join-Path $stage '.version'), "$version`n")

        # the engine attached to that same release, checked against its SHA256SUMS; the model comes from Hugging Face
        $savedUrl = $env:OPENSET_LLM_RELEASE_URL
        if (-not $env:OPENSET_LLM_RELEASE_URL) { $env:OPENSET_LLM_RELEASE_URL = "$repo/releases/download/$version" }
        try {
            & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $stage 'install.ps1') --prebuilt
            $status = $LASTEXITCODE
        } finally { $env:OPENSET_LLM_RELEASE_URL = $savedUrl }
        if ($status -ne 0) { Fail "the install did not finish (see the message above); nothing was changed in $app"; return }

        # the new scripts take the old ones' place in one rename; if that fails the old ones are put back
        if (Test-Path -LiteralPath $app) { Move-Item -LiteralPath $app -Destination $previous }
        try { Move-Item -LiteralPath $stage -Destination $app }
        catch {
            if (Test-Path -LiteralPath $previous) { Move-Item -LiteralPath $previous -Destination $app }
            Fail "could not put the new scripts in $app; the previous ones were restored"; return
        }
        if (Test-Path -LiteralPath $previous) { Remove-Item -LiteralPath $previous -Recurse -Force }

        # the command: a .cmd, so it starts from cmd.exe and PowerShell alike and no execution policy is in its way
        $launcher = Join-Path $bindir 'openset-llm.cmd'
        $text = "@echo off`r`nrem openset-llm: installed by get.ps1.`r`nsetlocal`r`n" +
                "set `"OPENSET_LLM_BIN_DIR=$bindir`"`r`nset `"OPENSET_LLM_REPO=$slug`"`r`n" +
                "powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$app\openset-llm.ps1`" %*`r`n" +
                "exit /b %ERRORLEVEL%`r`n"
        # (an update runs from this very file: rewrite it only when it changes, cmd.exe reads it as it goes)
        if (-not (Test-Path -LiteralPath $launcher) -or [System.IO.File]::ReadAllText($launcher) -ne $text) {
            [System.IO.File]::WriteAllText($launcher, $text, [System.Text.Encoding]::ASCII)
        }
        $done = $true
    } finally {
        if (-not $done -and (Test-Path -LiteralPath $stage)) { Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue }
    }

    Say "Done: openset-llm $version"
    $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
    if (-not ((";$userPath;").ToLowerInvariant().Contains((";$bindir;").ToLowerInvariant()))) {
        $newPath = if ($userPath) { "$($userPath.TrimEnd(';'));$bindir" } else { $bindir }
        [Environment]::SetEnvironmentVariable('Path', $newPath, 'User')
        $env:PATH = "$env:PATH;$bindir"
        Write-Host "Start it:  openset-llm      ($bindir was added to your PATH; other open terminals see it after a restart)"
    } else {
        Write-Host 'Start it:  openset-llm'
    }
    $global:LASTEXITCODE = 0
}
