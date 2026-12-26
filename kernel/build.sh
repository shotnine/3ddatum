#!/usr/bin/env bash
# Builds OpenCASCADE (LGPL 2.1 with exception) as static libraries.
#   kernel/build.sh ios | linux      [JOBS=n]
set -euo pipefail
cd "$(dirname "$0")"
what=${1:?ios or linux}; tag=V8_0_2
export PATH=~/.cache/datum-tools/bin:$PATH
[[ -d occt ]] || git clone -q --depth 1 -b $tag https://github.com/Open-Cascade-SAS/OCCT occt
if [[ $what == ios ]]; then
  extra=(-DCMAKE_TOOLCHAIN_FILE="$PWD/ios.cmake")
else
  tc=~/.local/share/swiftly/toolchains/6.4.3/usr/bin
  extra=(-DCMAKE_C_COMPILER=$tc/clang -DCMAKE_CXX_COMPILER=$tc/clang++)
fi
cmake -G Ninja -S occt -B "build-$what" "${extra[@]}" \
  -DCMAKE_BUILD_TYPE=Release -DBUILD_LIBRARY_TYPE=Static -DINSTALL_DIR="$PWD/$what" \
  -DBUILD_MODULE_ApplicationFramework=OFF -DBUILD_MODULE_DataExchange=OFF -DBUILD_MODULE_Draw=OFF \
  -DBUILD_MODULE_Visualization=OFF -DBUILD_MODULE_FoundationClasses=OFF -DBUILD_MODULE_ModelingAlgorithms=OFF -DBUILD_MODULE_ModelingData=OFF \
  -DBUILD_ADDITIONAL_TOOLKITS="TKFillet;TKOffset;TKHLR;TKMesh;TKHelix;TKDESTEP;TKDEIGES;TKDESTL" \
  -DUSE_FREETYPE=OFF -DUSE_TK=OFF -DUSE_OPENGL=OFF -DUSE_GLES2=OFF -DUSE_XLIB=OFF -DUSE_TBB=OFF -DUSE_RAPIDJSON=OFF \
  -DBUILD_DOC_Overview=OFF -DBUILD_GTEST=OFF -DBUILD_USE_PCH=ON -DCMAKE_PROJECT_OCCT_INCLUDE="$PWD/speed.cmake"
ninja -C "build-$what" -j "${JOBS:-4}" -k 0 install
