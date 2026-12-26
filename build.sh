#!/usr/bin/env bash
# Bumps the version (1.0.N, build N), builds a release IPA, and keeps a numbered copy.
#   ./build.sh          bump patch and build
#   ./build.sh --same   rebuild without bumping
set -euo pipefail
cd "$(dirname "$0")"
export PATH=~/.local/share/swiftly/bin:$HOME/.local/bin:$PATH
plist=Support/Info.plist
pb() { python3 -c 'import plistlib,sys;p=sys.argv[1];d=plistlib.load(open(p,"rb"))
if len(sys.argv)>2:
    d["CFBundleShortVersionString"]=sys.argv[2];d["CFBundleVersion"]=sys.argv[3];plistlib.dump(d,open(p,"wb"))
print(d["CFBundleShortVersionString"],d["CFBundleVersion"])' "$@"; }
read ver build < <(pb "$plist")
if [[ "${1:-}" != "--same" ]]; then
  IFS=. read major minor patch <<<"$ver"
  patch=$((patch + 1)); build=$((build + 1))
  ver="$major.$minor.$patch"
  pb "$plist" "$ver" "$build" >/dev/null
fi
echo "Building 3D Datum $ver ($build)…"
[[ -f kernel/ios/lib/libTKernel.a ]] || { echo "Build the modelling kernel first: kernel/build.sh ios"; exit 1; }
xtool dev build --ipa -c release
# xtool stores files uncompressed; the kernel makes that worth fixing.
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
unzip -q xtool/Datum.ipa -d "$tmp"; rm -f "xtool/3DDatum-$ver.ipa"
(cd "$tmp" && zip -qr -9 app.zip Payload); mv "$tmp/app.zip" "xtool/3DDatum-$ver.ipa"
echo "Wrote xtool/3DDatum-$ver.ipa"
