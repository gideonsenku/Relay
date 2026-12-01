#!/bin/sh
# Compiles local mode (RelayMac/Services/ScriptRuntime, RelayMac/Services/LocalBoxJS) with main.swift
# and runs its checks, or a compatibility run over a corpus. No network.
#
#   Tools/ScriptRuntimeTests/run.sh                    # unit checks
#   RELAY_ENV_JS=<path to Env.js> Tools/ScriptRuntimeTests/run.sh
#   Tools/ScriptRuntimeTests/run.sh --compat <corpus>  # corpus from fetch-corpus.py
set -eu

root="$(cd "$(dirname "$0")/../.." && pwd)"
build="$(mktemp -d)"
trap 'rm -rf "$build"' EXIT

swiftc -O -o "$build/script-runtime-tests" \
    "$root"/RelayMac/Services/ScriptRuntime/*.swift \
    "$root"/RelayMac/Services/LocalBoxJS/*.swift \
    "$root"/RelayMac/Services/Schedule/*.swift \
    "$root/Tools/ScriptRuntimeTests/main.swift"

"$build/script-runtime-tests" "$@"
