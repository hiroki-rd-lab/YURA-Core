#!/bin/bash
# YURA Evolution regression tests. Optional argument must point to a *backup* Data directory.
# No model invocations. The test-only owner fixture is never included in the app build.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ "$(uname -s)" == Darwin ]]
scratch="$(mktemp -d /private/tmp/yura-core-evolution-tests.XXXXXX)"
trap 'rm -rf "$scratch"' EXIT
ulimit -c 0
sources=()
for path in Sources/YURACore/*.swift; do
    case "$path" in */EntryPoint.swift|*/Application.swift|*/Companion.swift) continue ;; esac
    sources+=("$path")
done
run_suite() {
    local name="$1"
    shift
    /usr/bin/xcrun --sdk macosx swiftc -j 4 -swift-version 6 -parse-as-library -D YURA_EVOLUTION_SMOKE \
        -module-cache-path "$scratch/cache" "${sources[@]}" "tests/$name.swift" -o "$scratch/$name"
    /usr/bin/sandbox-exec -p '(version 1) (allow default) (deny network-outbound)' "$scratch/$name" "$@"
}
run_suite EvolutionGateLedgerSmoke
run_suite EvolutionReflectionSmoke "$scratch/Reflection"
run_suite EvolutionCapabilitySmoke
if [[ $# == 1 ]]; then
    [[ -f "$1/Research Lab/research.json" && -f "$1/Collective/journal.json" && -f "$1/yura.json" ]]
    run_suite EvolutionArchiveSmoke "$1"
fi
