#!/bin/bash
set -euo pipefail
root="${SRCROOT:?}"
up="$root/ThirdParty/SpektraLab/engine"
python3 "$root/Scripts/prepare-ios-adapter.py"
out="$DERIVED_FILE_DIR/FilmEngine-$PLATFORM_NAME"
mkdir -p "$out" "$BUILT_PRODUCTS_DIR/WorkshopResources/engine"
case "$PLATFORM_NAME" in
 iphonesimulator) target="air64-apple-ios18.0-simulator" ;;
 iphoneos) target="air64-apple-ios18.0" ;;
 *) echo "Unsupported platform: $PLATFORM_NAME" >&2; exit 1 ;;
esac
# Xcode skips this phase for Swift-only edits. For source/resource
# changes, additionally avoid recompiling unrelated translation units.
compile_metal() {
 local src="$1" obj="$2" header="${3:-}"
 if [[ ! -s "$obj" || "$src" -nt "$obj" || "$0" -nt "$obj" || "$header" -nt "$obj" ]]; then
  xcrun -sdk "$PLATFORM_NAME" metal -target "$target" -fmetal-math-mode=safe -fmetal-math-fp32-functions=precise -Werror -c "$src" -o "$obj.tmp"
  mv "$obj.tmp" "$obj"
 fi
}
airs=()
for src in "$up"/src/shaders/*.metal; do
 obj="$out/$(basename "$src" .metal).air"
 compile_metal "$src" "$obj" "$up/src/shaders/spk_common.h"
 airs+=("$obj")
done
xcrun -sdk "$PLATFORM_NAME" metallib "${airs[@]}" -o "$out/spektrafilm.metallib"
dst="$BUILT_PRODUCTS_DIR/WorkshopResources/engine"
rsync -a "$root/FilmWorkshop/Resources/" "$BUILT_PRODUCTS_DIR/WorkshopResources/"
rsync -a --exclude '*.metallib' "$up/resources/" "$dst/"
cp "$up/resources_product/profiles/"*.json "$dst/profiles/"
cp "$up/resources_product/NOTICE.md" "$dst/PRODUCT_PROFILES_NOTICE.md"
cp "$out/spektrafilm.metallib" "$dst/"
# The scan-side grade has a separate library; never change the physics kernels.
compile_metal "$root/FilmWorkshop/Shaders/Grade.metal" "$out/grade.air"
xcrun -sdk "$PLATFORM_NAME" metallib "$out/grade.air" -o "$BUILT_PRODUCTS_DIR/WorkshopResources/grade.metallib"
touch "$DERIVED_FILE_DIR/WorkshopResources.stamp"
