#!/bin/sh
# Compiles the iCloud store (backups, per-device settings, merge rules) together with
# main.swift and runs it against a temporary folder. No simulator or iCloud account needed.
#
#   Tools/CloudTests/run.sh
set -eu

root="$(cd "$(dirname "$0")/../.." && pwd)"
build="$(mktemp -d)"
trap 'rm -rf "$build"' EXIT

swiftc -O -o "$build/cloud-tests" \
    "$root/Relay/Services/Cloud/CloudStore.swift" \
    "$root/Tools/CloudTests/main.swift"

"$build/cloud-tests" "$@"
