#!/usr/bin/env bash
# get.sh: install openset-llm with one command. No git clone and no compiler: it downloads the sources of the latest
# release and the engine built for that release, prepares the model, and adds an `openset-llm` command.
#
#   curl -fsSL https://raw.githubusercontent.com/siddharth-ghatti/openset-llm/main/get.sh | bash
#
# Then:  openset-llm            # start the server and open the chat page (any ./serve option works: --port 9000)
#        openset-llm serve ...  # the server only
#        openset-llm check      # what this machine will get
#        openset-llm install --model 9b   # add another model (27b-2.5, 9b, 4b, 2b) and make it the default (27b switches back)
#        openset-llm update     # move to the latest release
#
# Needs curl, tar and python3, on one of:
#   - x86-64 Linux (or WSL2) with glibc 2.35 or newer (Ubuntu 22.04, Debian 12)
#   - macOS on Apple Silicon (M1 or newer), 16 GB of RAM for the 27B
# On Windows use get.ps1. On anything else, build from source: see the README.
#
# Settings (environment): OPENSET_LLM_VERSION=v0.3.3 picks a release; OPENSET_LLM_MODEL=9b installs that model
# instead of the 27B (curl ... | OPENSET_LLM_MODEL=9b bash; an update keeps the model you have); OPENSET_LLM_APP is where the scripts go
# (default ~/.local/share/openset-llm); OPENSET_LLM_HOME is where the engine and the model go (default ~/.openset-llm);
# OPENSET_LLM_BIN_DIR is where the command goes (default ~/.local/bin). OPENSET_LLM_REPO is the GitHub
# repository the sources, the engine and later updates come from (owner/name).
set -euo pipefail

main() {
  local slug=${OPENSET_LLM_REPO:-siddharth-ghatti/openset-llm}   # the one place that names the repository
  local repo=https://github.com/$slug
  local app=${OPENSET_LLM_APP:-$HOME/.local/share/openset-llm}
  local bindir=${OPENSET_LLM_BIN_DIR:-$HOME/.local/bin}
  local version=${OPENSET_LLM_VERSION:-}
  say() { printf '\033[1m==> %s\033[0m\n' "$*"; }
  die() { printf '\033[31merror:\033[0m %s\n' "$*" >&2; exit 1; }
  from_source="Build it from source instead: git clone $repo && cd openset-llm && ./start"

  local os arch libc; os=$(uname -s); arch=$(uname -m)
  case $os in
    Linux)
      case $arch in x86_64|amd64) ;; *) die "on Linux, prebuilt engines exist for x86-64 only. $from_source" ;; esac ;;
    Darwin)
      case $arch in arm64) ;; *) die "on a Mac, prebuilt engines exist for Apple Silicon only (Intel Macs are not supported)." ;; esac ;;
    *) die "this installer is for Linux and macOS (on Windows, use get.ps1 in PowerShell). $from_source" ;;
  esac
  for tool in curl tar python3; do command -v "$tool" >/dev/null 2>&1 || die "missing $tool; install it and run this again"; done
  if [ "$os" = Linux ]; then
    libc=$(getconf GNU_LIBC_VERSION 2>/dev/null | awk '{print $2}')
    case $libc in
      '') die "this system does not use glibc, which the prebuilt engine needs. $from_source" ;;
      1.*|2.[0-9]|2.[12][0-9]|2.3[0-4]) die "glibc $libc is older than the prebuilt engine needs (2.35). $from_source" ;;
    esac
  fi

  if [ -z "$version" ]; then
    # the "latest" page redirects to the newest release tag
    version=$(curl -fsSLI -o /dev/null -w '%{url_effective}' "$repo/releases/latest") || die "could not reach $repo"
    version=${version##*/}
  fi
  case $version in v[0-9]*.[0-9]*.[0-9]*) ;; *) die "unexpected release name: $version" ;; esac

  say "Installing openset-llm $version into $app"
  mkdir -p "$(dirname "$app")" "$bindir"
  local stage previous launcher_stage cleanup_command
  stage=$(mktemp -d "$app.XXXXXX")
  previous=$stage.previous
  launcher_stage=$(mktemp "$bindir/.openset-llm.XXXXXX") || { rm -rf "$stage"; exit 1; }
  cleanup_update() {
    local status=$1 app=$2 stage=$3 previous=$4 launcher_stage=$5
    trap - EXIT
    trap '' INT TERM
    if [ -e "$launcher_stage" ] && { [ -e "$previous" ] || [ -L "$previous" ]; }; then
      if [ -e "$app" ] || [ -L "$app" ]; then
        mv "$app" "$stage" || { echo "could not move the replacement scripts; previous scripts remain in $previous" >&2; status=1; }
      fi
      if [ ! -e "$app" ] && [ ! -L "$app" ]; then
        mv "$previous" "$app" || { echo "could not restore the previous scripts; they remain in $previous" >&2; status=1; }
      fi
    fi
    rm -rf "$stage" || status=1
    [ -z "$launcher_stage" ] || rm -f "$launcher_stage" || status=1
    exit "$status"
  }
  # EXIT can run after main's locals have unwound under errexit.
  printf -v cleanup_command 'cleanup_update "$?" %q %q %q %q' "$app" "$stage" "$previous" "$launcher_stage"
  trap "$cleanup_command" EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  curl -fSL --retry 3 "${OPENSET_LLM_SOURCE_URL:-$repo/archive/refs/tags/$version.tar.gz}" | tar -xz -C "$stage" --strip-components=1 \
    || die "could not download the sources of $version"
  [ -f "$stage/install.sh" ] && [ -f "$stage/serve" ] && [ -f "$stage/start" ] || die "the download of $version is incomplete"
  grep -q -- '--prebuilt' "$stage/install.sh" || die "$version has no prebuilt engine (0.3.3 is the first release with one). $from_source"
  if [ -n "${OPENSET_LLM_MODEL:-}" ]; then   # an older release would ignore the choice and download the 27B
    grep -q -- '--model)' "$stage/install.sh" || die "$version cannot install another model (0.3.8 is the first release that can); unset OPENSET_LLM_MODEL or pick a newer release"
  fi
  echo "$version" > "$stage/.version"

  # the engine attached to that same release, checked against its SHA256SUMS; the model comes from Hugging Face
  # (install.sh ends by saying how to start it from where it ran, which is a temporary folder here: leave that out)
  OPENSET_LLM_RELEASE_URL=${OPENSET_LLM_RELEASE_URL:-$repo/releases/download/$version} bash "$stage/install.sh" --prebuilt \
    | sed -e '/^Start it:/d' -e '/^Then chat:/d' \
    || die "the install did not finish (see the message above); nothing was changed in $app"

  # Finish the command before moving either working entry point.
  # (the paths go in single quotes; sed, not \${var//...}: bash 3.2 on macOS reads that substitution differently in a here-document)
  local app_q bindir_q
  app_q=$(printf '%s' "$app" | sed "s/'/'\\\\''/g"); bindir_q=$(printf '%s' "$bindir" | sed "s/'/'\\\\''/g")
  cat > "$launcher_stage" <<EOF
