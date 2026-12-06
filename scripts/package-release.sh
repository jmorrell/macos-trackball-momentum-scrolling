#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="TrackballScroll"
VERSION="${1:-1.0.0}"
BUILD_DIR="${ROOT_DIR}/build"
APP_DIR="${BUILD_DIR}/${APP_NAME}.app"
DMG_PATH="${BUILD_DIR}/${APP_NAME}-v${VERSION}.dmg"
ZIP_PATH="${BUILD_DIR}/${APP_NAME}-v${VERSION}.zip"
SUMS_PATH="${BUILD_DIR}/SHA256SUMS.txt"

if [[ ! -d "${APP_DIR}" ]]; then
    echo "Error: ${APP_DIR} not found. Run scripts/build-app.sh first." >&2
    exit 1
fi

rm -f "${DMG_PATH}" "${ZIP_PATH}" "${SUMS_PATH}"

# 1. Create macOS-native .zip preserving resource forks & code signature
echo "Creating ${ZIP_PATH}..."
ditto -c -k --sequesterRsrc --keepParent "${APP_DIR}" "${ZIP_PATH}"

# 2. Create drag-to-Applications .dmg
echo "Creating ${DMG_PATH}..."
STAGE_DIR="$(mktemp -d)"
trap 'rm -rf "${STAGE_DIR}"' EXIT
cp -R "${APP_DIR}" "${STAGE_DIR}/${APP_NAME}.app"
ln -s /Applications "${STAGE_DIR}/Applications"

hdiutil create \
    -volname "${APP_NAME} v${VERSION}" \
    -srcfolder "${STAGE_DIR}" \
    -ov \
    -format UDZO \
    "${DMG_PATH}" >/dev/null

# 3. Generate SHA-256 checksums
echo "Writing ${SUMS_PATH}..."
(
    cd "${BUILD_DIR}"
    shasum -a 256 "$(basename "${DMG_PATH}")" "$(basename "${ZIP_PATH}")" > "${SUMS_PATH}"
)

cat "${SUMS_PATH}"
echo "Packaged release artifacts in ${BUILD_DIR}"
