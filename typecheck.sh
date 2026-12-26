#!/usr/bin/env bash
# Checks the app's Swift code against the iOS SDK in seconds, without the modelling kernel or linking.
set -euo pipefail
trap 'kill $(jobs -p) 2>/dev/null || true' EXIT
cd "$(dirname "$0")"
export PATH=~/.local/share/swiftly/bin:$PATH
B=~/.swiftpm/swift-sdks/darwin.artifactbundle/Developer
out=.build/typecheck; mkdir -p "$out"
flags=(-swift-version 5 -target arm64-apple-ios17.0 -sdk "$B/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS27.1.sdk"
  -resource-dir "$B/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift" -I Sources/CKernel/include -Xcc -fmodule-map-file=Sources/CKernel/include/module.modulemap -module-cache-path "$out/cache")
[[ -f Sources/CKernel/include/module.modulemap ]] || { mkdir -p "$out/ck"; printf 'module CKernel { header "%s" export * }\n' "$PWD/Sources/CKernel/include/dkernel.h" > "$out/ck/module.modulemap"; flags=("${flags[@]/Sources\/CKernel\/include\/module.modulemap/$out\/ck\/module.modulemap}"); }
if [[ ! -f "$out/DatumCore.swiftmodule" || -n $(find Sources/DatumCore Sources/CKernel/include -newer "$out/DatumCore.swiftmodule" -type f) ]]; then
  swiftc "${flags[@]}" -emit-module -module-name DatumCore -emit-module-path "$out/DatumCore.swiftmodule" -parse-as-library -Xfrontend -experimental-skip-non-inlinable-function-bodies Sources/DatumCore/*.swift
fi
swiftc "${flags[@]}" -typecheck -continue-building-after-errors -j 4 -Xfrontend -solver-expression-time-threshold=6 -module-name Datum -parse-as-library -I "$out" Sources/Datum/*.swift
echo "Type check passed"
