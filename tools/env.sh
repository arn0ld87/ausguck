#!/bin/zsh
# Sourced by every build and test script. Keeps all build output, caches, and
# temporary files in the workspace next to the repo (on the external volume),
# never on the internal disk.
#   <workspace>/Ausguck   this repo
#   <workspace>/work      build products, caches, temp files, DerivedData
#   <workspace>/App       the built Ausguck.app
#   <workspace>/Medien    media the app saves
repo=${${(%):-%x}:A:h:h}
workspace=${repo:h}
work="$workspace/work"
# Refuse to build when the workspace is not on a mounted external volume:
# no silent fallback to the internal disk.
if [[ "$workspace" != /Volumes/* ]] || [[ "$(stat -f %d "$workspace")" == "$(stat -f %d /)" ]]; then
  echo "refusing to build: $workspace is not on a mounted external volume" >&2
  return 1 2>/dev/null || exit 1
fi
mkdir -p "$work/tmp" "$work/spm-cache" "$work/spm-config" "$work/spm-security" "$work/clang-cache" "$workspace/App"
export TMPDIR="$work/tmp/"
export CLANG_MODULE_CACHE_PATH="$work/clang-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$work/clang-cache"
spm_flags=(--cache-path "$work/spm-cache" --config-path "$work/spm-config" --security-path "$work/spm-security")
