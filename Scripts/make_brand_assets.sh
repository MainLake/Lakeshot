#!/usr/bin/env bash
set -euo pipefail

# Redraws the app icon and the README images from code.
# Usage: ./Scripts/make_brand_assets.sh [icon|images]

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PACKAGE_DIR="${ROOT_DIR}/Scripts/BrandAssets"
# Embeds the app's Info.plist so the menu shows the real version number.
FLAGS=(-Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker "${ROOT_DIR}/App/Info.plist")

swift build --package-path "${PACKAGE_DIR}" "${FLAGS[@]}"
"$(swift build --package-path "${PACKAGE_DIR}" "${FLAGS[@]}" --show-bin-path)/BrandAssets" "${ROOT_DIR}" "$@"
