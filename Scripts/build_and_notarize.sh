#!/usr/bin/env bash
set -euo pipefail

# Lakeshot Developer ID Release Signing & Apple Notarization Pipeline
# Usage:
#   DEVELOPER_ID_APP="Developer ID Application: Your Name (TEAMID)" \
#   NOTARY_KEYCHAIN_PROFILE="lakeshot-notary" \
#   ./Scripts/build_and_notarize.sh

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="${ROOT_DIR}/build"
ARCHIVE_PATH="${BUILD_DIR}/Lakeshot.xcarchive"
APP_PATH="${BUILD_DIR}/Lakeshot.app"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "${ROOT_DIR}/App/Info.plist")"
DMG_PATH="${BUILD_DIR}/Lakeshot-${VERSION}-arm64.dmg"

rm -rf "${BUILD_DIR}"
mkdir -p "${BUILD_DIR}"

echo "==> Generating Xcode project via XcodeGen..."
xcodegen generate --spec "${ROOT_DIR}/project.yml"

echo "==> Archiving Release build for Apple Silicon (arm64)..."
xcodebuild archive \
  -project "${ROOT_DIR}/Lakeshot.xcodeproj" \
  -scheme Lakeshot \
  -configuration Release \
  -archivePath "${ARCHIVE_PATH}" \
  ARCHS=arm64 \
  ONLY_ACTIVE_ARCH=NO

cp -R "${ARCHIVE_PATH}/Products/Applications/Lakeshot.app" "${APP_PATH}"

if [[ -n "${DEVELOPER_ID_APP:-}" ]]; then
  echo "==> Signing with Developer ID Application & Hardened Runtime..."
  codesign --force --deep --options runtime \
    --entitlements "${ROOT_DIR}/App/Lakeshot.entitlements" \
    --sign "${DEVELOPER_ID_APP}" \
    "${APP_PATH}"

  codesign --verify --deep --strict --verbose=2 "${APP_PATH}"
fi

echo "==> Packaging Lakeshot DMG..."
STAGING_DIR="${BUILD_DIR}/dmg"
mkdir -p "${STAGING_DIR}"
cp -R "${APP_PATH}" "${STAGING_DIR}/"
ln -s /Applications "${STAGING_DIR}/Applications"
hdiutil create -volname "Lakeshot" -srcfolder "${STAGING_DIR}" -ov -format UDZO "${DMG_PATH}"

if [[ -n "${DEVELOPER_ID_APP:-}" ]]; then
  codesign --force --sign "${DEVELOPER_ID_APP}" "${DMG_PATH}"
fi

if [[ -n "${DEVELOPER_ID_APP:-}" && -n "${NOTARY_KEYCHAIN_PROFILE:-}" ]]; then
  echo "==> Submitting to Apple Notarization service..."
  xcrun notarytool submit "${DMG_PATH}" \
    --keychain-profile "${NOTARY_KEYCHAIN_PROFILE}" \
    --wait
  xcrun stapler staple "${DMG_PATH}"
  echo "==> Notarization and ticket stapling complete: ${DMG_PATH}"
elif [[ -n "${DEVELOPER_ID_APP:-}" ]]; then
  echo "==> Signed, not notarized DMG built at: ${DMG_PATH}"
  echo "    (Other Macs will block it once downloaded. Set NOTARY_KEYCHAIN_PROFILE to notarize)"
else
  echo "==> Local unsigned/ad-hoc DMG built at: ${DMG_PATH}"
  echo "    (Set DEVELOPER_ID_APP and NOTARY_KEYCHAIN_PROFILE to sign and notarize)"
fi
