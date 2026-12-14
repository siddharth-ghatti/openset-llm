#!/usr/bin/env bash
# Pack a portable build (./install.sh --portable) into a tarball that ./install.sh --bin-url can fetch.
#   bash scripts/package.sh [out.tar.gz]
# Linux: the tarball runs on the distribution it was built on or a newer one (glibc, libgomp, OpenSSL), so build it on
# the oldest one you want to support. macOS: one static engine for every Apple Silicon Mac.
# install.sh --bin-url checks that the engine starts before it downloads the model.
set -euo pipefail
PREFIX=${OPENSET_LLM_HOME:-$HOME/.openset-llm}
case $(uname -s) in Darwin) os=macos ;; *) os=linux ;; esac
OUT=${1:-openset-llm-$os-$(uname -m).tar.gz}
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
[ -x "$PREFIX/bin/llama-server" ] || { echo "no engine in $PREFIX/bin: run ./install.sh --portable" >&2; exit 1; }
if [ "$os" = linux ]; then
  ls "$PREFIX"/bin/libggml-cpu-*.so >/dev/null 2>&1 || { echo "not a portable build: run ./install.sh --portable" >&2; exit 1; }
fi
# what the engine was built from, so ./install.sh --prebuilt can refuse an engine that does not match a checkout
bash "$HERE/install.sh" --engine-id > "$PREFIX/bin/.engine-id"
# the archive's top folder is openset-llm/ (a copy under that name: tar --transform is GNU tar only)
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
cp -a "$PREFIX/bin" "$stage/openset-llm"
COPYFILE_DISABLE=1 tar -czf "$OUT" -C "$stage" openset-llm   # COPYFILE_DISABLE: no ._ resource-fork entries from a Mac
echo "$OUT ($(du -h "$OUT" | cut -f1))"
