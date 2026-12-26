#!/usr/bin/env bash
# Tests the modeller on Linux: sections run side by side. Needs kernel/build.sh linux once.
#   ./check.sh [section…]
set -uo pipefail
cd "$(dirname "$0")/Dev"
export PATH=~/.local/share/swiftly/bin:$HOME/.local/bin:$PATH
swift build -c release -j "${JOBS:-4}" 2>&1 | grep -E 'error|omplete' | sort -u | head -30
[[ ${PIPESTATUS[0]} == 0 ]] || exit 1
export SWIFT_BACKTRACE=enable=no
out=$(mktemp -d); bad=0
sections=("$@"); [[ $# -gt 0 ]] || sections=(example sizes locks table expressions sketches edits solids making editing threads files looking scanning milling stress)
printf '%s\n' "${sections[@]}" | xargs -P 4 -I{} sh -c 'timeout 60 .build/release/datum-dev {} >"$0/{}" 2>&1 || echo "✗ {} ended with $?" >>"$0/{}"' "$out"
for s in "${sections[@]}"; do cat "$out/$s"; grep -q '^✗' "$out/$s" && bad=1; done
rm -r "$out"; exit $bad