#!/bin/sh
# openset-llm: installed by get.sh.
APP='$app_q'
BIN_DIR='$bindir_q'
REPO='$slug'
case \${1:-start} in
  start)   [ \$# -gt 0 ] && shift; exec "\$APP/start" "\$@" ;;
  serve)   shift; exec "\$APP/serve" "\$@" ;;
  check)   shift; exec "\$APP/install.sh" --check "\$@" ;;
  install) shift; exec "\$APP/install.sh" --model-only "\$@" ;;
  version) cat "\$APP/.version" ;;
  update)  curl -fsSL "https://raw.githubusercontent.com/\$REPO/main/get.sh" | OPENSET_LLM_REPO="\$REPO" OPENSET_LLM_APP="\$APP" OPENSET_LLM_BIN_DIR="\$BIN_DIR" bash ;;
  help|-h|--help)
    echo "openset-llm [start] [serve options]   start the server and open the chat page"
    echo "openset-llm serve [options]           the server only (openset-llm serve --help lists the options)"
    echo "openset-llm install --model 9b        add another model (27b-2.5, 9b, 4b, 2b) and make it the default (--model 27b switches back)"
    echo "openset-llm check | version | update" ;;
  *)       exec "\$APP/start" "\$@" ;;
esac
EOF
  chmod 755 "$launcher_stage"
  if [ -e "$app" ] || [ -L "$app" ]; then mv "$app" "$previous"; fi
  mv "$stage" "$app"
  mv "$launcher_stage" "$bindir/openset-llm"
  trap - EXIT INT TERM
  rm -rf "$previous"

  say "Done: openset-llm $version"
  case ":$PATH:" in
    *":$bindir:"*) echo "Start it:  openset-llm" ;;
    *) echo "Start it:  $bindir/openset-llm"
       echo "($bindir is not on your PATH. Add it, or open a new terminal if your system adds it at login.)" ;;
  esac
}

main "$@"
