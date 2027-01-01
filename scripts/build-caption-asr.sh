#!/bin/bash
# Rebuild the local, offline helper from a previously verified MLX wheel.
set -euo pipefail
cd "$(dirname "$0")/.."
root=.build/CaptionASR
wheel="$root/metal.whl"
echo "a9d7fdb8586e99280ab25e3d9b978a00951f8147e8f23e2cec54c85bbd299fb7  $wheel" | shasum -a 256 -c -
mkdir -p "$root"/{Helpers,Frameworks}
sdk=$(mktemp -d "$root/sdk-XXXXXXXX")
trap 'rm -rf "$sdk"' EXIT
unzip -q "$wheel" 'mlx/include/*' 'mlx/lib/*' -d "$sdk"
for lib in libjaccl.dylib libmlx.dylib mlx.metallib; do
    cp "$sdk/mlx/lib/$lib" "$root/Frameworks/$lib"
done
xcrun clang++ -std=c++20 -O3 -mmacosx-version-min=26.2 -I"$sdk/mlx/include" -L"$root/Frameworks" \
    -Wl,-rpath,@executable_path/../Frameworks -Wl,-rpath,@executable_path/../Resources/MLX -lmlx Tools/CaptionASR.cpp -o "$root/Helpers/CaptionASR"
for bin in "$root"/Frameworks/*.dylib "$root/Helpers/CaptionASR"; do
    codesign --force --sign - "$bin"
    codesign --verify --strict "$bin"
done
