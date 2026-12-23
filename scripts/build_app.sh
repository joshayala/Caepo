#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="Caepo"
APP_BUNDLE="${ROOT_DIR}/dist/${APP_NAME}.app"
CONTENTS_DIR="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"

cd "${ROOT_DIR}"

echo "Building ${APP_NAME} (release)..."
CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-/tmp/clang-module-cache}" \
    swift build -c release --disable-sandbox --cache-path "${SWIFTPM_CACHE_PATH:-/tmp/swiftpm-cache}"

BIN_PATH="${ROOT_DIR}/.build/release/${APP_NAME}"
if [[ ! -f "${BIN_PATH}" ]]; then
    echo "Error: built binary not found at ${BIN_PATH}" >&2
    exit 1
fi

echo "Packaging ${APP_BUNDLE}..."
rm -rf "${APP_BUNDLE}"
mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}"

echo "Copying app icons and resources..."
if [[ ! -f "${ROOT_DIR}/Assets/AppIcon.icns" || ! -f "${ROOT_DIR}/Assets/AppIcon.png" || ! -f "${ROOT_DIR}/Assets/MenuBarIcon.png" ]]; then
    CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-/tmp/clang-module-cache}" \
        swift "${ROOT_DIR}/scripts/generate_icons.swift"
fi

cp "${BIN_PATH}" "${MACOS_DIR}/${APP_NAME}"
chmod +x "${MACOS_DIR}/${APP_NAME}"
cp "${ROOT_DIR}/Sources/Caepo/Info.plist" "${CONTENTS_DIR}/Info.plist"
cp "${ROOT_DIR}/Assets/AppIcon.icns" "${RESOURCES_DIR}/AppIcon.icns"
cp "${ROOT_DIR}/Assets/AppIcon.png" "${RESOURCES_DIR}/AppIcon.png"
cp "${ROOT_DIR}/Assets/MenuBarIcon.png" "${RESOURCES_DIR}/MenuBarIcon.png"
cp "${ROOT_DIR}/Assets/MenuBarIcon@2x.png" "${RESOURCES_DIR}/MenuBarIcon@2x.png"

# Ad-hoc code sign so macOS tracks TCC audio capture permissions cleanly per bundle.
if command -v codesign >/dev/null 2>&1; then
    codesign --force --deep --sign - "${APP_BUNDLE}" >/dev/null
fi

echo "Done: ${APP_BUNDLE}"
